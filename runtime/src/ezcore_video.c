// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* ezcore_video.c — CPU-core video texture bridge.
 *
 * A Flutter SurfaceProducer hands its android.view.Surface to the runtime as an
 * ANativeWindow. Attach takes its own reference to that handle (detach drops
 * it); each completed frame is copied from the session's latest
 * XRGB8888 picture into that window; ANativeWindow_unlockAndPost hands the
 * filled buffer to the compositor, where the Flutter Texture widget samples it.
 * The copy and the attach/present state machine are platform-neutral so they
 * can be tested on a host; the window calls sit behind a small table that the
 * Android build fills with ANativeWindow functions.
 */
#include "ezcore_runtime.h"
#include "ezcore_video_internal.h"
#include "ezcore_video_lock.h"

#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#if defined(__ANDROID__)
#include <android/native_window.h>
#endif

#define EZCORE_MAX_VIDEOS 8u

typedef struct {
  ezcore_session *session;
  void *window;
  unsigned width, height;
  uint64_t presents, failed_presents, geometry_changes;
  bool active;
} video_slot;

static video_slot g_slots[EZCORE_MAX_VIDEOS];

/* ---- Platform window calls ---- */

static void host_acquire(void *window) { (void)window; }
static void host_release(void *window) { (void)window; }
static bool host_set_geometry(void *window, unsigned width, unsigned height) {
  (void)window;
  (void)width;
  (void)height;
  return true;
}
static bool host_lock(void *window, ezcore_window_buffer *out) {
  (void)window;
  memset(out, 0, sizeof(*out));
  return false;
}
static void host_post(void *window) { (void)window; }

#if defined(__ANDROID__)
static void android_acquire(void *window) {
  ANativeWindow_acquire((ANativeWindow *)window);
}

static void android_release(void *window) {
  ANativeWindow_release((ANativeWindow *)window);
}

static bool android_set_geometry(void *window, unsigned width, unsigned height) {
  return ANativeWindow_setBuffersGeometry((ANativeWindow *)window, (int32_t)width,
                                          (int32_t)height,
                                          WINDOW_FORMAT_RGBA_8888) == 0;
}

static bool android_lock(void *window, ezcore_window_buffer *out) {
  ANativeWindow_Buffer buffer;
  memset(&buffer, 0, sizeof(buffer));
  if (ANativeWindow_lock((ANativeWindow *)window, &buffer, NULL) != 0) return false;
  out->pixels = buffer.bits;
  out->stride = buffer.stride;
  out->width = buffer.width;
  out->height = buffer.height;
  /* Android's window buffer formats are RGBA-ordered only: there is no BGRA
   * enum in native_window.h or hardware_buffer.h, so the producer we asked for
   * at attach hands back RGBA_8888/RGBX_8888 and the blit must not swap
   * channels. Any other format (16-bit, or a consumer that replaced the
   * geometry) is skipped rather than written with the wrong byte order. */
  out->rgba32 = buffer.format == WINDOW_FORMAT_RGBA_8888 ||
                buffer.format == WINDOW_FORMAT_RGBX_8888;
  return true;
}

static void android_post(void *window) {
  ANativeWindow_unlockAndPost((ANativeWindow *)window);
}
#endif

#if defined(__ANDROID__)
static const ezcore_window_ops g_platform_ops = {
    android_acquire, android_release, android_set_geometry, android_lock,
    android_post};
#else
static const ezcore_window_ops g_platform_ops = {
    host_acquire, host_release, host_set_geometry, host_lock, host_post};
#endif

static _Atomic(const ezcore_window_ops *) g_window_ops = &g_platform_ops;

void ezcore_video_set_window_ops(const ezcore_window_ops *ops) {
  atomic_store_explicit(&g_window_ops, ops ? ops : &g_platform_ops,
                        memory_order_release);
}

static const ezcore_window_ops *window_ops(void) {
  return atomic_load_explicit(&g_window_ops, memory_order_acquire);
}

/* ---- Serialising attach, present and detach ---- */

static _Atomic(ezcore_video_lock *) g_video_lock;
static atomic_flag g_video_lock_init = ATOMIC_FLAG_INIT;

/* The lock is created once, on first use. The spin above only guards that
 * creation; every attach, present, detach and stats read then blocks on the
 * proper platform mutex, so detach waits for a frame copy instead of spinning
 * for its whole length. */
static ezcore_video_lock *video_lock(void) {
  ezcore_video_lock *lock =
      atomic_load_explicit(&g_video_lock, memory_order_acquire);
  if (lock) return lock;
  while (atomic_flag_test_and_set_explicit(&g_video_lock_init,
                                           memory_order_acquire)) {
  }
  lock = atomic_load_explicit(&g_video_lock, memory_order_relaxed);
  if (!lock) {
    lock = ezcore_video_lock_create();
    atomic_store_explicit(&g_video_lock, lock, memory_order_release);
  }
  atomic_flag_clear_explicit(&g_video_lock_init, memory_order_release);
  return lock;
}

static video_slot *find_slot(ezcore_session *s, bool create) {
  video_slot *free_slot = NULL;
  for (unsigned i = 0; i < EZCORE_MAX_VIDEOS; i++) {
    if (g_slots[i].session == s) return &g_slots[i];
    if (create && !free_slot && !g_slots[i].session) free_slot = &g_slots[i];
  }
  return create ? free_slot : NULL;
}

bool ezcore_video_blit_rows(uint8_t *dst, size_t dst_stride,
                            const uint32_t *src, unsigned width,
                            unsigned height, bool bgra) {
  if (!dst || !src || width == 0 || height == 0) return false;
  if (dst_stride < (size_t)width * 4u) return false;
  for (unsigned y = 0; y < height; y++) {
    uint8_t *row = dst + (size_t)y * dst_stride;
    const uint32_t *pixels = src + (size_t)y * width;
    for (unsigned x = 0; x < width; x++) {
      const uint32_t p = pixels[x];
      const uint8_t red = (uint8_t)((p >> 16) & 0xFFu);
      const uint8_t green = (uint8_t)((p >> 8) & 0xFFu);
      const uint8_t blue = (uint8_t)(p & 0xFFu);
      uint8_t *out = row + (size_t)x * 4u;
      out[0] = bgra ? blue : red;
      out[1] = green;
      out[2] = bgra ? red : blue;
      out[3] = 0xFFu;
    }
  }
  return true;
}

bool ezcore_video_attach(ezcore_session *s, void *window, unsigned width,
                         unsigned height) {
  if (!s || !window || width == 0 || height == 0) return false;
  ezcore_video_lock *lock = video_lock();
  if (!lock) return false;
  const ezcore_window_ops *ops = window_ops();
  ezcore_video_lock_acquire(lock);
  video_slot *slot = find_slot(s, true);
  if (!slot) {
    ezcore_video_lock_release(lock);
    return false;
  }
  /* Re-attaching a session drops the previous reference before taking the
   * new one, so every acquire still has exactly one release. */
  if (slot->active && slot->window) ops->release(slot->window);
  memset(slot, 0, sizeof(*slot));
  ops->acquire(window);
  if (!ops->set_geometry(window, width, height)) {
    ops->release(window);
    ezcore_video_lock_release(lock);
    return false;
  }
  slot->session = s;
  slot->window = window;
  slot->width = width;
  slot->height = height;
  slot->active = true;
  ezcore_video_lock_release(lock);
  return true;
}

void ezcore_video_detach(ezcore_session *s) {
  if (!s) return;
  ezcore_video_lock *lock = video_lock();
  if (!lock) return;
  const ezcore_window_ops *ops = window_ops();
  ezcore_video_lock_acquire(lock);
  video_slot *slot = find_slot(s, false);
  if (slot && slot->active) {
    if (slot->window) ops->release(slot->window);
    memset(slot, 0, sizeof(*slot));
  }
  ezcore_video_lock_release(lock);
}

bool ezcore_video_present(ezcore_session *s) {
  if (!s) return false;
  ezcore_video_lock *lock = video_lock();
  if (!lock) return false;
  const ezcore_window_ops *ops = window_ops();
  ezcore_video_lock_acquire(lock);
  video_slot *slot = find_slot(s, false);
  if (!slot || !slot->active || !slot->window) {
    ezcore_video_lock_release(lock);
    return false;
  }
  void *window = slot->window;

  unsigned w = 0, h = 0;
  const uint32_t *frame = ezcore_frame_pixels(s, &w, &h);
  bool ok = false;
  if (frame && w && h) {
    if (w != slot->width || h != slot->height) {
      /* A core can change its picture size mid-game; follow it here so a
       * larger frame is not dropped for ever against the old buffer size. */
      if (ops->set_geometry(window, w, h)) {
        slot->width = w;
        slot->height = h;
        slot->geometry_changes++;
      } else {
        slot->failed_presents++;
        ezcore_video_lock_release(lock);
        return false;
      }
    }
    ezcore_window_buffer buffer;
    memset(&buffer, 0, sizeof(buffer));
    if (ops->lock(window, &buffer)) {
      if (buffer.rgba32 && buffer.pixels && buffer.stride > 0 &&
          buffer.width >= (int32_t)w && buffer.height >= (int32_t)h) {
        ok = ezcore_video_blit_rows((uint8_t *)buffer.pixels,
                                    (size_t)buffer.stride * 4u, frame, w, h,
                                    false);
      }
      ops->post(window);
    }
  }
  if (ok) slot->presents++;
  else slot->failed_presents++;
  ezcore_video_lock_release(lock);
  return ok;
}

bool ezcore_video_stats(ezcore_session *s, ezcore_video_statistics *out) {
  if (!s || !out) return false;
  ezcore_video_lock *lock = video_lock();
  if (!lock) return false;
  ezcore_video_lock_acquire(lock);
  const video_slot *slot = find_slot(s, false);
  if (!slot || !slot->active) {
    ezcore_video_lock_release(lock);
    return false;
  }
  out->presents = slot->presents;
  out->failed_presents = slot->failed_presents;
  out->geometry_changes = slot->geometry_changes;
  out->width = slot->width;
  out->height = slot->height;
  out->attached = true;
  ezcore_video_lock_release(lock);
  return true;
}
