#ifndef HAAS_BLAS_H
#define HAAS_BLAS_H
#include <stdint.h>

void haasMatrixVector(const float *matrix, const float *vector, float *output,
                      int32_t rows, int32_t columns);
void haasMatrixTimesTranspose(const float *left, const float *right, float *output,
                              int32_t leftRows, int32_t rightRows, int32_t columns);
#endif
