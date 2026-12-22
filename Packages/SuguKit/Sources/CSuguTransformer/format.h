// The model file `sugu-tool build-transformer` writes, little-endian.
//
// Header, then sections in order, each starting at a multiple of 64 bytes:
//   characters   uint32[vocabulary]      each token's character, 0 for none
//   embeddings   Matrix(width, vocabulary)
//   positions    float[positions][width]  with the segment vector added in
//   per layer:   norm 1 weight, bias      float[width] each
//                query-key-value          Matrix(width, 3 * width), bias
//                projection               Matrix(width, width), bias
//                norm 2 weight, bias      float[width] each
//                up                       Matrix(width, 4 * width), bias
//                down                     Matrix(4 * width, width), bias
//   final norm   weight, bias             float[width] each
//   attribution  uint32 length, UTF-8
//
// A Matrix is { float scale; int32 zero; } padded to 64 bytes, int32 column
// sums, then int8 weights in panels of 8 columns: within a panel, for every 8
// inputs, 8 weights of each column in turn. A weight is
// scale * (stored + zero). Inputs and columns are padded to multiples of 8
// with stored zeros, which the sums count and padded inputs multiply by 0.
#pragma once

#include <cstdint>

struct FileHeader {
  uint32_t magic;
  uint32_t version;
  uint32_t vocabulary;
  uint32_t layers;
  uint32_t heads;
  uint32_t width;
  uint32_t positions;
  uint32_t reserved;
};

constexpr uint32_t kMagic = 0x4D544753;  // "SGTM"
constexpr uint32_t kVersion = 1;
constexpr uint32_t kAlignment = 64;
constexpr int kLane = 8;

constexpr int padded(int n) { return (n + kLane - 1) / kLane * kLane; }
