// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* GL/GLES context body: the windowing backend's private layout.
 *
 * Separate from ezcore_gpu_internal.h on purpose. The shared header is
 * included by the Vulkan backend, which has no GL headers at all; leaving the
 * GL function table in there would make a Vulkan-only build fail to compile
 * for a type it never uses. ezcore_gpu_gl_table.h pulls in PFNGL* types from
 * <GLES3/gl3.h>, so anything including it must already have that header.
 */
#ifndef EZCORE_GPU_GL_BODY_H
#define EZCORE_GPU_GL_BODY_H

#include "ezcore_gpu_internal.h"
#include "ezcore_gpu_gl_table.h"

#if defined(__linux__) || defined(__ANDROID__)
/* GLES3.h is self-contained and provides every PFNGL* type the table needs.
 * It is present in both the Android NDK and mesa/libglvnd on desktop, which
 * is what lets one backend file serve Android and Linux. */
#include <GLES3/gl3.h>
#elif defined(_WIN32)
/* The Windows SDK's own GL headers (also shipped by llvm-mingw). gl.h has the
 * GL 1.1 types, glcorearb.h the modern PFNGL* types the entry-point table
 * declares, and wglext.h the WGL extension tokens and prototypes. Including
 * them is a compile-time dependency only -- the runtime still resolves every
 * entry point at run time and never links opengl32. */
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
/* glcorearb.h BEFORE gl.h, and that order is load-bearing. glcorearb.h
 * redeclares the GL 1.1 entry points (glGenTextures, glDrawArrays, ...) with
 * APIENTRYP without guarding them, while gl.h wraps its own in #ifndef -- so
 * with gl.h first the two typedefs collide and the PFNGL* names for those
 * functions come out as the wrong calling convention. With glcorearb first,
 * gl.h's guarded block defers to it and one consistent set exists. gl.h is
 * still needed for the GL 1.1 constants, which glcorearb.h does not carry. */
#include <GL/glcorearb.h>
#include <GL/gl.h>
#include <GL/wglext.h>
#endif

struct ezcore_gpu_gl_body {
  struct ezcore_gpu_context head;

  void *display;  /* EGLDisplay / HDC / NSOpenGLContext*  */
  void *surface;  /* EGLSurface  / HWND  / NSOpenGLContext* */
  void *context;  /* EGLContext  / HGLRC  / NSOpenGLContext* */

  unsigned framebuffer; /* GLuint FBO the core renders into    */
  unsigned texture;     /* GLuint colour attachment           */
  unsigned depth_rb;    /* GLuint depth/stencil, 0 if none     */
  int width, height;

  /* Desktop GL on X11 uses a GLX context so GLX-based core loaders can see
   * it; GLES and non-X11 platforms keep the EGL path. */
  bool glx;

  /* Resolved per context, never linked: the runtime must stay loadable on a
   * machine with no GPU (the GPU render-context design, PLATFORM.md §6). */
  void *(*get_proc_address_fn)(const char *);

  struct ezcore_gl_table {
#define EZ_DECL_GL(type, name) type name;
    EZ_GL_FOREACH(EZ_DECL_GL)
#undef EZ_DECL_GL
  } gl;
};

#endif /* EZCORE_GPU_GL_BODY_H */
