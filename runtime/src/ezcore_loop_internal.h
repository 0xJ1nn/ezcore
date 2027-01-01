// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* Runtime-internal hooks into the run loop, used by the desktop texture
 * bridge and by tests. Not part of the public ABI. */
#ifndef EZCORE_LOOP_INTERNAL_H
#define EZCORE_LOOP_INTERNAL_H

#include <stdint.h>

#include "ezcore_runtime.h"

/* Takes a counted reference to the loop driving [s], or NULL when the session
 * has none. The loop and its frame slots stay alive until ezcore_loop_release,
 * even when another thread stops the loop meanwhile. */
ezcore_loop *ezcore_loop_acquire_for_session(ezcore_session *s);
void ezcore_loop_release(ezcore_loop *loop);

/* Like ezcore_loop_frame, and also reports the pinned frame's generation. Every
 * finished frame gets a new value, strictly larger than any published before
 * it in this process, so a reader can tell whether it already showed it. */
const uint32_t *ezcore_loop_frame_generation(ezcore_loop *loop,
                                             uint64_t *generation, unsigned *w,
                                             unsigned *h);

#endif /* EZCORE_LOOP_INTERNAL_H */
