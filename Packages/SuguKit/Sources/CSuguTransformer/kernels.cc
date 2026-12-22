#include "kernels.h"

#include <cmath>
#include <cstring>

#include "format.h"

#if defined(__ARM_NEON)
#include <arm_neon.h>
#elif defined(__x86_64__)
#include <immintrin.h>
#endif

#pragma clang fp contract(fast) reassociate(on)

typedef float Float4 __attribute__((vector_size(16)));
typedef int32_t Int4 __attribute__((vector_size(16)));

static inline Float4 load(const float *p) {
  Float4 v;
  memcpy(&v, p, sizeof v);
  return v;
}

static inline void store(float *p, Float4 v) { memcpy(p, &v, sizeof v); }

static inline Float4 splat(float x) { return Float4{x, x, x, x}; }

static inline Float4 choose(Int4 mask, Float4 a, Float4 b) { return (Float4)((mask & (Int4)a) | (~mask & (Int4)b)); }

/// exp within 2 ulp or so (Cephes' expf); below -87 it is 0.
static inline Float4 exponential(Float4 x) {
  const Int4 tooSmall = x < splat(-87.0f);
  x = choose(x > splat(88.0f), splat(88.0f), x);
  x = choose(tooSmall, splat(-87.0f), x);
  const Float4 scaled = x * splat(1.44269504088896341f);
  const Float4 half = choose(scaled < splat(0), splat(-0.5f), splat(0.5f));
  const Int4 n = __builtin_convertvector(scaled + half, Int4);
  const Float4 f = __builtin_convertvector(n, Float4);
  x = x - f * splat(0.693359375f) + f * splat(2.12194440e-4f);
  Float4 y = splat(1.9875691500e-4f);
  y = y * x + splat(1.3981999507e-3f);
  y = y * x + splat(8.3334519073e-3f);
  y = y * x + splat(4.1665795894e-2f);
  y = y * x + splat(1.6666665459e-1f);
  y = y * x + splat(5.0000001201e-1f);
  y = y * x * x + x + splat(1);
  return choose(tooSmall, splat(0), (Float4)((Int4)y + (n << 23)));
}

float dot(const float *a, const float *b, int count) {
  float sum = 0;
  for (int i = 0; i < count; i++) sum += a[i] * b[i];
  return sum;
}

void addScaled(float *out, const float *x, float scale, int count) {
  for (int i = 0; i < count; i++) out[i] += x[i] * scale;
}

void normalize(const float *x, float *out, int count, const float *weight, const float *bias) {
  float sum = 0;
  for (int i = 0; i < count; i++) sum += x[i];
  const float mean = sum / count;
  float squares = 0;
  for (int i = 0; i < count; i++) squares += (x[i] - mean) * (x[i] - mean);
  const float scale = 1 / sqrtf(squares / count + 1e-5f);
  for (int i = 0; i < count; i++) out[i] = (x[i] - mean) * scale * weight[i] + bias[i];
}

/// x * Phi(x), with erf from Abramowitz and Stegun 7.1.26 (error < 1.5e-7).
static inline Float4 gelu4(Float4 x) {
  const Int4 negative = x < splat(0);
  const Float4 z = choose(negative, -x, x) * splat(0.70710678118654752f);
  const Float4 t = splat(1) / (splat(1) + splat(0.3275911f) * z);
  Float4 y = splat(1.061405429f);
  y = y * t + splat(-1.453152027f);
  y = y * t + splat(1.421413741f);
  y = y * t + splat(-0.284496736f);
  y = y * t + splat(0.254829592f);
  const Float4 tail = splat(0.5f) * y * t * exponential(-z * z);
  return x * choose(negative, tail, splat(1) - tail);
}

void gelu(float *x, int count) {
  int i = 0;
  for (; i + 4 <= count; i += 4) store(x + i, gelu4(load(x + i)));
  if (i < count) {
    Float4 last = splat(0);
    memcpy(&last, x + i, (count - i) * sizeof(float));
    last = gelu4(last);
    memcpy(x + i, &last, (count - i) * sizeof(float));
  }
}

float exponentials(float *x, int count, float *top) {
  float most = x[0];
  for (int i = 1; i < count; i++) most = x[i] > most ? x[i] : most;
  *top = most;
  Float4 sum = splat(0);
  int i = 0;
  for (; i + 4 <= count; i += 4) {
    const Float4 y = exponential(load(x + i) - splat(most));
    store(x + i, y);
    sum += y;
  }
  float total = sum[0] + sum[1] + sum[2] + sum[3];
  for (; i < count; i++) {
    x[i] = expf(x[i] - most);
    total += x[i];
  }
  return total;
}

void quantize(const float *x, int rows, int inputs, int stride, const QuantizedRows &out) {
  const int width = padded(inputs);
  for (int r = 0; r < rows; r++) {
    const float *row = x + (size_t)r * stride;
    // Zero stays exact, so padding and near-silent rows add nothing.
    float low = 0, high = 0;
    for (int i = 0; i < inputs; i++) {
      low = row[i] < low ? row[i] : low;
      high = row[i] > high ? row[i] : high;
    }
    const float scale = high > low ? (high - low) / 255 : 1;
    const int32_t zero = (int32_t)lrintf(low / scale) + 128;
    const float inverse = 1 / scale;
    int8_t *stored = out.values + (size_t)r * width;
    int32_t sum = 0;
    for (int i = 0; i < inputs; i++) {
      int32_t v = (int32_t)__builtin_rintf(row[i] * inverse) - zero;
      v = v < -128 ? -128 : v > 127 ? 127 : v;
      stored[i] = (int8_t)v;
      sum += v;
    }
    // A padded input stands for 0, stored as -zero; its weights are stored
    // zeros, so any value does, and 0 keeps the sum what it is.
    memset(stored + inputs, 0, width - inputs);
    out.scale[r] = scale;
    out.zero[r] = zero;
    out.sum[r] = sum;
  }
}

/// Turns a row's integer products for 8 columns into floats.
static inline void finish(const int32_t *products, const QuantizedRows &x, int row, const Matrix &m, int column, const float *bias, float *out) {
  const int32_t zero = x.zero[row];
  const int32_t shared = m.zero * (x.sum[row] + m.inputs * zero);
  const float scale = x.scale[row] * m.scale;
  float values[kLane];
  for (int i = 0; i < kLane; i++) values[i] = scale * (float)(products[i] + zero * m.sums[column + i] + shared);
  const int count = m.outputs - column < kLane ? m.outputs - column : kLane;
  if (bias) {
    for (int i = 0; i < count; i++) out[column + i] = values[i] + bias[column + i];
  } else {
    memcpy(out + column, values, count * sizeof(float));
  }
}

#if defined(__ARM_FEATURE_DOTPROD)

/// The products of 4 rows with one panel.
static inline void fourRows(const int8_t *const x[4], const int8_t *panel, int chunks, int32_t out[4][kLane]) {
  int32x4_t a0 = vdupq_n_s32(0), a1 = a0, a2 = a0, a3 = a0, b0 = a0, b1 = a0, b2 = a0, b3 = a0;
  int32x4_t c0 = a0, c1 = a0, c2 = a0, c3 = a0, d0 = a0, d1 = a0, d2 = a0, d3 = a0;
  for (int k = 0; k < chunks; k++) {
    const int8x16_t w0 = vld1q_s8(panel + k * 64), w1 = vld1q_s8(panel + k * 64 + 16);
    const int8x16_t w2 = vld1q_s8(panel + k * 64 + 32), w3 = vld1q_s8(panel + k * 64 + 48);
    const int8x16_t p = vreinterpretq_s8_s64(vld1q_dup_s64((const int64_t *)(x[0] + k * 8)));
    const int8x16_t q = vreinterpretq_s8_s64(vld1q_dup_s64((const int64_t *)(x[1] + k * 8)));
    const int8x16_t r = vreinterpretq_s8_s64(vld1q_dup_s64((const int64_t *)(x[2] + k * 8)));
    const int8x16_t s = vreinterpretq_s8_s64(vld1q_dup_s64((const int64_t *)(x[3] + k * 8)));
    a0 = vdotq_s32(a0, w0, p), a1 = vdotq_s32(a1, w1, p), a2 = vdotq_s32(a2, w2, p), a3 = vdotq_s32(a3, w3, p);
    b0 = vdotq_s32(b0, w0, q), b1 = vdotq_s32(b1, w1, q), b2 = vdotq_s32(b2, w2, q), b3 = vdotq_s32(b3, w3, q);
    c0 = vdotq_s32(c0, w0, r), c1 = vdotq_s32(c1, w1, r), c2 = vdotq_s32(c2, w2, r), c3 = vdotq_s32(c3, w3, r);
    d0 = vdotq_s32(d0, w0, s), d1 = vdotq_s32(d1, w1, s), d2 = vdotq_s32(d2, w2, s), d3 = vdotq_s32(d3, w3, s);
  }
  vst1q_s32(out[0], vpaddq_s32(a0, a1)), vst1q_s32(out[0] + 4, vpaddq_s32(a2, a3));
  vst1q_s32(out[1], vpaddq_s32(b0, b1)), vst1q_s32(out[1] + 4, vpaddq_s32(b2, b3));
  vst1q_s32(out[2], vpaddq_s32(c0, c1)), vst1q_s32(out[2] + 4, vpaddq_s32(c2, c3));
  vst1q_s32(out[3], vpaddq_s32(d0, d1)), vst1q_s32(out[3] + 4, vpaddq_s32(d2, d3));
}

/// The products of one row with one panel.
static inline void oneRow(const int8_t *x, const int8_t *panel, int chunks, int32_t out[kLane]) {
  // Two sets of sums keep the multipliers busy between a sum's own steps.
  int32x4_t a[8];
  for (auto &v : a) v = vdupq_n_s32(0);
  int k = 0;
  for (; k + 2 <= chunks; k += 2) {
    const int8x16_t p = vreinterpretq_s8_s64(vld1q_dup_s64((const int64_t *)(x + k * 8)));
    const int8x16_t q = vreinterpretq_s8_s64(vld1q_dup_s64((const int64_t *)(x + k * 8 + 8)));
    for (int i = 0; i < 4; i++) {
      a[i] = vdotq_s32(a[i], vld1q_s8(panel + k * 64 + i * 16), p);
      a[i + 4] = vdotq_s32(a[i + 4], vld1q_s8(panel + k * 64 + 64 + i * 16), q);
    }
  }
  if (k < chunks) {
    const int8x16_t p = vreinterpretq_s8_s64(vld1q_dup_s64((const int64_t *)(x + k * 8)));
    for (int i = 0; i < 4; i++) a[i] = vdotq_s32(a[i], vld1q_s8(panel + k * 64 + i * 16), p);
  }
  for (int i = 0; i < 4; i++) a[i] = vaddq_s32(a[i], a[i + 4]);
  vst1q_s32(out, vpaddq_s32(a[0], a[1])), vst1q_s32(out + 4, vpaddq_s32(a[2], a[3]));
}

#else

static inline void oneRowBaseline(const int8_t *x, const int8_t *panel, int chunks, int32_t out[kLane]) {
#if defined(__SSE4_1__)
  __m128i sums[kLane];
  for (auto &v : sums) v = _mm_setzero_si128();
  for (int k = 0; k < chunks; k++) {
    const __m128i p = _mm_cvtepi8_epi16(_mm_loadl_epi64((const __m128i *)(x + k * 8)));
    for (int c = 0; c < kLane; c++) {
      const __m128i w = _mm_cvtepi8_epi16(_mm_loadl_epi64((const __m128i *)(panel + k * 64 + c * 8)));
      sums[c] = _mm_add_epi32(sums[c], _mm_madd_epi16(p, w));
    }
  }
  for (int c = 0; c < kLane; c += 4) {
    const __m128i low = _mm_hadd_epi32(sums[c], sums[c + 1]), high = _mm_hadd_epi32(sums[c + 2], sums[c + 3]);
    _mm_storeu_si128((__m128i *)(out + c), _mm_hadd_epi32(low, high));
  }
#else
  for (int c = 0; c < kLane; c++) {
    int32_t sum = 0;
    for (int k = 0; k < chunks; k++)
      for (int i = 0; i < 8; i++) sum += (int32_t)x[k * 8 + i] * panel[k * 64 + c * 8 + i];
    out[c] = sum;
  }
#endif
}

#if defined(__x86_64__)
/// Twice as wide, for the Intel Macs that have it: all that run a system
/// this new, but the build's baseline is older.
__attribute__((target("avx2"))) static void oneRowWide(const int8_t *x, const int8_t *panel, int chunks, int32_t out[kLane]) {
  __m256i sums[kLane / 2];
  for (auto &v : sums) v = _mm256_setzero_si256();
  for (int k = 0; k < chunks; k++) {
    const __m256i p = _mm256_broadcastsi128_si256(_mm_cvtepi8_epi16(_mm_loadl_epi64((const __m128i *)(x + k * 8))));
    for (int c = 0; c < kLane / 2; c++) {
      const __m256i w = _mm256_cvtepi8_epi16(_mm_loadu_si128((const __m128i *)(panel + k * 64 + c * 16)));
      sums[c] = _mm256_add_epi32(sums[c], _mm256_madd_epi16(p, w));
    }
  }
  // Even columns come out in the low half, odd ones in the high.
  const __m256i pairs = _mm256_hadd_epi32(_mm256_hadd_epi32(sums[0], sums[1]), _mm256_hadd_epi32(sums[2], sums[3]));
  const __m128i even = _mm256_castsi256_si128(pairs), odd = _mm256_extracti128_si256(pairs, 1);
  _mm_storeu_si128((__m128i *)out, _mm_unpacklo_epi32(even, odd));
  _mm_storeu_si128((__m128i *)(out + 4), _mm_unpackhi_epi32(even, odd));
}
#endif

static inline void oneRow(const int8_t *x, const int8_t *panel, int chunks, int32_t out[kLane]) {
#if defined(__x86_64__)
  static const bool isWide = __builtin_cpu_supports("avx2");
  if (isWide) return oneRowWide(x, panel, chunks, out);
#endif
  oneRowBaseline(x, panel, chunks, out);
}

static inline void fourRows(const int8_t *const x[4], const int8_t *panel, int chunks, int32_t out[4][kLane]) {
  for (int r = 0; r < 4; r++) oneRow(x[r], panel, chunks, out[r]);
}

#endif

void multiply(const QuantizedRows &x, int rows, const Matrix &m, const float *bias, float *out, int stride) {
  const int width = padded(m.inputs), chunks = width / kLane;
  for (int column = 0; column < m.outputs; column += kLane) {
    const int8_t *panel = m.panels + (size_t)column * width;
    int r = 0;
    for (; r + 4 <= rows; r += 4) {
      const int8_t *four[4];
      for (int i = 0; i < 4; i++) four[i] = x.values + (size_t)(r + i) * width;
      int32_t products[4][kLane];
      fourRows(four, panel, chunks, products);
      for (int i = 0; i < 4; i++) finish(products[i], x, r + i, m, column, bias, out + (size_t)(r + i) * stride);
    }
    for (; r < rows; r++) {
      int32_t products[kLane];
      oneRow(x.values + (size_t)r * width, panel, chunks, products);
      finish(products, x, r, m, column, bias, out + (size_t)r * stride);
    }
  }
}
