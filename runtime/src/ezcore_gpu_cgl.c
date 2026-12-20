// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* macOS render context: CGL/NSOpenGL backend (the GPU render-context design).
 *
 * NOT YET IMPLEMENTED, for the same reason and with the same contract as
 * ezcore_gpu_wgl.c: the file must exist so a macOS build configures and links,
 * and every entry point reports EZCORE_GPU_INIT_UNAVAILABLE so that
 *   - CPU cores are unaffected,
 *   - a core asking for hardware rendering is told it is unavailable and
 *     falls back to software rather than crashing,
 *   - callers see the same "not built in" answer as any other backend.
 *
 * Recorded now, because macOS is where the choice is least obvious. Two
 * relevant facts, both verifiable in the libretro header rather than assumed:
 *
 *  - rcp64 references no vkCreateInstance and 3199 GL symbols, and dualscreen
 *    15, so both are GL. They are the two cores this backend would unblock.
 *  - The four Vulkan cores (geometry1, powercube, portcomp, dreamarc) are NOT
 *    unblocked by the portable Vulkan backend on Apple hardware: resolving
 *    libvulkan.dylib through the loader only works when a Vulkan
 *    implementation exists, and Apple ships none. The practical one is
 *    MoltenVK, a Vulkan Portability layer over Metal that would be a new
 *    vendored dependency signed and distributed with the app -- a maintainer
 *    decision, not a free win. Each of those cores also has a GL path that it
 *    falls back to when Vulkan is refused.
 *
 * To implement: NSOpenGLContext / CGL, resolve GL through
 * NSOpenGLContext::getProcAddress: (never link OpenGL.framework for the reason
 * in ezcore_gpu_egl.c), and share the FBO builder with the EGL path so the two
 * cannot drift.
 *
 * The sharp edge: since macOS 10.14 OpenGL is deprecated, so it stays at
 * version 4.1 and gets no new work from Apple. It is deprecated, not absent:
 * Apple silicon Macs run that same 4.1 driver, so this backend still serves
 * GL cores there -- the deprecated path is why a Metal context (or MoltenVK
 * for the Vulkan cores) is the long-run direction on Apple hardware.
 */
#include "ezcore_gpu_internal.h"

#include <stdio.h>

static void set_err(char *err, size_t n, const char *msg) {
  if (err && n) snprintf(err, n, "%s", msg);
}

enum ezcore_gpu_init_result ezcore_gpu_platform_init(
    struct ezcore_gpu_context **out, enum ezcore_gpu_api api,
    unsigned version_major, unsigned version_minor, bool headless, char *err,
    size_t err_len) {
  (void)api; (void)version_major; (void)version_minor; (void)headless;
  if (out) *out = NULL;
  set_err(err, err_len,
          "the macOS CGL backend is not implemented yet; cores requesting "
          "hardware rendering fall back to software");
  return EZCORE_GPU_INIT_UNAVAILABLE;
}

void ezcore_gpu_platform_destroy(struct ezcore_gpu_context *ctx) { (void)ctx; }

bool ezcore_gpu_platform_is_current(struct ezcore_gpu_context *ctx) {
  (void)ctx;
  return false;
}

unsigned ezcore_gpu_platform_current_framebuffer(struct ezcore_gpu_context *ctx) {
  (void)ctx;
  return 0;
}

void *ezcore_gpu_platform_get_proc_address(struct ezcore_gpu_context *ctx,
                                           const char *name) {
  (void)ctx; (void)name;
  return NULL;
}

void ezcore_gpu_platform_notify_reset(struct ezcore_gpu_context *ctx) {
  if (ctx) ctx->generation++;
}

bool ezcore_gpu_platform_supported(enum ezcore_gpu_api api) {
  (void)api;
  return false;
}

bool ezcore_gpu_platform_resize(struct ezcore_gpu_context *ctx, int w, int h) {
  (void)ctx; (void)w; (void)h;
  return false; /* no GL context on this backend yet */
}
