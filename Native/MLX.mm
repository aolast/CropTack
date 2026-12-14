// Loaded only for the MLX engine. All calls are serialized by Reader.
#include "OCRChannel.h"
#include <mlx/mlx.h>
#include <sys/stat.h>
#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <memory>
#include <stdexcept>

namespace {
using namespace mlx::core;
using Weights = std::vector<array>;

array padEnd(const array& x, float value) {
    return pad(x, {1, 2}, {0, 0}, {1, 1}, array(value, x.dtype()));
}

array MaxPool(const array& x) {
    int n = x.shape(0), h = x.shape(1), w = x.shape(2), c = x.shape(3);
    auto p = padEnd(x, -INFINITY);
    auto y = maximum(slice(p, {0, 0, 0, 0}, {n, h, w+1, c}),
                     slice(p, {0, 1, 0, 0}, {n, h+1, w+1, c}));
    return maximum(slice(y, {0, 0, 0, 0}, {n, h, w, c}),
                   slice(y, {0, 0, 1, 0}, {n, h, w+1, c}));
}

array AveragePool(const array& x) {
    auto blocks = reshape(x, {x.shape(0), x.shape(1)/3, 3, x.shape(2)/2, 2, x.shape(3)});
    return mean(blocks, std::vector<int>{2, 4});
}

array attention(const array& x) {
    auto qkv = unstack(transpose(reshape(x, {x.shape(0), -1, 3, 8, 15}), {2, 0, 3, 1, 4}), 0);
    auto y = fast::scaled_dot_product_attention(qkv[0], qkv[1], qkv[2], 1.f/std::sqrt(15.f));
    return reshape(transpose(y, {0, 2, 1, 3}), {x.shape(0), -1, 120});
}

array gelu(const array& x) {
    static auto fused = compile(+[](const Weights& inputs) -> Weights {
        auto& a = inputs.front();
        return {a * (erf(a / std::sqrt(2.f)) + 1.f) * 0.5f};
    }, true);
    return fused({x}).front();
}

#include "PPMLX.inc"

struct Model {
    Weights w;
    std::optional<array> output;
    array scale = array({1.f/(255*.229f), 1.f/(255*.224f), 1.f/(255*.225f)});
    array bias = array({.485f/.229f, .456f/.224f, .406f/.225f});
    explicit Model(const char* file) {
        std::ifstream input(file, std::ios::binary | std::ios::ate);
        if (input.tellg() != weightBytes) throw std::runtime_error("Invalid MLX weights");
        input.seekg(0);
        std::vector<float16_t> buffer(weightBytes/2);
        if (!input.read(reinterpret_cast<char*>(buffer.data()), weightBytes))
            throw std::runtime_error("Incomplete MLX weights");
        w = unpack(buffer.data());
    }

    const float* run(const uint8_t* data, int width, int height, int batch, bool detect) {
        output.reset();
        // BGRA bytes from the bitmap context. Keep BGR, normalize on Metal.
        auto raw = array(data, {batch, height, width, 4}, uint8);
        auto pixels = astype(slice(raw, {0,0,0,0}, {batch,height,width,3}), float32);
        auto x = astype(detect ? pixels * scale - bias : pixels * (2.f/255) - 1.f, float16);
        if (detect) {
            output = contiguous(astype(det(x, w), float32));
            if (output->size() != size_t(width * height)) throw std::runtime_error("Detector shape");
        } else {
            auto probs = rec(x, w);
            if (probs.shape() != Shape{batch, width/8, 18710}) throw std::runtime_error("Recognizer shape");
            // Transfer only the CTC winner and confidence, not 18,710 floats per step.
            auto ids = argmax(probs, -1, true);
            auto scores = take_along_axis(probs, ids, -1);
            output = contiguous(concatenate({astype(ids, float32), astype(scores, float32)}, -1));
        }
        output->eval();
        return output->data<float>();
    }
};
} // namespace


// stdin is the unlinked shared memory descriptor. stdout is a private
// socketpair endpoint. EOF on parent exit also ends the worker.
int main(int argc, const char* argv[]) {
    struct stat st{};
    // Darwin rounds the size of POSIX shared memory up to a page boundary.
    if (argc != 3 || fstat(0, &st) || st.st_size < snapSize) return 1;
    void* memory = mmap(nullptr, snapSize, PROT_READ | PROT_WRITE, MAP_SHARED, 0, 0);
    if (memory == MAP_FAILED) { perror("map"); return 1; }
    auto* bytes = static_cast<uint8_t*>(memory) + snapHeader;
    try {
        metal::set_metallib_path(argv[2]);
        if (!metal::is_available()) return 1;
        // A soft allocation budget also bounds the outstanding GPU work on
        // large captures. Allocator cache and peak footprint are distinct.
        set_memory_limit(256UL << 20);
        set_cache_limit(32UL << 20);
        Model model(argv[1]);
        char token;
        for (;;) {
            // Reclaim transient buffers once per idle interval. Block on the
            // socket afterward, with no polling while the menu app is idle.
            pollfd request{1, POLLIN, 0};
            if (poll(&request, 1, 1500) == 0) clear_cache();
            if (read(1, &token, 1) != 1 || token != 1) break;
            @autoreleasepool {
                const auto [w, h, n, detect] = *static_cast<const SnapRequest*>(memory);
                if (w <= 0 || h <= 0 || w > 960 || h > 960 || n < 1 || n > 8) return 1;
                if (detect ? (n != 1 || w%32 || h%32) : (h != 48 || w%8)) return 1;
                const float* result = model.run(bytes, w, h, n, detect);
                const size_t count = detect ? w*h : n*(w/8)*2;
                if (count > snapCapacity/sizeof(float)) return 1;
                if (!std::all_of(result, result+count, [](float v) { return std::isfinite(v); })) return 1;
                std::memcpy(bytes, result, count*sizeof(float));
                model.output.reset();
                if (write(1, &token, 1) != 1) return 1;
            }
        }
        return 0;
    } catch (const std::exception& e) {
        std::fprintf(stderr, "CropTack MLX: %s\n", e.what());
        return 1;
    }
}
