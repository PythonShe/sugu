// Inner loops: int8 matrix products and the float work between them.
#pragma once

#include <cstdint>

/// A weight matrix as the file lays it out (format.h).
struct Matrix {
  int inputs = 0;
  int outputs = 0;
  float scale = 0;
  int32_t zero = 0;
  const int32_t *sums = nullptr;
  const int8_t *panels = nullptr;
};

/// Rows of activations as int8, each row on its own scale and offset:
/// value = scale * (stored + zero).
struct QuantizedRows {
  int8_t *values;  // rows * padded(inputs)
  float *scale;
  int32_t *zero;
  int32_t *sum;
};

void quantize(const float *x, int rows, int inputs, int stride, const QuantizedRows &out);
/// out[r] = x[r] * matrix + bias; `bias` may be null.
void multiply(const QuantizedRows &x, int rows, const Matrix &matrix, const float *bias, float *out, int stride);

void normalize(const float *x, float *out, int count, const float *weight, const float *bias);
/// The exact (erf) form, which the model was trained with.
void gelu(float *x, int count);
/// Exponentials of x - max(x) in place; returns their sum, with max in `top`.
float exponentials(float *x, int count, float *top);
float dot(const float *a, const float *b, int count);
void addScaled(float *out, const float *x, float scale, int count);
