// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* The GL work every windowing backend shares: resolve the entry-point table,
 * build the FBO a core renders into, and resize it.
 *
 * Why this is a header and not part of one backend: EGL (Linux/Android) and
 * WGL (Windows) create their contexts with completely different OS calls, but
 * everything AFTER the context is current is the same GL code. Keeping it in
 * the EGL file and copying it into the WGL one would leave two FBO builders
 * that drift -- and the completeness check in make_fbo is exactly the kind of
 * line that gets dropped in a copy, producing a black screen with no error.
 *
 * Included by a backend .c file after it has included ezcore_gpu_gl_body.h
 * (which brings in the platform GL header). Every function here is static, so
 * each backend translation unit gets its own copy and nothing is exported.
 */
#ifndef EZCORE_GPU_GL_SHARED_H
#define EZCORE_GPU_GL_SHARED_H

#include "ezcore_gpu_gl_body.h"

#include <stdio.h>

/* Resolves every entry point in the table through the CURRENT context's
 * get_proc_address. eglGetProcAddress / wglGetProcAddress RETURN the entry
 * point; they do not write through an out parameter, so each backend passes a
 * shim with that shape rather than casting the API function itself. */
static bool ezcore_gpu_resolve_gl(void *(*get_proc)(const char *),
                                  struct ezcore_gl_table *g, char *err,
                                  size_t err_len) {
#define EZ_GET(type, name)                                              \
  do {                                                                  \
    void *p = get_proc(#name);                                           \
    *(void **)(&g->name) = p;                                            \
    if (!p) {                                                           \
      if (err && err_len) snprintf(err, err_len, "GL symbol missing: %s", \
                                  #name);                               \
      return false;                                                     \
    }                                                                   \
  } while (0);
  EZ_GL_FOREACH(EZ_GET)
#undef EZ_GET
  return true;
}

/* A core handed a framebuffer name expects a complete, renderable FBO with a
 * colour attachment. Getting this wrong is the classic silent failure: the
 * core renders into an incomplete FBO, every GL call is a no-op, and the
 * screen shows nothing with no error anywhere. So the status is checked and
 * reported rather than assumed. */
static bool ezcore_gpu_make_framebuffer(struct ezcore_gpu_gl_body *b,
                                        struct ezcore_gl_table *g, int w,
                                        int h, bool want_depth, char *err,
                                        size_t err_len) {
  b->width = w;
  b->height = h;

  g->glGenTextures(1, &b->texture);
  g->glBindTexture(GL_TEXTURE_2D, b->texture);
  g->glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE,
                  NULL);
  g->glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  g->glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  g->glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  g->glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);

  g->glGenFramebuffers(1, &b->framebuffer);
  g->glBindFramebuffer(GL_FRAMEBUFFER, b->framebuffer);
  g->glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                           b->texture, 0);

  if (want_depth) {
    g->glGenRenderbuffers(1, &b->depth_rb);
    g->glBindRenderbuffer(GL_RENDERBUFFER, b->depth_rb);
    g->glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, w, h);
    g->glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT,
                                GL_RENDERBUFFER, b->depth_rb);
  }

  /* The completeness check is not optional. A core handed an incomplete FBO
   * renders into nothing, every GL call silently becomes a no-op, and the
   * symptom is a black screen with no error logged anywhere -- the hardest
   * class of GPU bug to diagnose from a bug report. */
  GLenum status = g->glCheckFramebufferStatus(GL_FRAMEBUFFER);
  if (status != GL_FRAMEBUFFER_COMPLETE) {
    if (err && err_len)
      snprintf(err, err_len,
               "framebuffer incomplete (glCheckFramebufferStatus 0x%x)",
               (unsigned)status);
    g->glDeleteFramebuffers(1, &b->framebuffer);
    if (b->texture) g->glDeleteTextures(1, &b->texture);
    if (b->depth_rb) g->glDeleteRenderbuffers(1, &b->depth_rb);
    b->framebuffer = b->texture = b->depth_rb = 0;
    return false;
  }
  g->glViewport(0, 0, w, h);
  return true;
}

/* New storage for the same texture, renderbuffer and FBO names. */
static bool ezcore_gpu_resize_framebuffer(struct ezcore_gpu_gl_body *b,
                                         struct ezcore_gl_table *g, int w,
                                         int h) {
  if (!b || !b->framebuffer) return false;
  if (b->width == w && b->height == h) return true;
  g->glBindTexture(GL_TEXTURE_2D, b->texture);
  g->glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, w, h, 0, GL_RGBA,
                  GL_UNSIGNED_BYTE, NULL);
  if (b->depth_rb) {
    g->glBindRenderbuffer(GL_RENDERBUFFER, b->depth_rb);
    g->glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, w, h);
  }
  g->glBindFramebuffer(GL_FRAMEBUFFER, b->framebuffer);
  if (g->glCheckFramebufferStatus(GL_FRAMEBUFFER) != GL_FRAMEBUFFER_COMPLETE)
    return false;
  b->width = w;
  b->height = h;
  g->glViewport(0, 0, w, h);
  return true;
}

#endif /* EZCORE_GPU_GL_SHARED_H */
