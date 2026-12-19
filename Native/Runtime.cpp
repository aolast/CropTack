#include "Runtime.h"
#include <onnxruntime_cxx_api.h>
#include <cstdio>
#include <string>
#ifdef OCR_PROFILE
#include <chrono>
#include <cstdlib>
static double now() {
    return std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
#endif

struct Model {
    Ort::Env env{ORT_LOGGING_LEVEL_ERROR, "CropTack"};
    Ort::MemoryInfo memory = Ort::MemoryInfo::CreateCpu(OrtDeviceAllocator, OrtMemTypeDefault);
    Ort::Session det{nullptr}, rec{nullptr};
    Ort::Value output{nullptr};

    explicit Model(const std::string& dir) {
        Ort::SessionOptions opts;
        opts.SetIntraOpNumThreads(2);
        opts.SetInterOpNumThreads(1);
        opts.AddConfigEntry("session.intra_op.allow_spinning", "0");
        opts.DisableCpuMemArena();
        opts.DisableMemPattern();
        auto load = [&](const char *name) {
            auto options = opts.Clone();
#ifdef OCR_PROFILE
            auto start = now();
            if (std::getenv("OCR_TRACE")) options.EnableProfiling((dir + "/" + name + ".onnx-profile").c_str());
#endif
            Ort::Session session(env, (dir + "/" + name + ".onnx").c_str(), options);
#ifdef OCR_PROFILE
            fprintf(stderr, "init %s %.2f ms\n", name, now()-start);
#endif
            return session;
        };
        det = load("det");
        rec = load("rec");
    }
};

void *ocrOpen(const char *directory) {
    try { return new Model(directory); }
    catch (const std::exception& error) { fprintf(stderr, "%s\n", error.what()); return nullptr; }
}
void ocrClose(void *model) { delete static_cast<Model*>(model); }

const float *ocrRun(void *model, int detection, float *input, int width, int height,
                    int64_t *rows, int64_t *cols) {
    try {
        auto& m = *static_cast<Model*>(model);
        auto& session = detection ? m.det : m.rec;
        Ort::AllocatorWithDefaultOptions allocator;
        auto in = session.GetInputNameAllocated(0, allocator);
        auto out = session.GetOutputNameAllocated(0, allocator);
        const char *x = in.get(), *y = out.get();
        int64_t shape[] = {1, 3, height, width};
        auto value = Ort::Value::CreateTensor<float>(m.memory, input, 3ULL * width * height, shape, 4);
        m.output = Ort::Value(nullptr);
#ifdef OCR_PROFILE
        auto start = now();
#endif
        auto result = session.Run(Ort::RunOptions{nullptr}, &x, &value, 1, &y, 1);
        m.output = std::move(result.front());
        auto dims = m.output.GetTensorTypeAndShapeInfo().GetShape();
        if (dims.size() < 2) return nullptr;
        *rows = dims[dims.size()-2];
        *cols = dims.back();
#ifdef OCR_PROFILE
        fprintf(stderr, "run %s %dx%d %lldx%lld %.3f ms\n", detection ? "det" : "rec",
                width, height, (long long)*rows, (long long)*cols, now()-start);
#endif
        return m.output.GetTensorData<float>();
    } catch (const std::exception& error) { fprintf(stderr, "%s\n", error.what()); return nullptr; }
}
