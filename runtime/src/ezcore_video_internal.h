// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* Private seam between the video bridge and the platform window.
 *
 * ezcore_video.c is compiled for every target, but only an Android build can
 * call ANativeWindow directly. The window calls live in this small table so
 * the rest of the bridge is platform-neutral; a host test replaces the table
 * to drive a fake window without an Android device. This header is private to
 * runtime/src and is not part of the public ABI.
 */
#ifndef EZCORE_VIDEO_INTERNAL_H
#define EZCORE_VIDEO_INTERNAL_H

#include <stdbool.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* One writable buffer obtained from the window. */
typedef struct {
  void *pixels;   /* top-left of the buffer */
  int32_t stride; /* row stride in pixels */
  int32_t width;
  int32_t height;
  bool rgba32;    /* 32-bit RGBA/RGBX, ready for ezcore_video_blit_rows */
} ezcore_window_buffer;

/* Platform window calls. `acquire` takes one reference to the handle passed to
 * ezcore_video_attach and `release` drops it; every acquire has one release. */
typedef struct {
  void (*acquire)(void *window);
  void (*release)(void *window);
  bool (*set_geometry)(void *window, unsigned width, unsigned height);
  bool (*lock)(void *window, ezcore_window_buffer *out);
  void (*post)(void *window);
} ezcore_window_ops;

/* Installs the window calls, or restores the platform defaults when `ops` is
 * NULL. Call before the session's run thread starts, or from a test before
 * attaching a fake window. */
void ezcore_video_set_window_ops(const ezcore_window_ops *ops);

#ifdef __cplusplus
}
#endif

#endif /* EZCORE_VIDEO_INTERNAL_H */
