#include "sugu_transformer.h"

#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysctl.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstring>
#include <memory>
#include <unordered_map>
#include <vector>

#include "format.h"
#include "kernels.h"
#include "workers.h"

#pragma clang fp contract(fast) reassociate(on)

namespace {

struct Layer {
  const float *norm1, *norm1Bias;
  Matrix queryKeyValue;
  const float *queryKeyValueBias;
  Matrix projection;
  const float *projectionBias;
  const float *norm2, *norm2Bias;
  Matrix up;
  const float *upBias;
  Matrix down;
  const float *downBias;
};

/// Reads a mapped file's sections in order, checking each against its end.
class Reader {
 public:
  Reader(const uint8_t *bytes, size_t size) : bytes_(bytes), size_(size) {}

  template <typename T>
  const T *take(size_t count) {
    offset_ = (offset_ + kAlignment - 1) / kAlignment * kAlignment;
    if (failed_ || offset_ > size_ || count > (size_ - offset_) / sizeof(T)) {
      failed_ = true;
      return nullptr;
    }
    const T *section = reinterpret_cast<const T *>(bytes_ + offset_);
    offset_ += count * sizeof(T);
    return section;
  }

  void skip(size_t bytes) {
    if (failed_ || bytes > size_ - offset_) failed_ = true;
    else offset_ += bytes;
  }

  Matrix matrix(int inputs, int outputs) {
    Matrix m;
    m.inputs = inputs;
    m.outputs = outputs;
    struct Scaling {
      float scale;
      int32_t zero;
    };
    if (const Scaling *scaling = take<Scaling>(1)) {
      m.scale = scaling->scale;
      m.zero = scaling->zero;
      // Weights are bytes: past these a product could overflow.
      if (m.zero < -128 || m.zero > 128) failed_ = true;
    }
    m.sums = take<int32_t>(padded(outputs));
    m.panels = take<int8_t>((size_t)padded(inputs) * padded(outputs));
    return m;
  }

  bool isAtEnd() const { return !failed_ && offset_ == size_; }

 private:
  const uint8_t *bytes_;
  size_t size_;
  size_t offset_ = 0;
  bool failed_ = false;
};

}  // namespace

struct SGTModel {
  void *mapping = nullptr;
  size_t size = 0;
  int vocabulary = 0, heads = 0, width = 0, positions = 0;
  Matrix embeddings;
  const float *positionVectors = nullptr;
  std::vector<Layer> layers;
  const float *norm = nullptr, *normBias = nullptr;
  std::unordered_map<uint32_t, int32_t> tokens;

  ~SGTModel() {
    if (mapping) munmap(mapping, size);
  }

  int headWidth() const { return width / heads; }

  /// Adds a token's vector, column `token` of the packed embeddings, to `out`.
  void embed(int32_t token, float *out) const {
    const int8_t *column = embeddings.panels + (size_t)(token / kLane) * kLane * padded(width) + (token % kLane) * 8;
    for (int i = 0; i < width; i++) out[i] += embeddings.scale * (float)(column[i / 8 * 64 + i % 8] + embeddings.zero);
  }

  /// h . the token's vector.
  float score(const float *h, float total, int32_t token) const {
    const int8_t *column = embeddings.panels + (size_t)(token / kLane) * kLane * padded(width) + (token % kLane) * 8;
    float sum = 0;
    for (int k = 0; k * 8 < width; k++) {
      const float *x = h + k * 8;
      const int8_t *w = column + k * 64;
      float part = 0;
      for (int i = 0; i < 8; i++) part += x[i] * (float)w[i];
      sum += part;
    }
    return embeddings.scale * (sum + (float)embeddings.zero * total);
  }
};

SGTModel *sgt_model_open(const char *path) {
  const int file = open(path, O_RDONLY | O_CLOEXEC);
  if (file < 0) return nullptr;
  struct stat info;
  auto model = std::make_unique<SGTModel>();
  if (fstat(file, &info) == 0 && info.st_size >= (off_t)sizeof(FileHeader)) {
    model->size = (size_t)info.st_size;
    void *mapping = mmap(nullptr, model->size, PROT_READ, MAP_PRIVATE, file, 0);
    if (mapping != MAP_FAILED) model->mapping = mapping;
  }
  close(file);
  if (!model->mapping) return nullptr;

  Reader reader(static_cast<const uint8_t *>(model->mapping), model->size);
  const FileHeader *header = reader.take<FileHeader>(1);
  if (header->magic != kMagic || header->version != kVersion) return nullptr;
  // Bounds that keep every size below representable; the reader checks them
  // against the file. Widths are whole lanes, which `embed` and `score` read.
  if (header->vocabulary < 3 || header->vocabulary > 1 << 20 || header->layers < 1 || header->layers > 64 || header->width < 8 ||
      header->width > 4096 || header->width % kLane != 0 || header->heads < 1 || header->width % header->heads != 0 ||
      header->positions < 2 || header->positions > 4096)
    return nullptr;
  const int width = (int)header->width;
  model->vocabulary = (int)header->vocabulary;
  model->heads = (int)header->heads;
  model->width = width;
  model->positions = (int)header->positions;
  const uint32_t *characters = reader.take<uint32_t>(header->vocabulary);
  model->embeddings = reader.matrix(width, model->vocabulary);
  model->positionVectors = reader.take<float>((size_t)model->positions * width);
  for (uint32_t i = 0; i < header->layers; i++) {
    Layer layer;
    layer.norm1 = reader.take<float>(width);
    layer.norm1Bias = reader.take<float>(width);
    layer.queryKeyValue = reader.matrix(width, 3 * width);
    layer.queryKeyValueBias = reader.take<float>(3 * (size_t)width);
    layer.projection = reader.matrix(width, width);
    layer.projectionBias = reader.take<float>(width);
    layer.norm2 = reader.take<float>(width);
    layer.norm2Bias = reader.take<float>(width);
    layer.up = reader.matrix(width, 4 * width);
    layer.upBias = reader.take<float>(4 * (size_t)width);
    layer.down = reader.matrix(4 * width, width);
    layer.downBias = reader.take<float>(width);
    model->layers.push_back(layer);
  }
  model->norm = reader.take<float>(width);
  model->normBias = reader.take<float>(width);
  // The credit closes the file: with a wrong size in the header the
  // sections would end elsewhere.
  if (const uint32_t *credit = reader.take<uint32_t>(1)) reader.skip(*credit);
  if (!reader.isAtEnd()) return nullptr;
  model->tokens.reserve(header->vocabulary);
  for (uint32_t i = 0; i < header->vocabulary; i++)
    if (characters[i] != 0) model->tokens.emplace(characters[i], (int32_t)i);
  return model.release();
}

void sgt_model_close(SGTModel *model) { delete model; }

int32_t sgt_model_token(const SGTModel *model, uint32_t scalar) {
  const auto found = model->tokens.find(scalar);
  return found == model->tokens.end() ? sgt_unknown_token : found->second;
}

int32_t sgt_model_max_positions(const SGTModel *model) { return model->positions; }

namespace {

/// Threads worth using: the fast cores, less one for the rest of the
/// system, up to where a keystroke's few rows no longer divide well.
int defaultThreads() {
  int32_t cores = 0;
  size_t size = sizeof cores;
  if (sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nullptr, 0) != 0 || cores < 1) {
    size = sizeof cores;
    if (sysctlbyname("hw.physicalcpu", &cores, &size, nullptr, 0) != 0) cores = 2;
  }
  return std::clamp(cores - 1, 1, 4);
}

constexpr int kSlotsPerBlock = 32;

}  // namespace

struct SGTSession {
  struct Node {
    int32_t token;
    int32_t parent;  // -1 for the context's first
    int32_t position;
  };

  const SGTModel &model;
  Workers workers;
  /// Nodes by index: the context's, then the tree's.
  std::vector<Node> nodes;
  int contextCount = 0;
  /// Nodes [0, evaluated) have keys and values; those after are queued.
  int evaluated = 0;
  std::unordered_map<uint64_t, int32_t> children;
  /// Per node: each layer's keys then values, then the final hidden state
  /// with its sum and log normalizer. Blocks stay where they are, so rows can
  /// be read while more are added.
  std::vector<std::unique_ptr<float[]>> blocks;
  int64_t run = 0;

  SGTSession(const SGTModel &model, int threads) : model(model), workers(threads) {}

  size_t rowSize() const { return model.layers.size() * 2 * model.width + model.width + 2; }
  float *row(int node) const { return blocks[node / kSlotsPerBlock].get() + (size_t)(node % kSlotsPerBlock) * rowSize(); }
  float *keys(int node, int layer) const { return row(node) + (size_t)layer * 2 * model.width; }
  float *values(int node, int layer) const { return keys(node, layer) + model.width; }
  float *hidden(int node) const { return row(node) + model.layers.size() * 2 * model.width; }

  static uint64_t edge(int32_t node, int32_t token) { return (uint64_t)(uint32_t)node << 32 | (uint32_t)token; }

  int32_t append(int32_t token, int32_t parent, int32_t position) {
    const int32_t index = (int32_t)nodes.size();
    nodes.push_back({token, parent, position});
    if ((size_t)index / kSlotsPerBlock >= blocks.size()) blocks.emplace_back(new float[rowSize() * kSlotsPerBlock]);
    return index;
  }

  void evaluate(bool onlyLastPredicts);
  void evaluateRows(int first, int last, int from, int count, bool onlyLastPredicts, Barrier &barrier);
};

SGTSession *sgt_session_create(const SGTModel *model, int32_t threads) {
  return new SGTSession(*model, threads > 0 ? threads : defaultThreads());
}

void sgt_session_destroy(SGTSession *session) { delete session; }

int32_t sgt_session_node_count(const SGTSession *session) { return (int32_t)session->nodes.size() - session->contextCount; }
int64_t sgt_session_nodes_run(const SGTSession *session) { return session->run; }

int32_t sgt_session_set_context(SGTSession *session, const int32_t *tokens, int32_t count) {
  SGTSession &s = *session;
  count = std::min(count, (int32_t)s.model.positions);
  const auto valid = [&](int32_t token) { return token >= 0 && token < s.model.vocabulary ? token : sgt_unknown_token; };
  // Nodes along the new context that have run already: first the old
  // context's, then a path down the tree. Queued nodes hold nothing yet.
  std::vector<int32_t> path;
  while ((int)path.size() < std::min(count, s.contextCount) && s.nodes[path.size()].token == valid(tokens[path.size()]))
    path.push_back((int32_t)path.size());
  const int kept = (int)path.size();
  if (kept == s.contextCount) {
    while ((int)path.size() < count && !path.empty()) {
      const auto child = s.children.find(SGTSession::edge(path.back(), valid(tokens[path.size()])));
      if (child == s.children.end() || child->second >= s.evaluated) break;
      path.push_back(child->second);
    }
  }
  // Every index on the path is at least its place, so moving rows down in
  // order never overwrites one still to be moved.
  for (int i = kept; i < (int)path.size(); i++) memmove(s.row(i), s.row(path[i]), s.rowSize() * sizeof(float));
  s.nodes.resize(path.size());
  for (int i = kept; i < (int)path.size(); i++) s.nodes[i] = {valid(tokens[i]), i - 1, i};
  s.children.clear();
  const bool hadPrediction = kept < (int)path.size() || (kept == count && kept == s.contextCount);
  s.evaluated = (int)path.size();
  // Context rows before the last keep no prediction (`evaluate`), so one
  // that is last now, and was not, runs again.
  if ((int)path.size() == count && !hadPrediction) {
    s.nodes.pop_back();
    s.evaluated--;
  }
  for (int32_t i = (int32_t)s.nodes.size(); i < count; i++) s.append(valid(tokens[i]), i - 1, i);
  s.contextCount = count;
  // A long composition's memory goes back once it is over.
  const size_t needed = (s.nodes.size() + kSlotsPerBlock - 1) / kSlotsPerBlock;
  if (s.blocks.size() > needed + 8) s.blocks.resize(needed + 8);
  s.evaluate(true);
  return count - 1;
}

int32_t sgt_session_child(SGTSession *session, int32_t node, int32_t token) {
  SGTSession &s = *session;
  if (token < 0 || token >= s.model.vocabulary) token = sgt_unknown_token;
  const int32_t position = s.nodes[node].position + 1;
  if (position >= s.model.positions) return -1;
  const auto [entry, isNew] = s.children.try_emplace(SGTSession::edge(node, token), (int32_t)s.nodes.size());
  if (isNew) s.append(token, node, position);
  return entry->second;
}

void sgt_session_evaluate(SGTSession *session) { session->evaluate(false); }

void SGTSession::evaluate(bool onlyLastPredicts) {
  const int first = evaluated, count = (int)nodes.size() - first;
  if (count == 0) return;
  // Below two rows each, waking a thread costs more than it saves.
  const int parts = std::clamp(count / 2, 1, workers.count());
  Barrier barrier(parts);
  workers.run(parts, [&](int part) {
    const int from = count * part / parts, to = count * (part + 1) / parts;
    evaluateRows(first + from, first + to, first, count, onlyLastPredicts, barrier);
  });
  evaluated = (int)nodes.size();
  run += count;
}

/// Runs nodes [first, last), this thread's share of the batch of `count` at
/// `from`.
void SGTSession::evaluateRows(int first, int last, int from, int count, bool onlyLastPredicts, Barrier &barrier) {
  const int rows = last - first, width = model.width, heads = model.heads, headWidth = model.headWidth();
  std::vector<float> x((size_t)rows * width), y((size_t)rows * width), wide((size_t)rows * 4 * width);
  std::vector<int8_t> stored((size_t)rows * padded(4 * width));
  std::vector<float> scales(rows);
  std::vector<int32_t> zeros(rows), sums(rows);
  const QuantizedRows quantized{stored.data(), scales.data(), zeros.data(), sums.data()};

  // What each row attends to outside the context: its ancestors and itself.
  std::vector<std::vector<int32_t>> ancestors(rows);
  bool dependent = false;
  for (int r = 0; r < rows; r++) {
    const Node &node = nodes[first + r];
    memcpy(&x[(size_t)r * width], model.positionVectors + (size_t)node.position * width, width * sizeof(float));
    model.embed(node.token, &x[(size_t)r * width]);
    for (int32_t n = first + r; n >= contextCount; n = nodes[n].parent) ancestors[r].push_back(n);
    // In the order of the text, as the context's are, so sums come out the
    // same to the bit whether a character is in the context or below it.
    std::reverse(ancestors[r].begin(), ancestors[r].end());
  }
  // The same on every thread, as the barrier needs: whether any row of the
  // batch reads another's keys.
  for (int n = from; n < from + count && !dependent; n++) dependent = nodes[n].parent >= from;
  const int longest = contextCount + [&] {
    size_t most = 0;
    for (const auto &list : ancestors) most = std::max(most, list.size());
    return (int)most;
  }();
  std::vector<float> weights((size_t)heads * longest);
  const float attentionScale = 1 / sqrtf((float)headWidth);

  for (int l = 0; l < (int)model.layers.size(); l++) {
    const Layer &layer = model.layers[l];
    for (int r = 0; r < rows; r++) normalize(&x[(size_t)r * width], &y[(size_t)r * width], width, layer.norm1, layer.norm1Bias);
    quantize(y.data(), rows, width, width, quantized);
    multiply(quantized, rows, layer.queryKeyValue, layer.queryKeyValueBias, wide.data(), 4 * width);
    for (int r = 0; r < rows; r++) memcpy(keys(first + r, l), &wide[(size_t)r * 4 * width + width], 2 * width * sizeof(float));
    if (dependent) barrier.wait();
    // The last layer's output is read only for predictions.
    const bool isLast = l + 1 == (int)model.layers.size();

    for (int r = 0; r < rows; r++) {
      const int node = first + r;
      if (isLast && onlyLastPredicts && node != (int)nodes.size() - 1) continue;
      const float *query = &wide[(size_t)r * 4 * width];
      const int trunk = std::min(contextCount, node + 1);
      const int seen = node < contextCount ? trunk : trunk + (int)ancestors[r].size();
      const auto at = [&](int i) { return i < trunk ? i : ancestors[r][i - trunk]; };
      for (int i = 0; i < seen; i++) {
        const float *key = keys(at(i), l);
        for (int h = 0; h < heads; h++) weights[(size_t)h * longest + i] = attentionScale * dot(query + h * headWidth, key + h * headWidth, headWidth);
      }
      for (int h = 0; h < heads; h++) {
        float top;
        const float total = 1 / exponentials(&weights[(size_t)h * longest], seen, &top);
        for (int i = 0; i < seen; i++) weights[(size_t)h * longest + i] *= total;
      }
      float *out = &y[(size_t)r * width];
      memset(out, 0, width * sizeof(float));
      for (int i = 0; i < seen; i++) {
        const float *value = values(at(i), l);
        for (int h = 0; h < heads; h++) addScaled(out + h * headWidth, value + h * headWidth, weights[(size_t)h * longest + i], headWidth);
      }
    }
    // Rows whose output nobody reads leave the last layer here.
    const int skipped = isLast && onlyLastPredicts ? (last == (int)nodes.size() ? rows - 1 : rows) : 0;
    const int live = rows - skipped;
    if (live == 0) break;
    float *in = &x[(size_t)skipped * width], *work = &y[(size_t)skipped * width];
    quantize(work, live, width, width, quantized);
    multiply(quantized, live, layer.projection, layer.projectionBias, wide.data(), width);
    for (int i = 0; i < live * width; i++) in[i] += wide[i];
    for (int r = 0; r < live; r++) normalize(in + (size_t)r * width, work + (size_t)r * width, width, layer.norm2, layer.norm2Bias);
    quantize(work, live, width, width, quantized);
    multiply(quantized, live, layer.up, layer.upBias, wide.data(), 4 * width);
    gelu(wide.data(), live * 4 * width);
    quantize(wide.data(), live, 4 * width, 4 * width, quantized);
    multiply(quantized, live, layer.down, layer.downBias, work, width);
    for (int i = 0; i < live * width; i++) in[i] += work[i];
  }

  // Rows to predict from, a few at a time so the matrix product works on
  // whole groups without holding every row's scores at once.
  std::vector<int> predicting;
  for (int r = 0; r < rows; r++)
    if (!onlyLastPredicts || first + r == (int)nodes.size() - 1) predicting.push_back(r);
  constexpr int kGroup = 4;
  std::vector<float> scores((size_t)std::min((int)predicting.size(), kGroup) * model.vocabulary);
  for (int start = 0; start < (int)predicting.size(); start += kGroup) {
    const int group = std::min(kGroup, (int)predicting.size() - start);
    for (int i = 0; i < group; i++)
      normalize(&x[(size_t)predicting[start + i] * width], &y[(size_t)i * width], width, model.norm, model.normBias);
    quantize(y.data(), group, width, width, quantized);
    multiply(quantized, group, model.embeddings, nullptr, scores.data(), model.vocabulary);
    for (int i = 0; i < group; i++) {
      float *state = hidden(first + predicting[start + i]);
      float total = 0, top;
      for (int k = 0; k < width; k++) total += state[k] = y[(size_t)i * width + k];
      const float sum = exponentials(&scores[(size_t)i * model.vocabulary], model.vocabulary, &top);
      state[width] = total;
      state[width + 1] = top + logf(sum);
    }
  }
}

void sgt_session_log_probabilities(const SGTSession *session, int32_t node, const int32_t *tokens, int32_t count, float *out) {
  const SGTModel &model = session->model;
  const float *state = session->hidden(node);
  const float total = state[model.width], normalizer = state[model.width + 1];
  for (int32_t i = 0; i < count; i++) {
    const int32_t token = tokens[i] >= 0 && tokens[i] < model.vocabulary ? tokens[i] : sgt_unknown_token;
    out[i] = std::min(0.0f, model.score(state, total, token) - normalizer);
  }
}
