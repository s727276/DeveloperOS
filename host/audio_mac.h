#ifndef HENGEVM_AUDIO_MAC_H
#define HENGEVM_AUDIO_MAC_H

#include "virtio_snd.h"

/* Play the guest's virtio-snd output on the Mac's default output device. */
void hv_audio_attach(HvVirtioSnd *d);
/* Stops and disposes the output unit, waiting for its last render callback. */
void hv_audio_detach(void);

/* Optional tap for the web remote (1.3.0). While a tap function is set, the PCM the audio
   output pulls from the guest is also copied into a small lock-free ring. The audio still plays
   on this device as before; the tap only listens. */
typedef void (*HvAudioTap)(const void *pcm, uint32_t bytes, unsigned channels, unsigned format, unsigned rate_hz);
void hv_audio_set_tap(HvAudioTap tap);
/* The format of the PCM in the tap ring. 1 when the tap holds data, 0 when the Mac has not
   started its sound output. */
int hv_audio_tap_format(unsigned *channels, unsigned *format, unsigned *rate_hz);
/* Take up to `len` bytes of tapped PCM (guest format). Returns the bytes copied. */
uint32_t hv_audio_tap_read(void *buf, uint32_t len);

#endif
