#pragma once
#include "OCRChannel.h"
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
void *ocrOpen(const char *directory, int fixedSize, const char *cachePath);
void ocrClose(void *model);
// Borrowed output is valid until the next call on this model.
const float *ocrRun(void *model, int detection, float *input, int width, int height,
                    int64_t *rows, int64_t *cols);
#ifdef __cplusplus
}
#endif
