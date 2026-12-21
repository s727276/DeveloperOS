/* The guest's sound on the host (Mac or iOS): the default output device through an AudioUnit
   whose render callback pulls PCM straight from the virtio-snd ring. The unit
   is set to the stream's own format, and CoreAudio converts to the device. */
#include "audio_mac.h"

#include <AudioToolbox/AudioToolbox.h>
#include <TargetConditionals.h>

/* The Mac's default output device, or the iOS app's own output (the app sets its audio session to playback). */
#if TARGET_OS_IPHONE
#define HV_OUTPUT_UNIT kAudioUnitSubType_RemoteIO
#else
#define HV_OUTPUT_UNIT kAudioUnitSubType_DefaultOutput
#endif
#include <stdio.h>
#include <stdatomic.h>
#include <string.h>

static AudioComponentInstance unit;
static int unit_running;
static unsigned cur_channels, cur_format, cur_rate;

/* The web remote tap: one producer (the render thread) and one consumer (the web remote). */
#define HV_TAP_BYTES (1u << 16)
static uint8_t tap_ring[HV_TAP_BYTES];
static _Atomic uint64_t tap_written, tap_read;
static _Atomic int tap_on;
static _Atomic unsigned tap_channels, tap_format, tap_rate;

static void tap_push(const uint8_t *pcm, uint32_t bytes, unsigned channels, unsigned format, unsigned rate_hz) {
    if (!atomic_load_explicit(&tap_on, memory_order_relaxed) || !bytes) return;
    atomic_store_explicit(&tap_channels, channels, memory_order_relaxed);
    atomic_store_explicit(&tap_format, format, memory_order_relaxed);
    atomic_store_explicit(&tap_rate, rate_hz, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&tap_written, memory_order_relaxed);
    uint64_t r = atomic_load_explicit(&tap_read, memory_order_acquire);
    uint64_t room = HV_TAP_BYTES - (w - r);
    if (room == 0) return;
    uint32_t n = bytes > room ? (uint32_t)room : bytes;
    for (uint32_t i = 0; i < n; i++) tap_ring[(w + i) % HV_TAP_BYTES] = pcm[i];
    atomic_store_explicit(&tap_written, w + n, memory_order_release);
}

void hv_audio_set_tap(HvAudioTap tap) {
    atomic_store_explicit(&tap_on, tap != NULL, memory_order_release);
    atomic_store_explicit(&tap_read, atomic_load_explicit(&tap_written, memory_order_acquire), memory_order_release);
}

int hv_audio_tap_format(unsigned *channels, unsigned *format, unsigned *rate_hz) {
    if (!atomic_load_explicit(&tap_on, memory_order_acquire)) return 0;
    unsigned ch = atomic_load_explicit(&tap_channels, memory_order_relaxed);
    unsigned fmt = atomic_load_explicit(&tap_format, memory_order_relaxed);
    unsigned r = atomic_load_explicit(&tap_rate, memory_order_relaxed);
    if (!ch || !r) return 0;
    if (channels) *channels = ch;
    if (format) *format = fmt;
    if (rate_hz) *rate_hz = r;
    return 1;
}

uint32_t hv_audio_tap_read(void *buf, uint32_t len) {
    if (!atomic_load_explicit(&tap_on, memory_order_acquire) || !len) return 0;
    uint64_t r = atomic_load_explicit(&tap_read, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&tap_written, memory_order_acquire);
    uint64_t have = w - r;
    if (have == 0) return 0;
    /* Drop old audio instead of building a delay when nobody is listening for a while. */
    if (have > HV_TAP_BYTES / 2) {
        r = w - HV_TAP_BYTES / 2;
        atomic_store_explicit(&tap_read, r, memory_order_release);
        have = HV_TAP_BYTES / 2;
    }
    uint32_t n = have > len ? len : (uint32_t)have;
    uint8_t *out = buf;
    for (uint32_t i = 0; i < n; i++) out[i] = tap_ring[(r + i) % HV_TAP_BYTES];
    atomic_store_explicit(&tap_read, r + n, memory_order_release);
    return n;
}

static OSStatus render(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus,
                       UInt32 frames, AudioBufferList *io) {
    (void)flags, (void)ts, (void)bus, (void)frames;
    HvVirtioSnd *d = ref;
    int tapping = atomic_load_explicit(&tap_on, memory_order_relaxed);
    for (UInt32 i = 0; i < io->mNumberBuffers; i++) {
        hv_virtio_snd_pull(d, io->mBuffers[i].mData, io->mBuffers[i].mDataByteSize);
        if (tapping) tap_push(io->mBuffers[i].mData, io->mBuffers[i].mDataByteSize, cur_channels, cur_format, cur_rate);
    }
    return noErr;
}

static int start(void *opaque, unsigned channels, unsigned format, unsigned rate_hz) {
    HvVirtioSnd *d = opaque;
    if (unit && (channels != cur_channels || format != cur_format || rate_hz != cur_rate)) {
        AudioOutputUnitStop(unit);
        AudioUnitUninitialize(unit);
        AudioComponentInstanceDispose(unit);
        unit = NULL;
        unit_running = 0;
    }
    if (!unit) {
        AudioComponentDescription desc = {kAudioUnitType_Output, HV_OUTPUT_UNIT,
                                          kAudioUnitManufacturer_Apple, 0, 0};
        AudioComponent comp = AudioComponentFindNext(NULL, &desc);
        if (!comp || AudioComponentInstanceNew(comp, &unit) != noErr) return -1;
        unsigned bytes = format == HV_VSND_FMT_S16 ? 2 : 4;
        AudioStreamBasicDescription f = {0};
        f.mSampleRate = rate_hz;
        f.mFormatID = kAudioFormatLinearPCM;
        f.mFormatFlags = (format == HV_VSND_FMT_FLOAT ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) |
                         kAudioFormatFlagIsPacked;
        f.mBytesPerPacket = f.mBytesPerFrame = bytes * channels;
        f.mFramesPerPacket = 1;
        f.mChannelsPerFrame = channels;
        f.mBitsPerChannel = bytes * 8;
        AURenderCallbackStruct cb = {render, d};
        if (AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f) != noErr ||
            AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb) != noErr ||
            AudioUnitInitialize(unit) != noErr) {
            fprintf(stderr, "hengevm: sound: the output device refused %u ch, format %u, %u Hz\n", channels, format, rate_hz);
            AudioComponentInstanceDispose(unit);
            unit = NULL;
            return -1;
        }
        cur_channels = channels, cur_format = format, cur_rate = rate_hz;
        atomic_store_explicit(&tap_channels, channels, memory_order_relaxed);
        atomic_store_explicit(&tap_format, format, memory_order_relaxed);
        atomic_store_explicit(&tap_rate, rate_hz, memory_order_relaxed);
    }
    if (!unit_running && AudioOutputUnitStart(unit) == noErr) unit_running = 1;
    return unit_running ? 0 : -1;
}

static void stop(void *opaque) {
    (void)opaque;
    if (unit && unit_running) AudioOutputUnitStop(unit); /* waits for the render callback to finish */
    unit_running = 0;
}

void hv_audio_attach(HvVirtioSnd *d) {
    d->backend = (HvVirtioSndBackend){start, stop, d};
}

void hv_audio_detach(void) {
    if (unit) {
        AudioOutputUnitStop(unit);
        AudioUnitUninitialize(unit);
        AudioComponentInstanceDispose(unit);
        unit = NULL;
    }
    unit_running = 0;
    cur_channels = cur_format = cur_rate = 0;
}
