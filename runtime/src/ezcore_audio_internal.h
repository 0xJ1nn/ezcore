// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#ifndef EZCORE_AUDIO_INTERNAL_H
#define EZCORE_AUDIO_INTERNAL_H

#include "ezcore_runtime.h"

#ifdef __cplusplus
extern "C" {
#endif

/* The one process-wide audio device, or NULL when none is open. */
ezcore_audio *ezcore_audio_active(void);

/* Re-times the resampler for a core that changed its sample rate mid-session.
 * Ignored for a NULL device or a rate the device cannot take. */
void ezcore_audio_set_input_rate(ezcore_audio *audio, uint32_t input_sample_rate);

/* Enqueue stereo s16 frames from the core's libretro audio callback into the
 * lock-free ring. Returns the number of frames accepted; the remainder is
 * counted as overruns. Safe to call from the thread running the core. */
size_t ezcore_audio_feed(const int16_t *frames, size_t frame_count);

/* Stops the device, or lets it run again, without closing it. The loop's tests
 * use it to stand in for a device that stops asking for sound. */
bool ezcore_audio_hold_device(ezcore_audio *audio, bool hold);

#ifdef __cplusplus
}
#endif

#endif /* EZCORE_AUDIO_INTERNAL_H */
