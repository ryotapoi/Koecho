#include "HaasBLAS.h"
#include <Accelerate/Accelerate.h>

void haasMatrixVector(const float *matrix, const float *vector, float *output,
                      int32_t rows, int32_t columns) {
    cblas_sgemv(CblasRowMajor, CblasNoTrans, rows, columns,
                1.0f, matrix, columns, vector, 1, 0.0f, output, 1);
}

void haasMatrixTimesTranspose(const float *left, const float *right, float *output,
                              int32_t leftRows, int32_t rightRows, int32_t columns) {
    cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, leftRows, rightRows, columns,
                1.0f, left, columns, right, columns, 0.0f, output, rightRows);
}
