// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* Windows render context: WGL backend (the GPU render-context design).
 *
 * The Windows counterpart of ezcore_gpu_egl.c, and the same design: create a
 * GL context on an offscreen drawable, hand the core an FBO to render into,
 * and resolve every GL entry point at run time. Only the OS calls differ --
 * HDC + pixel format + HGLRC instead of EGLDisplay/EGLConfig/EGLContext -- so
 * the FBO builder, the entry-point table and the public entry points come
 * from the shared headers.
 *
 * HEADLESS BY CONSTRUCTION. A core renders into the FBO this file creates,
 * never into a window, so there is no reason to open one: the drawable is a
 * hidden 1x1 window, which is the one offscreen surface every WGL
 * implementation has (pbuffers need WGL_ARB_pbuffer, and a pbuffer's pixels
 * are not what a core reads back anyway). The window is never shown.
 *
 * NO LINK-TIME GL DEPENDENCY. opengl32.dll is opened with the existing
 * ez_dyn_* seam, exactly like libEGL on Linux, so `ezcore_load` still works on
 * a Windows machine with no GPU. Its GL 1.1 entry points are exported by the
 * DLL itself; everything newer is reached through wglGetProcAddress, with
 * opengl32.dll as the fallback because wglGetProcAddress legitimately returns
 * NULL for 1.1 functions (the extension mechanism only covers what came
 * after).
 *
 * The library is kept loaded for the life of the process: a window class and
 * a window belong to it, and unloading it under a live context is how a
 * teardown crashes instead of returning.
 */
#include "ezcore_gpu_gl_body.h"
#include "ezcore_gpu_gl_shared.h"

#include "dynload.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)

/* --- opengl32.dll, opened at run time ----------------------------------- */
struct wgl_api {
  HGLRC (*CreateContext)(HDC);
  BOOL (*DeleteContext)(HGLRC);
  BOOL (*MakeCurrent)(HDC, HGLRC);
  HDC (*GetCurrentDC)(void);
  HGLRC (*GetCurrentRC)(void);
  PROC (*GetProcAddress)(LPCSTR);
  int (*DescribePixelFormat)(HDC, int, UINT, LPPIXELFORMATDESCRIPTOR);
  BOOL (*SetPixelFormat)(HDC, int, const PIXELFORMATDESCRIPTOR *);
  int (*ChoosePixelFormat)(HDC, const PIXELFORMATDESCRIPTOR *);
  BOOL (*SwapBuffers)(HDC);
};

static struct wgl_api g_wgl;
static void *g_opengl32;
static bool g_wgl_probed;

/* The hidden window, created once and reused. A window class can only be
 * registered once per process, so the class name is fixed and a second
 * registration returning "class exists" is treated as success. */
static HWND g_window;
static HDC g_window_dc;

#define WGL_CLASS_NAME "ezcore_wgl_offscreen"

static LRESULT CALLBACK wgl_wndproc(HWND hwnd, UINT msg, WPARAM wp,
                                   LPARAM lp) {
  return DefWindowProcA(hwnd, msg, wp, lp);
}

static bool wgl_open_library(char *err, size_t err_len) {
  if (g_wgl_probed) return g_opengl32 != NULL;
  g_wgl_probed = true;

  char probe_err[160] = {0};
  g_opengl32 = ez_dyn_open("opengl32.dll", probe_err, sizeof(probe_err));
  if (!g_opengl32) {
    if (err && err_len)
      snprintf(err, err_len, "opengl32.dll could not be loaded: %s",
               probe_err);
    return false;
  }
#define WGL_REQ(field, name)                                             \
  do {                                                                  \
    *(void **)(&g_wgl.field) = ez_dyn_sym(g_opengl32, name);             \
    if (!g_wgl.field) {                                                 \
      if (err && err_len)                                               \
        snprintf(err, err_len, "opengl32.dll has no %s", name);          \
      ez_dyn_close(g_opengl32);                                          \
      g_opengl32 = NULL;                                                \
      return false;                                                     \
    }                                                                   \
  } while (0);
  WGL_REQ(CreateContext, "wglCreateContext")
  WGL_REQ(DeleteContext, "wglDeleteContext")
  WGL_REQ(MakeCurrent, "wglMakeCurrent")
  WGL_REQ(GetCurrentDC, "wglGetCurrentDC")
  WGL_REQ(GetCurrentRC, "wglGetCurrentContext")
  WGL_REQ(GetProcAddress, "wglGetProcAddress")
  WGL_REQ(DescribePixelFormat, "wglDescribePixelFormat")
  WGL_REQ(SetPixelFormat, "wglSetPixelFormat")
  WGL_REQ(ChoosePixelFormat, "wglChoosePixelFormat")
  WGL_REQ(SwapBuffers, "wglSwapBuffers")
#undef WGL_REQ
  return true;
}

/* The hidden window that gives us an HDC with a pixel format. Created once;
 * every context in the process shares it, which is what WGL requires anyway
 * (a window's pixel format is set once). */
static bool wgl_ensure_window(char *err, size_t err_len) {
  if (g_window) return true;
  HINSTANCE inst = GetModuleHandleA(NULL);
  WNDCLASSA wc;
  memset(&wc, 0, sizeof(wc));
  wc.lpfnWndProc = wgl_wndproc;
  wc.hInstance = inst;
  wc.lpszClassName = WGL_CLASS_NAME;
  if (!RegisterClassA(&wc) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
    if (err && err_len)
      snprintf(err, err_len, "RegisterClass failed (%lu)",
               (unsigned long)GetLastError());
    return false;
  }
  /* WS_POPUP and never ShowWindow: the window exists only to own a DC. */
  g_window = CreateWindowExA(0, WGL_CLASS_NAME, "ezcore", WS_POPUP, 0, 0, 1, 1,
                             NULL, NULL, inst, NULL);
  if (!g_window) {
    if (err && err_len)
      snprintf(err, err_len, "CreateWindowEx failed (%lu)",
               (unsigned long)GetLastError());
    return false;
  }
  g_window_dc = GetDC(g_window);
  if (!g_window_dc) {
    if (err && err_len) snprintf(err, err_len, "GetDC failed");
    return false;
  }
  return true;
}

/* wglGetProcAddress returns NULL for GL 1.1 entry points (they are exported
 * by opengl32.dll itself), and some drivers return the sentinel values
 * 1/2/3/-1 for "not supported" instead of NULL. Both are treated as "try the
 * DLL", and a sentinel is never handed to a core as a callable pointer. */
static void *wgl_get_proc(const char *name) {
  PROC p = g_wgl.GetProcAddress ? g_wgl.GetProcAddress(name) : NULL;
  if (!p && g_opengl32) p = (PROC)ez_dyn_sym(g_opengl32, name);
  if (p == (PROC)1 || p == (PROC)2 || p == (PROC)3 || p == (PROC)-1) p = NULL;
  return (void *)p;
}

static void *wgl_get_proc_shim(const char *name) { return wgl_get_proc(name); }

/* --- pixel format and context ------------------------------------------ */

/* A pixel format with a real depth/stencil buffer and a double-buffered RGBA
 * colour buffer, matching the EGL config attributes. Describe/Choose are
 * retried without depth when the first descriptor is refused, because a
 * driver running under a remote session may offer no depth-capable format on
 * a hidden window, and a colour-only context still renders the FBO (the depth
 * buffer the core uses lives in the FBO's renderbuffer, not in the window).
 */
static bool wgl_set_pixel_format(HDC dc, char *err, size_t err_len) {
  PIXELFORMATDESCRIPTOR want;
  memset(&want, 0, sizeof(want));
  want.nSize = sizeof(want);
  want.nVersion = 1;
  want.dwFlags = PFD_DRAW_TO_WINDOW | PFD_SUPPORT_OPENGL | PFD_DOUBLEBUFFER;
  want.iPixelType = PFD_TYPE_RGBA;
  want.cColorBits = 32;
  want.cAlphaBits = 8;
  want.cDepthBits = 24;
  want.cStencilBits = 8;
  want.iLayerType = PFD_MAIN_PLANE;

  int fmt = g_wgl.ChoosePixelFormat(dc, &want);
  if (fmt <= 0) {
    want.cDepthBits = 0;
    want.cStencilBits = 0;
    fmt = g_wgl.ChoosePixelFormat(dc, &want);
  }
  if (fmt <= 0) {
    if (err && err_len)
      snprintf(err, err_len, "ChoosePixelFormat found no usable format (%lu)",
               (unsigned long)GetLastError());
    return false;
  }
  PIXELFORMATDESCRIPTOR have;
  memset(&have, 0, sizeof(have));
  have.nSize = sizeof(have);
  have.nVersion = 1;
  if (!g_wgl.DescribePixelFormat(dc, fmt, sizeof(have), &have)) {
    if (err && err_len)
      snprintf(err, err_len, "DescribePixelFormat failed (%lu)",
               (unsigned long)GetLastError());
    return false;
  }
  if (!g_wgl.SetPixelFormat(dc, fmt, &have)) {
    if (err && err_len)
      snprintf(err, err_len, "SetPixelFormat failed (%lu)",
               (unsigned long)GetLastError());
    return false;
  }
  return true;
}

/* Bare GL 1.1 context. Creating one is what makes wglGetProcAddress usable:
 * the WGL extension entry points it returns only exist once a context is
 * current, so every extension-based path has to go through this first. */
static HGLRC wgl_legacy_context(HDC dc) {
  HGLRC rc = g_wgl.CreateContext(dc);
  if (!rc) return NULL;
  if (!g_wgl.MakeCurrent(dc, rc)) {
    g_wgl.DeleteContext(rc);
    return NULL;
  }
  return rc;
}

/* Version ladder for a core-profile request, the same idea as the GLX one:
 * the exact request first, then versions a software driver is likely to
 * accept. */
static const int kCoreVersions[][2] = {{4, 6}, {4, 5}, {4, 3}, {4, 0},
                                      {3, 3}, {3, 2}, {3, 1}, {3, 0}};

/* Creates the context the core asked for. `attribs` may be NULL (the
 * WGL_ARB_create_context function is not there), in which case only the
 * legacy path exists. Returns the context, made current, or NULL. */
static HGLRC wgl_create_context(HDC dc, enum ezcore_gpu_api api,
                               unsigned version_major,
                               unsigned version_minor, char *err,
                               size_t err_len) {
  PFNWGLCREATECONTEXTATTRIBSARBPROC create_attribs =
      (PFNWGLCREATECONTEXTATTRIBSARBPROC)wgl_get_proc(
          "wglCreateContextAttribsARB");

  HGLRC legacy = NULL;
  if (!create_attribs) {
    legacy = wgl_legacy_context(dc);
    if (!legacy && err && err_len)
      snprintf(err, err_len, "wglCreateContext failed (%lu)",
               (unsigned long)GetLastError());
    return legacy;
  }

  /* The extension entry point only resolves with a context current, so a
   * legacy context is created (and stays current) for the calls below. It is
   * deleted by the caller once the real one is current, or here on failure. */
  legacy = wgl_legacy_context(dc);
  if (!legacy) {
    if (err && err_len)
      snprintf(err, err_len, "wglCreateContext failed (%lu)",
               (unsigned long)GetLastError());
    return NULL;
  }

  const bool want_core = api == EZCORE_GPU_OPENGL_CORE;
  const bool want_es = api == EZCORE_GPU_OPENGLES2 ||
                       api == EZCORE_GPU_OPENGLES3;
  int attr[10];
  HGLRC rc = NULL;
  unsigned attempts = 0;

  /* Exact request first. A driver answers an out-of-range version with
   * ERROR_INVALID_VERSION_ARB, not a crash, but clamping to published desktop
   * GL versions keeps the message honest. */
  unsigned major = version_major, minor = version_minor;
  if (want_es) {
    major = 0; /* the ES profile attributes carry no version here */
    minor = 0;
  } else if (major > 4 || (major == 4 && minor > 6)) {
    major = 4;
    minor = 6;
  } else if (major == 3 && minor > 3) {
    minor = 3;
  } else if (major == 2 && minor > 1) {
    minor = 1;
  }
  for (int step = -1; step < (int)(sizeof(kCoreVersions) / sizeof(kCoreVersions[0])) + 1;
       step++) {
    int k = 0;
    if (step == -1) {
      if (major) {
        attr[k++] = WGL_CONTEXT_MAJOR_VERSION_ARB;
        attr[k++] = (int)major;
        attr[k++] = WGL_CONTEXT_MINOR_VERSION_ARB;
        attr[k++] = (int)minor;
      }
    } else if (step < (int)(sizeof(kCoreVersions) / sizeof(kCoreVersions[0]))) {
      /* The ladder is only walked for a core-profile request; a plain GL
       * request takes its exact version and then defaults. */
      if (!want_core) break;
      attr[k++] = WGL_CONTEXT_MAJOR_VERSION_ARB;
      attr[k++] = kCoreVersions[step][0];
      attr[k++] = WGL_CONTEXT_MINOR_VERSION_ARB;
      attr[k++] = kCoreVersions[step][1];
    }
    if (want_core) {
      attr[k++] = WGL_CONTEXT_PROFILE_MASK_ARB;
      attr[k++] = WGL_CONTEXT_CORE_PROFILE_BIT_ARB;
    } else if (want_es) {
      attr[k++] = WGL_CONTEXT_PROFILE_MASK_ARB;
      attr[k++] = WGL_CONTEXT_ES2_PROFILE_BIT_EXT;
    } else if (api == EZCORE_GPU_OPENGL) {
      attr[k++] = WGL_CONTEXT_PROFILE_MASK_ARB;
      attr[k++] = WGL_CONTEXT_COMPATIBILITY_PROFILE_BIT_ARB;
    }
    attr[k] = 0;
    attempts++;
    rc = create_attribs(dc, NULL, attr);
    if (rc) break;
  }
  if (!rc) {
    attempts++;
    rc = create_attribs(dc, NULL, (const int[]){0});
  }
  if (!rc) {
    if (err && err_len)
      snprintf(err, err_len,
               "wglCreateContextAttribsARB failed after %u attribute "
               "attempts (%lu)",
               attempts, (unsigned long)GetLastError());
    g_wgl.MakeCurrent(dc, NULL);
    g_wgl.DeleteContext(legacy);
    return NULL;
  }
  if (!g_wgl.MakeCurrent(dc, rc)) {
    if (err && err_len)
      snprintf(err, err_len, "wglMakeCurrent failed for the new context (%lu)",
               (unsigned long)GetLastError());
    g_wgl.DeleteContext(rc);
    g_wgl.MakeCurrent(dc, NULL);
    g_wgl.DeleteContext(legacy);
    return NULL;
  }
  /* The legacy context served its purpose: the extension entry points are
   * resolved and the real context is current. */
  g_wgl.DeleteContext(legacy);
  return rc;
}

#endif /* _WIN32 */

/* ============================ public entry points ======================== */

enum ezcore_gpu_init_result ezcore_gpu_platform_init(
    struct ezcore_gpu_context **out, enum ezcore_gpu_api api,
    unsigned version_major, unsigned version_minor, bool headless, char *err,
    size_t err_len) {
#if !defined(_WIN32)
  (void)out; (void)api; (void)version_major; (void)version_minor;
  (void)headless;
  if (err && err_len) snprintf(err, err_len, "no WGL backend on this platform");
  return EZCORE_GPU_INIT_UNAVAILABLE;
#else
  (void)headless; /* the hidden window is offscreen by construction */
  if (!out) {
    if (err && err_len) snprintf(err, err_len, "ezcore_gpu_init: out is NULL");
    return EZCORE_GPU_INIT_FAILED;
  }
  *out = NULL;
  if (api == EZCORE_GPU_VULKAN || api == EZCORE_GPU_NONE) {
    if (err && err_len) snprintf(err, err_len, "WGL cannot make that context");
    return EZCORE_GPU_INIT_UNSUPPORTED;
  }
  if (!wgl_open_library(err, err_len)) return EZCORE_GPU_INIT_UNSUPPORTED;
  if (!wgl_ensure_window(err, err_len)) return EZCORE_GPU_INIT_UNSUPPORTED;
  if (!wgl_set_pixel_format(g_window_dc, err, err_len))
    return EZCORE_GPU_INIT_UNSUPPORTED;

  HGLRC rc = wgl_create_context(g_window_dc, api, version_major,
                                version_minor, err, err_len);
  if (!rc) return EZCORE_GPU_INIT_UNSUPPORTED;

  struct ezcore_gpu_gl_body *b = calloc(1, sizeof(*b));
  if (!b) {
    if (err && err_len) snprintf(err, err_len, "out of memory");
    g_wgl.MakeCurrent(g_window_dc, NULL);
    g_wgl.DeleteContext(rc);
    return EZCORE_GPU_INIT_FAILED;
  }
  b->head.backend = EZCORE_BACKEND_WINDOW;
  b->head.api = api;
  b->head.version_major = version_major ? version_major : 3;
  b->head.version_minor = version_minor;
  b->head.headless = headless;
  b->display = (void *)g_window_dc;
  b->surface = (void *)g_window;
  b->context = (void *)rc;
  b->get_proc_address_fn = wgl_get_proc_shim;

  if (!ezcore_gpu_resolve_gl(wgl_get_proc_shim, &b->gl, err, err_len)) {
    g_wgl.MakeCurrent(g_window_dc, NULL);
    g_wgl.DeleteContext(rc);
    free(b);
    return EZCORE_GPU_INIT_UNSUPPORTED;
  }
  if (!ezcore_gpu_make_framebuffer(b, &b->gl, 64, 64, true, err, err_len)) {
    g_wgl.MakeCurrent(g_window_dc, NULL);
    g_wgl.DeleteContext(rc);
    free(b);
    return EZCORE_GPU_INIT_FAILED;
  }
  *out = &b->head;
  return EZCORE_GPU_INIT_OK;
#endif
}

void ezcore_gpu_platform_destroy(struct ezcore_gpu_context *ctx) {
#if defined(_WIN32)
  if (!ctx) return;
  struct ezcore_gpu_gl_body *b = (struct ezcore_gpu_gl_body *)ctx;
  HDC dc = (HDC)b->display;
  /* The FBO and its texture belong to this context, so they are deleted while
   * it is still current -- after wglMakeCurrent(NULL) the names are invalid
   * and a long session that creates and drops contexts would leak a texture,
   * a renderbuffer and an FBO per cycle. Guarded on the table being resolved
   * (a context can be destroyed after a partial init).
   */
  if (dc && b->context && g_wgl.MakeCurrent &&
      g_wgl.MakeCurrent(dc, (HGLRC)b->context)) {
    struct ezcore_gl_table *g = &b->gl;
    if (g->glDeleteFramebuffers && b->framebuffer)
      g->glDeleteFramebuffers(1, &b->framebuffer);
    if (g->glDeleteTextures && b->texture) g->glDeleteTextures(1, &b->texture);
    if (g->glDeleteRenderbuffers && b->depth_rb)
      g->glDeleteRenderbuffers(1, &b->depth_rb);
  }
  if (dc && g_wgl.MakeCurrent) g_wgl.MakeCurrent(dc, NULL);
  if (b->context && g_wgl.DeleteContext)
    g_wgl.DeleteContext((HGLRC)b->context);
  free(b);
  /* The hidden window and opengl32.dll stay for the process: the window
   * class is process-wide, and a later context reuses both. */
#else
  (void)ctx;
#endif
}

bool ezcore_gpu_platform_is_current(struct ezcore_gpu_context *ctx) {
#if defined(_WIN32)
  if (!ctx) return false;
  struct ezcore_gpu_gl_body *b = (struct ezcore_gpu_gl_body *)ctx;
  return g_wgl.GetCurrentRC &&
         g_wgl.GetCurrentRC() == (HGLRC)b->context;
#else
  (void)ctx;
  return false;
#endif
}

unsigned ezcore_gpu_platform_current_framebuffer(struct ezcore_gpu_context *ctx) {
#if defined(_WIN32)
  if (!ctx) return 0;
  return ((struct ezcore_gpu_gl_body *)ctx)->framebuffer;
#else
  (void)ctx;
  return 0;
#endif
}

void *ezcore_gpu_platform_get_proc_address(struct ezcore_gpu_context *ctx,
                                           const char *name) {
#if defined(_WIN32)
  if (!ctx || !name) return NULL;
  struct ezcore_gpu_gl_body *b = (struct ezcore_gpu_gl_body *)ctx;
  if (!b->get_proc_address_fn) return NULL;
  return b->get_proc_address_fn(name);
#else
  (void)ctx; (void)name;
  return NULL;
#endif
}

void ezcore_gpu_platform_notify_reset(struct ezcore_gpu_context *ctx) {
  /* GL resources are invalidated by the driver on reset, not by us; the
   * generation counter is what a caller can observe. */
  if (ctx) ctx->generation++;
}

bool ezcore_gpu_platform_supported(enum ezcore_gpu_api api) {
#if defined(_WIN32)
  if (api == EZCORE_GPU_NONE || api == EZCORE_GPU_VULKAN) return false;
  char err[160] = {0};
  return wgl_open_library(err, sizeof(err));
#else
  (void)api;
  return false;
#endif
}

bool ezcore_gpu_platform_resize(struct ezcore_gpu_context *ctx, int w, int h) {
#if defined(_WIN32)
  struct ezcore_gpu_gl_body *b = (struct ezcore_gpu_gl_body *)ctx;
  return ezcore_gpu_resize_framebuffer(b, b ? &b->gl : NULL, w, h);
#else
  (void)ctx; (void)w; (void)h;
  return false;
#endif
}
