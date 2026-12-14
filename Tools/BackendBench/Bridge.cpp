#include "Runtime.h"

using Inference = const float *(*)(int, float *, int, int, int64_t *, int64_t *);
static Inference infer;
extern "C" void setInference(Inference callback) { infer = callback; }

void *ocrOpen(const char *, int, const char *) { return infer ? &infer : nullptr; }
void ocrClose(void *) {}
const float *ocrRun(void *, int detection, float *input, int width, int height,
                    int64_t *rows, int64_t *cols) {
    return infer(detection, input, width, height, rows, cols);
}
