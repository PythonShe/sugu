// A character language model (a small causal transformer) run on the CPU,
// one keystroke at a time.
//
// Text is a path in a tree: the context is its trunk, and every character a
// caller appends to a node is a child of it. A node is evaluated once and
// kept until the context changes, so sentences that share a beginning share
// its cost, and a growing sentence pays only for what is new.
//
// A model is immutable and may be shared between threads; a session belongs
// to one thread at a time.
#ifndef SUGU_TRANSFORMER_H
#define SUGU_TRANSFORMER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SGTModel SGTModel;
typedef struct SGTSession SGTSession;

/// Maps a model file into memory; NULL when it is missing or malformed.
SGTModel *_Nullable sgt_model_open(const char *_Nonnull path);
void sgt_model_close(SGTModel *_Nullable model);

/// The token of a character, or `sgt_unknown_token` when the model has none.
int32_t sgt_model_token(const SGTModel *_Nonnull model, uint32_t scalar);
/// Positions the model has: the context and a sentence must fit together.
int32_t sgt_model_max_positions(const SGTModel *_Nonnull model);

static const int32_t sgt_unknown_token = 1;
/// Opens every context.
static const int32_t sgt_start_token = 2;

/// `threads` 0 chooses for this machine.
SGTSession *_Nonnull sgt_session_create(const SGTModel *_Nonnull model, int32_t threads);
void sgt_session_destroy(SGTSession *_Nullable session);

/// Makes `tokens` the context and drops every node. What the new context
/// shares with the old one, or with a path below it (the text just
/// committed), is not run again. Returns the node that stands for the
/// context; `count` must be at least 1.
int32_t sgt_session_set_context(SGTSession *_Nonnull session, const int32_t *_Nonnull tokens, int32_t count);

/// The child of `node` for `token`, queued for evaluation when it is new.
/// -1 when the model has no position left for it.
int32_t sgt_session_child(SGTSession *_Nonnull session, int32_t node, int32_t token);
/// Runs the queued nodes.
void sgt_session_evaluate(SGTSession *_Nonnull session);

/// Natural log probabilities of `tokens` after an evaluated `node`.
void sgt_session_log_probabilities(const SGTSession *_Nonnull session, int32_t node, const int32_t *_Nonnull tokens, int32_t count, float *_Nonnull out);

/// Nodes below the context, and nodes run since the session was created.
int32_t sgt_session_node_count(const SGTSession *_Nonnull session);
int64_t sgt_session_nodes_run(const SGTSession *_Nonnull session);

#ifdef __cplusplus
}
#endif

#endif
