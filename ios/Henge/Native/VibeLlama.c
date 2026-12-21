// On-device local model engine for Developer OS 2.5.0. Wraps llama.cpp so the Swift agent
// loop can load a GGUF file with memory mapping, run it on the Metal GPU or the CPU, and
// generate text. No network code lives here: the model runs only on this iPhone.
#include "VibeLlama.h"
#include <llama/llama.h>
#include <llama/ggml-backend.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    struct llama_model *model;
    struct llama_context *ctx;
    const struct llama_vocab *vocab;
    int use_gpu;
    int n_ctx;
    pthread_mutex_t lock;
} vibe_llama;

static int g_backend_ready = 0;
static pthread_mutex_t g_backend_lock = PTHREAD_MUTEX_INITIALIZER;

// Keep llama.cpp's own logging off the console so model paths and prompt text never flood logs.
static void vibe_log(enum ggml_log_level level, const char *text, void *user_data) {
    (void)level;
    (void)text;
    (void)user_data;
}

static void set_err(char *err, int err_len, const char *msg) {
    if (!err || err_len <= 0) return;
    snprintf(err, (size_t)err_len, "%s", msg ? msg : "unknown error");
}

void *vibe_llama_load(const char *path, int use_gpu, int n_ctx, int n_threads, char *err, int err_len) {
    if (!path || !*path) {
        set_err(err, err_len, "No model file was given.");
        return NULL;
    }
    pthread_mutex_lock(&g_backend_lock);
    if (!g_backend_ready) {
        llama_log_set(vibe_log, NULL);
        llama_backend_init();
        g_backend_ready = 1;
    }
    pthread_mutex_unlock(&g_backend_lock);

    struct llama_model_params mp = llama_model_default_params();
    // Memory mapping keeps unused parts of the weights on storage until they are read, so the
    // Mac VM keeps its RAM. This is the default for gguf files on iOS and is set here on purpose.
    mp.load_mode = LLAMA_LOAD_MODE_MMAP;
    mp.n_gpu_layers = 0;
    ggml_backend_dev_t cpu_devs[2] = {NULL, NULL};
    if (use_gpu) {
        // All layers on the Metal GPU. The GPU shares the iPhone's unified memory.
        mp.devices = NULL;
        mp.n_gpu_layers = 999;
    } else {
        // CPU only: restrict the model to the CPU device so Metal never takes host RAM.
        ggml_backend_dev_t cpu = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU);
        if (cpu) {
            cpu_devs[0] = cpu;
            cpu_devs[1] = NULL;
            mp.devices = cpu_devs;
        }
        mp.n_gpu_layers = 0;
    }

    struct llama_model *model = llama_model_load_from_file(path, mp);
    if (!model) {
        set_err(err, err_len, "The model file could not be loaded. It may be damaged or not a GGUF model.");
        return NULL;
    }
    const struct llama_vocab *vocab = llama_model_get_vocab(model);
    if (!vocab) {
        llama_model_free(model);
        set_err(err, err_len, "The model has no vocabulary.");
        return NULL;
    }

    struct llama_context_params cp = llama_context_default_params();
    cp.n_ctx = (uint32_t)(n_ctx > 0 ? n_ctx : 4096);
    cp.n_batch = 2048;
    cp.n_ubatch = 512;
    cp.n_threads = n_threads > 0 ? n_threads : 4;
    cp.n_threads_batch = cp.n_threads;
    struct llama_context *ctx = llama_init_from_model(model, cp);
    if (!ctx) {
        llama_model_free(model);
        set_err(err, err_len, "The model loaded, but its working memory could not start. Try storage-heavy mode or close other apps.");
        return NULL;
    }

    vibe_llama *h = (vibe_llama *)calloc(1, sizeof(vibe_llama));
    if (!h) {
        llama_free(ctx);
        llama_model_free(model);
        set_err(err, err_len, "The model handle could not be created.");
        return NULL;
    }
    h->model = model;
    h->ctx = ctx;
    h->vocab = vocab;
    h->use_gpu = use_gpu ? 1 : 0;
    h->n_ctx = (int)cp.n_ctx;
    pthread_mutex_init(&h->lock, NULL);
    return h;
}

void vibe_llama_free(void *handle) {
    vibe_llama *h = (vibe_llama *)handle;
    if (!h) return;
    pthread_mutex_lock(&h->lock);
    if (h->ctx) llama_free(h->ctx);
    if (h->model) llama_model_free(h->model);
    h->ctx = NULL;
    h->model = NULL;
    pthread_mutex_unlock(&h->lock);
    pthread_mutex_destroy(&h->lock);
    free(h);
}

int vibe_llama_use_gpu(void *handle) {
    vibe_llama *h = (vibe_llama *)handle;
    return h ? h->use_gpu : 0;
}

int vibe_llama_generate(void *handle, const char *prompt, int max_tokens, float temperature,
                        VibeLlamaTokenFn on_token, VibeLlamaCancelFn cancelled, void *cb_ctx,
                        char *err, int err_len) {
    vibe_llama *h = (vibe_llama *)handle;
    if (!h || !h->ctx || !h->vocab) {
        set_err(err, err_len, "The model is not loaded.");
        return -1;
    }
    if (!prompt) {
        set_err(err, err_len, "The prompt was empty.");
        return -1;
    }
    if (max_tokens < 1) max_tokens = 1;
    if (max_tokens > 4096) max_tokens = 4096;

    pthread_mutex_lock(&h->lock);
    int rc = -1;
    llama_token *tokens = NULL;
    char *piece = NULL;
    struct llama_sampler *smpl = NULL;

    llama_memory_clear(llama_get_memory(h->ctx), true);

    int32_t plen = (int32_t)strlen(prompt);
    int32_t need = llama_tokenize(h->vocab, prompt, plen, NULL, 0, true, true);
    if (need < 0) need = -need; // the API returns the required count as a negative number
    if (need <= 0) {
        set_err(err, err_len, "The prompt could not be read.");
        goto done;
    }
    int32_t n_ctx = (int32_t)llama_n_ctx(h->ctx);
    int32_t room = n_ctx - max_tokens - 8;
    if (room < 64) room = 64;
    tokens = (llama_token *)malloc(sizeof(llama_token) * (size_t)need);
    if (!tokens) {
        set_err(err, err_len, "There was not enough memory for the prompt.");
        goto done;
    }
    int32_t n_tok = llama_tokenize(h->vocab, prompt, plen, tokens, need, true, true);
    if (n_tok < 0) {
        set_err(err, err_len, "The prompt could not be read.");
        goto done;
    }
    if (n_tok > room) {
        // Keep the end of the prompt: the current screen and the newest instruction.
        memmove(tokens, tokens + (n_tok - room), sizeof(llama_token) * (size_t)room);
        n_tok = room;
    }

    for (int32_t i = 0; i < n_tok; i += 2048) {
        int32_t chunk = n_tok - i;
        if (chunk > 2048) chunk = 2048;
        struct llama_batch batch = llama_batch_get_one(tokens + i, chunk);
        int32_t d = llama_decode(h->ctx, batch);
        if (d != 0) {
            set_err(err, err_len, "The model could not read the prompt. It is too long for the context.");
            goto done;
        }
    }

    struct llama_sampler_chain_params sp = llama_sampler_chain_default_params();
    smpl = llama_sampler_chain_init(sp);
    if (!smpl) {
        set_err(err, err_len, "The sampler could not start.");
        goto done;
    }
    if (temperature <= 0.01f) {
        llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
    } else {
        llama_sampler_chain_add(smpl, llama_sampler_init_top_k(40));
        llama_sampler_chain_add(smpl, llama_sampler_init_top_p(0.9f, 1));
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(0x9E3779B9u));
    }

    piece = (char *)malloc(256);
    if (!piece) {
        set_err(err, err_len, "There was not enough memory to decode the answer.");
        goto done;
    }
    for (int i = 0; i < max_tokens; i++) {
        if (cancelled && cancelled(cb_ctx)) break;
        llama_token tok = llama_sampler_sample(smpl, h->ctx, -1);
        if (llama_vocab_is_eog(h->vocab, tok)) break;
        int32_t n_piece = llama_token_to_piece(h->vocab, tok, piece, 256, 0, false);
        if (n_piece > 0) {
            if (n_piece > 256) n_piece = 256;
            char buf[257];
            memcpy(buf, piece, (size_t)n_piece);
            buf[n_piece] = 0;
            if (on_token) on_token(buf, cb_ctx);
        }
        struct llama_batch batch = llama_batch_get_one(&tok, 1);
        if (llama_decode(h->ctx, batch) != 0) break;
    }
    rc = 0;

done:
    if (piece) free(piece);
    if (tokens) free(tokens);
    if (smpl) llama_sampler_free(smpl);
    pthread_mutex_unlock(&h->lock);
    return rc;
}
