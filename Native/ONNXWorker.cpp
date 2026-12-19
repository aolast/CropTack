#include "Runtime.h"
#include <Accelerate/Accelerate.h>
#include <cmath>
#include <cstring>
#include <memory>
#include <sys/stat.h>
#include <vector>

// Both workers use the same BGRA mailbox. Keep the large ONNX score tensor
// private to this process and return only CTC winners to the app.
static bool infer(void *model, SnapRequest request, uint8_t *pixels) {
    const auto [w,h,batch,detect] = request;
    if (w < 1 || h < 1 || w > 960 || h > 960 || batch != 1) return false;
    if (detect ? (w%32 || h%32) : (h != 48 || w%8)) return false;
    const int plane = w * h;
    std::vector<float> input(3*plane,0.f);
    const float means[] = {.485f,.456f,.406f}, deviations[] = {.229f,.224f,.225f};
    for (int c=0;c<3;++c) {
        float stddev = detect ? deviations[c] : .5f;
        float factor = 1.f / (255 * stddev), bias = (detect ? means[c] : .5f) / stddev;
        for (int y=0;y<h;++y) {
            auto *src = pixels + y*w*4 + c;
            auto *dst = input.data() + c*plane + y*w;
            for (int x=0;x<w;++x) dst[x] = float(src[4*x])*factor-bias;
        }
    }
    int64_t rows=0, cols=0;
    auto *scores = ocrRun(model,detect,input.data(),w,h,&rows,&cols);
    if (!scores) return false;
    auto *output = reinterpret_cast<float *>(pixels);
    if (detect) {
        if (rows != h || cols != w) return false;
        std::memcpy(output,scores,plane*sizeof(float));
    } else {
        if (rows != w/8 || cols != 18710) return false;
        for (int i=0;i<w/8;++i) {
            vDSP_Length index;
            vDSP_maxvi(scores+i*cols,1,output+2*i+1,&index,cols);
            output[2*i] = float(index);
        }
    }
    return true;
}

int main(int argc, const char **argv) {
    struct stat st{};
    if (argc != 4 || std::strcmp(argv[2],"paddle") != 0 || fstat(0,&st) || st.st_size < snapSize) return 1;
    void *memory = mmap(nullptr,snapSize,PROT_READ|PROT_WRITE,MAP_SHARED,0,0);
    if (memory == MAP_FAILED) return 1;
    std::unique_ptr<void,decltype(&ocrClose)> model(ocrOpen(argv[1]),ocrClose);
    if (!model) return 1;
    char token;
    while (read(1,&token,1) == 1 && token == 1) {
        if (!infer(model.get(),*static_cast<SnapRequest *>(memory),
                   static_cast<uint8_t *>(memory)+snapHeader)) return 1;
        if (write(1,&token,1) != 1) return 1;
    }
    return 0;
}
