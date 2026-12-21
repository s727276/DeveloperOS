#ifndef VIBE_LLAMA_H
#define VIBE_LLAMA_H

#include <stdbool.h>
#include <stdint.h>

// Small C wrapper around llama.cpp for the on-device local model (version 2.5.0).
// The Swift side only sees this header. VibeLlama.c includes the llama.cpp headers and
// links the static llama.xcframework built in CI (ggml + llama, with Metal).
#ifdef __cplusplus
extern "C" {
#endif

// Called for each generated text piece while the model writes an answer.
typedef void (*VibeLlamaTokenFn)(const char *piece, void *ctx);
// Polled between tokens. Return true to stop generation early.
typedef bool (*VibeLlamaCancelFn)(void *ctx);

// Loads a GGUF file with memory mapping. use_gpu = 1 offloads to Metal; 0 uses the CPU only.
// Returns an opaque handle, or NULL and a plain message in err.
void *vibe_llama_load(const char *path, int use_gpu, int n_ctx, int n_threads, char *err, int err_len);

// Frees the model and its context. Waits for a running generation to finish.
void vibe_llama_free(void *handle);

// Generates an answer for one prompt (ChatML text). Returns 0 on success, -1 and a plain
// message in err on failure. The answer arrives through on_token.
int vibe_llama_generate(void *handle, const char *prompt, int max_tokens, float temperature,
                        VibeLlamaTokenFn on_token, VibeLlamaCancelFn cancelled, void *cb_ctx,
                        char *err, int err_len);

// 1 when this handle runs on the Metal GPU, 0 for CPU only.
int vibe_llama_use_gpu(void *handle);

#ifdef __cplusplus
}
#endif

#endif
