// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* ezCore runtime — loads a libretro core dylib and forwards the session API.
 * Desktop/Android path: dynload seam at runtime after sha256 verification.
 * iOS path: cores are linked/bundled; ezcore_load resolves bundled symbols.
 *
 * Input: ezcore_reset() deliberately releases every held button (all four
 * ports) before dispatching retro_reset(). Frontends sample the pad
 * asynchronously, so a button still down at the instant the user taps reset
 * would otherwise stay latched in the session's input_buttons and the core
 * would read 1 for that bit on every subsequent frame — the character keeps
 * moving after a reset. Reset means a clean slate, input included.
 */
#include "ezcore_runtime.h"

/* P8: the GPU render-context seam (the GPU render-context design).
 *
 * libretro_vulkan.h is vendored, but it includes <vulkan/vulkan.h> and the
 * project does not have the Vulkan SDK. Including it would make the RUNTIME
 * require the SDK at build time, which is the dependency the maintainer ruled
 * out. The one struct ezCORE needs from it is mirrored, pointer-for-pointer,
 * in ezcore_gpu_internal.h with the source line recorded. */
#include "ezcore_gpu.h"
#include "ezcore_gpu_internal.h"

#include "dynload.h"
#include "ezcore_audio_internal.h"
#include "ezcore_content_map.h"
#include "ezcore_file_replace.h"
#include "ezcore_path.h"
#include <stdatomic.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#include <direct.h>
#include <sys/stat.h>
#include <windows.h>
#else
#include <dirent.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

#include "libretro.h"

/* ---- Core options & capability storage (host-owned deep copies) ---- */

/* Core options API version reported to cores via GET_CORE_OPTIONS_VERSION.
 * 0x10000 = v1, 0x20000 = v2 (categories, intl). */
#define EZCORE_CORE_OPTIONS_VERSION 0x20000u

/* A deep-copied core option definition.  All char* fields are heap-owned
 * by the runtime; the values/labels arrays are NULL-terminated. */
struct ezcore_core_option {
  char *key;
  char *desc;
  char *value;          /* current value — a frontend-set selection    */
  char *default_value;  /* deep copy of the core's default_value       */
  char **values;        /* NULL-terminated array of deep-copied values */
  char **labels;        /* parallel array of labels (may hold NULL)    */
  unsigned num_values;  /* non-NULL entries in values/labels            */
  bool visible;         /* hidden by SET_CORE_OPTIONS_DISPLAY?          */
};

/* A deep-copied retro_input_descriptor. */
struct ezcore_input_desc {
  unsigned port;
  unsigned device;
  unsigned index;
  unsigned id;
  char *description;
};

/* A deep-copied retro_controller_description. */
struct ezcore_controller_desc {
  char *desc;
  unsigned id;
};

/* One emulated input port with its supported device types. */
struct ezcore_controller_port {
  struct ezcore_controller_desc *types;  /* length == num_types           */
  unsigned num_types;
};

/* A deep-copied retro_memory_descriptor.  ptr is intentionally NOT
 * copied — it aliases core-owned memory valid for the session lifetime. */
struct ezcore_mem_desc {
  uint64_t flags;
  void *ptr;            /* core-owned — not freed by the runtime */
  size_t offset;
  size_t start;
  size_t select;
  size_t disconnect;
  size_t len;
  char *addrspace;      /* deep copy */
};

static char *ezcore_strdup(const char *s) {
  if (!s) return NULL;
  size_t len = strlen(s);
  char *copy = (char *)malloc(len + 1);
  if (copy) memcpy(copy, s, len + 1);
  return copy;
}

/* Frees one option array, including every string it owns. */
static void free_option_array(struct ezcore_core_option *options,
                              unsigned count) {
  for (unsigned i = 0; i < count; i++) {
    struct ezcore_core_option *co = &options[i];
    free(co->key);
    free(co->desc);
    free(co->value);
    free(co->default_value);
    if (co->values) {
      for (unsigned j = 0; j < co->num_values; j++) free(co->values[j]);
      free(co->values);
    }
    if (co->labels) {
      for (unsigned j = 0; j < co->num_values; j++) free(co->labels[j]);
      free(co->labels);
    }
  }
  free(options);
}

struct ezcore_session {
  void *handle;
  char core_path[1024];
  /* libretro entry points */
  void (*retro_init)(void);
  void (*retro_deinit)(void);
  unsigned (*retro_api_version)(void);
  void (*retro_get_system_info)(struct retro_system_info *);
  void (*retro_get_system_av_info)(struct retro_system_av_info *);
  bool (*retro_load_game)(const struct retro_game_info *);
  void (*retro_run)(void);
  void (*retro_reset)(void);
  /* Optional: the core chooses a port's input device through it. NULL when
   * the core does not export it, in which case a device choice is kept for
   * the record but cannot be forwarded. */
  void (*retro_set_controller_port_device)(unsigned, unsigned);
  /* What each port was last set to, so a choice made before load_game can be
   * re-sent after it (cores reset their ports while loading) and so the app
   * can read back what it selected. */
  unsigned controller_device[4];
  /* Optional in practice (NULL-checked): where cores flush battery saves and
   * caches as a game closes. */
  void (*retro_unload_game)(void);
  /* Legacy memory API: some cores expose SRAM only through these. */
  void *(*retro_get_memory_data)(unsigned);
  size_t (*retro_get_memory_size)(unsigned);
  /* Optional cheat entry points: NULL-checked at every call. */
  void (*retro_cheat_reset)(void);
  void (*retro_cheat_set)(unsigned, bool, const char *);
  /* Save states are core-optional: NULL-checked at every call. */
  size_t (*retro_serialize_size)(void);
  bool (*retro_serialize)(void *, size_t);
  bool (*retro_unserialize)(const void *, size_t);
  /* latest video frame (owned, XRGB8888) */
  uint32_t *frame;
  unsigned frame_w, frame_h;
  enum retro_pixel_format pixfmt;
  /* audio ring (stereo s16) */
  int16_t *audio;
  size_t audio_cap, audio_len;
  /* input state: per-port button bitmask (up to 4 ports) */
  uint32_t input_buttons[4];
  /* P3 devices. Analog: [port][stick: left/right][axis: x/y]. */
  int16_t analog[4][2][2];
  /* Mouse deltas the host reported since the last frame (pending), and the
   * snapshot every read during the current frame returns (frame). */
  int32_t mouse_pending_dx, mouse_pending_dy;
  int16_t mouse_frame_dx, mouse_frame_dy;
  uint32_t mouse_buttons; /* bit = RETRO_DEVICE_ID_MOUSE_* */
  uint8_t keys[(RETROK_LAST + 7) / 8];
  retro_keyboard_event_t keyboard_cb;
  int16_t pointer_x, pointer_y;
  bool pointer_pressed;
  char name[128];
  char version[64];
  /* Where this content's battery save lives, derived once from the game
   * location and the save directory in ezcore_load_game. Empty means no
   * persistence (no save directory, or content loaded without a path). */
  char save_path[1024];
  unsigned char *battery_flushed; /* what ezcore_battery_flush last wrote */
  size_t battery_flushed_len;
  /* The per-game save directory handed to the core (GET_SAVE_DIRECTORY).
   * Cores that save by file -- most SNES cores write <game>.srm there and
   * return no SAVE_RAM memory -- put their files in it, so it is one folder
   * per game inside the host's save location, and its files are backed up
   * exactly like the memory-interface save above. */
  char game_save_dir[1024];
  /* What the core told us through SET_SERIALIZATION_QUIRKS, as flags it
   * asked for that this host can honour or must refuse. See
   * ezcore_serialization_flags. */
  uint64_t serialization_quirks;
  bool game_loaded;
  bool inited;
  /* The core asked the frontend to shut the session down
   * (RETRO_ENVIRONMENT_SHUTDOWN). It is a request, not a teardown: the host
   * closes the game screen, and no further frame is run for this session.
   * The core writes it on the emulation thread, the host reads it from its
   * UI thread, so it is atomic. */
  atomic_bool shutdown_requested;
  /* --- Live AV record, kept while a game runs ---
   * What the picture and the sound are now, which is not what the core
   * reported at load: a core may switch resolution, aspect, frame rate or
   * orientation at any frame. base_* and fps start from
   * retro_get_system_av_info and are replaced by SET_GEOMETRY and
   * SET_SYSTEM_AV_INFO; aspect_ratio is the announced ratio, or width/height
   * when the core announced none; rotation is SET_ROTATION's quarter turns.
   * Answers to the core's own queries are recorded beside them so a
   * frontend test can see what the core was told. */
  unsigned base_w, base_h;
  double fps;
  double aspect_ratio;
  double sample_rate;
  unsigned rotation;
  ezcore_av_query_answers av_answers;
  bool av_answers_recorded;
  /* The speed the frontend runs this session at, answered to
   * GET_FASTFORWARDING and GET_THROTTLE_STATE, and what the core last learned
   * from each. Written by the host (the run loop applies its controls on the
   * thread that runs frames), read by the core inside retro_run. */
  ezcore_throttle_state throttle;
  bool fastforward_answered;
  bool fastforward_answer;
  bool throttle_answered;
  /* What the last GET_THROTTLE_STATE was answered, kept separately from
   * `throttle` because the core sees the state at the moment it asked, and a
   * later speed change must not rewrite the record of that answer. */
  ezcore_throttle_state throttle_answer;
  /* Content mapped from disk by ezcore_load_game_from_file, kept until
   * unload because the core may hold pointers into it for the session. */
  struct ezcore_content_map *content_map;
  /* --- Core options & capability surface (host-owned deep copies) --- */
  struct ezcore_core_option *core_options;
  unsigned num_core_options;
  /* Raised when the host changes an option value; consumed (cleared) by the
   * core's next RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE. */
  bool core_options_dirty;
  /* The core's own visibility callback (SET_CORE_OPTIONS_UPDATE_DISPLAY_
   * CALLBACK). The core re-hides or re-shows options by calling back into
   * env_cb with SET_CORE_OPTIONS_DISPLAY; the host calls it after a value
   * changes and after the game loads, as libretro.h describes. */
  retro_core_options_update_display_callback_t options_update_display;
  struct ezcore_input_desc *input_descs;
  unsigned num_input_descs;
  struct ezcore_controller_port *controller_ports;
  unsigned num_controller_ports;
  struct ezcore_mem_desc *mem_descs;
  unsigned num_mem_descs;
  /* --- GPU render context (the GPU render-context design) ---
   * The core's requested hw-render callback, kept verbatim so
   * GET_HW_RENDER_INTERFACE and SET_PROC_ADDRESS_CALLBACK can be answered from
   * the same source of truth. Owned by the core, not by us. */
  struct retro_hw_render_callback *hw_render_cb;
  /* The core's own extension lookup, announced through
   * SET_PROC_ADDRESS_CALLBACK (core -> frontend). Kept, never written. */
  struct retro_get_proc_address_interface core_proc_iface;
  /* The resolver the CORE shipped, captured before we install ours. Without
   * this, falling back to "the core's resolver" would call ourselves. */
  retro_hw_get_proc_address_t gpu_core_proc_address;
  /* The core's own context_reset / context_destroy, captured so the host shims
   * can chain to them. See hw_install_callbacks for why replacing rather than
   * chaining loses the core's GL resource creation entirely. */
  retro_hw_context_reset_t gpu_core_context_reset;
  retro_hw_context_reset_t gpu_core_context_destroy;
  struct ezcore_gpu_context *gpu;
  /* The interface we hand back from GET_HW_RENDER_INTERFACE, per API. GL and
   * Vulkan have DIFFERENT struct types behind the same tag, so one storage
   * slot is not enough and the core must be able to tell which it asked for. */
  struct retro_hw_render_interface hw_iface_gl;
  struct ezcore_hw_iface_vulkan hw_iface_vk;
  enum ezcore_gpu_api gpu_api;
  bool gpu_negotiated;
};

static ezcore_session *g_active = NULL;

/* ---- environment / callbacks (minimal v0 set; extended per TODO) ---- */

static char g_system_dir[1024] = {0};
/* The host's save location, as configured by ezcore_set_dirs, and a scratch
 * copy of the answer last given to a core. They are separate on purpose: a
 * core's GET_SAVE_DIRECTORY answer is per game, and writing it back over the
 * configured location would make every later game's save land in the first
 * game's folder. */
static char g_save_dir[1024] = {0};
static char g_save_answer[1024] = {0};

/* Rate the host's audio device runs at, in Hz. This is what a core is told
 * when it asks for the frontend's target rate, so it can resample its own
 * output instead of handing us its native clock.
 *
 * It matters because the fallback is not a default, it is the core's crystal:
 * SameBoy computes GB_get_clock_rate()/2 and reports 2097152 Hz -- its APU
 * sample clock -- when nobody answers. That is ~35 000 stereo frames per
 * emulated frame against a ring that holds 8192, and every platform sink in
 * the app rejects it as an invalid rate. Answering the question is the fix;
 * the core then resamples to something a device will actually open. */
#define EZCORE_DEFAULT_TARGET_SAMPLE_RATE 48000u
static uint32_t g_target_sample_rate = EZCORE_DEFAULT_TARGET_SAMPLE_RATE;

/* The player's identity, answered to GET_LANGUAGE and GET_USERNAME. A game
 * that asks for the language picks its text, and one that asks for a name
 * greets the player by it. The host sets both from its own settings; until
 * then, English and an empty name, which is what a core gets when nobody
 * answers at all -- except that it is answered, so the core does not log a
 * missing feature.
 *
 * The language is libretro's RETRO_LANGUAGE_* id, not a locale tag, because
 * that is the enum a core switches on. */
static unsigned g_language = 0; /* RETRO_LANGUAGE_ENGLISH */
static char g_username[64] = {0};

void ezcore_set_language(unsigned language) { g_language = language; }
void ezcore_set_username(const char *name) {
  if (!name) name = "";
  snprintf(g_username, sizeof(g_username), "%s", name);
}

/* ---- GPU shims handed to the core through retro_hw_render_callback ----
 *
 * The core stores these pointers and calls them. They route to the session's
 * GPU context, so a core that asks for hardware rendering gets a context that
 * is real rather than one the host merely claimed to have.
 *
 * `context_reset` is the one that matters most: libretro.h:4153 guarantees
 * that all of the core's GL resources are invalid after it, so a host that
 * does not mark the session unnegotiated here would keep serving a stale
 * interface for a context the core has just torn down. */

/* Signatures are libretro's own (libretro.h:5782-5790), not approximations:
 *   retro_hw_context_reset_t           -> void (void)
 *   retro_hw_get_current_framebuffer_t -> uintptr_t (void)
 *   retro_hw_get_proc_address_t        -> RETRO_CALLCONV retro_proc_address_t(const char *sym)
 * The third RETURNS the address; the first draft of this file used the
 * `void (const char *, void **)` shape and would have handed every core a NULL
 * proc address. */

/* The core calls this after creating (or recreating) its GL resources. */
static void hw_context_reset(void) {
  if (!g_active || !g_active->gpu) return;
  ezcore_gpu_notify_reset(g_active->gpu);
  g_active->gpu_negotiated = true;
  /* Then the core's own, which is where it creates its GL resources. */
  if (g_active->gpu_core_context_reset) g_active->gpu_core_context_reset();
}

/* The core calls this before its resources are destroyed, when it can. */
static void hw_context_destroy(void) {
  if (g_active && g_active->gpu_core_context_destroy) {
    g_active->gpu_core_context_destroy();
  }
  if (!g_active) return;
  /* The context itself survives -- the host owns it and will hand it back on
   * the next reset -- but anything the core cached from the interface is now
   * stale, so un-negotiate. Destroying the context here would be wrong: a core
   * that calls context_destroy on a fullscreen toggle must get the same
   * context back, not a new one. */
  g_active->gpu_negotiated = false;
}

/* The framebuffer a core should render into. For GL this is a real GLuint FBO
 * name; for Vulkan it is the image index, which is NOT a texture id and must
 * never be used as one. */
static uintptr_t hw_get_current_framebuffer(void) {
  if (!g_active || !g_active->gpu) return 0;
  return (uintptr_t)ezcore_gpu_current_framebuffer(g_active->gpu);
}

/* Resolve a core entry point through OUR context, not only through the core's
 * own resolver. Some drivers expose extensions only via the context that is
 * current, and a core asking before context_reset has a current context would
 * otherwise get NULL for a function that does exist. */
static retro_proc_address_t hw_get_proc_address(const char *name) {
  if (!g_active || !g_active->gpu || !name) return NULL;
  void *ours = ezcore_gpu_get_proc_address(g_active->gpu, name);
  if (ours) return (retro_proc_address_t)ours;
  /* Fall back to the core's own resolver, and note the recursion guard: the
   * core's resolver is what we just installed, so calling it here would call
   * ourselves. Its ORIGINAL is preserved in gpu_core_proc_address. */
  if (g_active->gpu_core_proc_address) {
    return g_active->gpu_core_proc_address(name);
  }
  return NULL;
}

/* Install the shims into the callback the core handed us, so its
 * context_reset/context_destroy/get_current_framebuffer calls land on us.
 * Called once, immediately after SET_HW_RENDER succeeds. */
static void hw_install_callbacks(struct retro_hw_render_callback *cb) {
  if (!cb) return;
  /* CHAIN, do not replace. libretro's contract is that the FRONTEND calls
   * context_reset; the core installs a callback and expects the host to run
   * it. The first version of this file overwrote the core's hook with the
   * host's shim, so the core's own resource-creation step never ran and a core
   * that allocates its textures in context_reset rendered with no textures at
   * all -- while every host-side assertion still passed, because the host
   * believed it had negotiated. The host's shim runs FIRST (so the session is
   * marked negotiated before the core can ask for the interface), then the
   * core's original. */
  if (cb->context_reset != hw_context_reset) {
    g_active->gpu_core_context_reset = cb->context_reset;
    cb->context_reset = hw_context_reset;
  }
  if (cb->context_destroy != hw_context_destroy) {
    g_active->gpu_core_context_destroy = cb->context_destroy;
    cb->context_destroy = hw_context_destroy;
  }
  /* Capture the core's own resolver BEFORE overwriting it, and only if it is
   * not already one of ours. A core that calls SET_HW_RENDER again (a
   * fullscreen toggle, a resolution change) would otherwise have its resolver
   * replaced by our own and then "preserved" as such, making the fallback in
   * hw_get_proc_address call itself. */
  if (cb->get_proc_address != hw_get_proc_address) {
    g_active->gpu_core_proc_address = cb->get_proc_address;
  }
  /* The core may already have set these; ours must win, because the core's
   * own implementations (RetroArch's included) assume its own frontend. */
  cb->get_current_framebuffer = hw_get_current_framebuffer;
  cb->get_proc_address = hw_get_proc_address;
}

/* ---- Log observation ----------------------------------------------------
 *
 * Cores log through the libretro log interface; the runtime itself reports a
 * handful of things straight to stderr (a refused Vulkan context, an existing
 * battery save of the wrong size). Both go through one observer here so a
 * frontend can show or record them without parsing stderr, which a GUI process
 * does not even have on Windows.
 *
 * The callback is process-wide and not synchronized: install it before a
 * session runs. It observes; it does not replace stderr, so the historical
 * behaviour survives a NULL hook and a registered one alike. */
static void (*g_log_cb)(int level, const char *msg, void *user) = NULL;
static void *g_log_user = NULL;

void ezcore_set_log_callback(void (*cb)(int level, const char *msg, void *user),
                             void *user) {
  g_log_cb = cb;
  g_log_user = user;
}

/* One formatted runtime diagnostic: stderr as before, the observer too. */
static void emit_log(int level, const char *fmt, ...) {
  char buf[2048];
  va_list args;
  va_start(args, fmt);
  vsnprintf(buf, sizeof(buf), fmt, args);
  va_end(args);
  fprintf(stderr, "%s", buf);
  if (g_log_cb) g_log_cb(level, buf, g_log_user);
}

static void bridge_log(enum retro_log_level level, const char *fmt, ...) {
  char buf[2048];
  va_list args, copy;
  va_start(args, fmt);
  /* stderr keeps the exact text a core wrote, at whatever length; the
   * observer gets a bounded copy of the same line. */
  va_copy(copy, args);
  vfprintf(stderr, fmt, copy);
  va_end(copy);
  vsnprintf(buf, sizeof(buf), fmt, args);
  va_end(args);
  if (g_log_cb) g_log_cb((int)level, buf, g_log_user);
}

/* True when [path] is already absolute for this platform: a leading
 * separator, or a Windows drive ("C:") or UNC prefix. */
static bool ezcore_is_abs_path(const char *path) {
  if (!path || !path[0]) return false;
#if defined(_WIN32)
  if (path[0] == '/' || path[0] == '\\') return true;
  return path[1] == ':';
#else
  return path[0] == '/';
#endif
}

/* Host-owned content directories. With folders configured, a core's own files
 * go there. With none, the core is answered with the current directory as an
 * absolute path, which stays valid if the process later changes directory.
 * The embedding app calls ezcore_set_dirs() with per-core folders before
 * loading a core that saves or needs system files (BIOS lives in the
 * app-managed vault, never here). */
static void ezcore_abs_dir(char *out, size_t out_len, const char *dir);

void ezcore_set_dirs(const char *system_dir, const char *save_dir) {
  /* Both are stored absolute. A core gets these strings back and resolves
   * them against its own working directory, so a relative one (a launcher
   * started one level up passes "../system") points somewhere else as soon
   * as the process changes directory -- and "." points at the working
   * directory itself, which is the one place a core's files must not go.
   * Every host passes its folders here, so the answer is the same for the
   * app, ezview and ezplay. */
  ezcore_abs_dir(g_system_dir, sizeof(g_system_dir), system_dir);
  ezcore_abs_dir(g_save_dir, sizeof(g_save_dir), save_dir);
}

/* Sets the rate reported to a core that asks the frontend for its target
 * sample rate. Call before ezcore_load_game: libretro asks while loading
 * content, so a value set afterwards is ignored by cores that already queried.
 * Out-of-range values are rejected rather than clamped -- a caller passing 0
 * or 4 MHz has a bug, and silently substituting 48000 would hide it.
 * Returns false for a rate a device cannot open, and leaves the current one. */
bool ezcore_set_target_sample_rate(unsigned rate) {
  if (rate < 8000u || rate > 192000u) return false;
  g_target_sample_rate = rate;
  return true;
}

unsigned ezcore_target_sample_rate(void) { return g_target_sample_rate; }

/* ---- Battery-save persistence -------------------------------------------
 *
 * libretro puts battery files on the frontend: a core exposes its save RAM
 * through retro_get_memory_data and expects the host to keep it, because the
 * core itself has nowhere to write. A host that skips that step runs a game
 * for an hour and loses the save.
 *
 * This is the small honest version of the contract: one file per game in the
 * host's save directory, read back before the core's first frame and written
 * when the session ends. A core with no battery RAM -- most of them -- sees
 * nothing at all. */

/* Same ceiling as ezcore_get_legacy_memory: a region larger than this is not
 * believable save memory, and persisting it would be an unbounded allocation
 * on a buggy core's say-so. */
#define EZCORE_SAVE_RAM_MAX (16u * 1024u * 1024u)

/* Writes this content's battery path into `out`, or an empty string when
 * there is nowhere to put it. No save directory means no persistence:
 * defaulting to the working directory would drop files next to whatever
 * launched the process. The content's basename names the file, so the same
 * dump stored at a different path keeps its save. */
static void ezcore_save_path_for(char *out, size_t out_len, const char *rom_path) {
  out[0] = '\0';
  if (!rom_path || !rom_path[0] || !g_save_dir[0]) return;
  const char *base = rom_path;
  for (const char *p = rom_path; *p; p++)
    if (*p == '/' || *p == '\\') base = p + 1;
  if (!base[0]) return;
  /* Replace the content extension (a dump's .gb, .gbc, .zip) so the file
   * carries the .srm name battery saves use everywhere else. */
  size_t stem = strlen(base);
  for (size_t i = stem; i > 0; i--) {
    if (base[i - 1] == '.') {
      if (i > 1) stem = i - 1;
      break;
    }
  }
  if (stem > 200) stem = 200; /* leave room for the directory and suffix */
  int n = snprintf(out, out_len, "%s/%.*s.srm", g_save_dir, (int)stem, base);
  if (n < 0 || (size_t)n >= out_len) out[0] = '\0';
}

/* Creates one directory and its parents. Returns false when the path exists
 * as a file, or cannot be created for want of permission. */
static bool ezcore_make_dirs(const char *path) {
  if (!path[0]) return false;
  char buf[1200];
  int n = snprintf(buf, sizeof(buf), "%s", path);
  if (n < 0 || (size_t)n >= sizeof(buf)) return false;
  for (char *p = buf + 1; *p; p++) {
    if (*p != '/' && *p != '\\') continue;
    char sep = *p;
    *p = '\0';
#if defined(_WIN32)
    ezcore_mkdir(buf);
#else
    ezcore_mkdir(buf, 0755);
#endif
    *p = sep;
  }
#if defined(_WIN32)
  ezcore_mkdir(buf);
#else
  ezcore_mkdir(buf, 0755);
#endif
  /* Existing is success: callers only care that the folder is there. */
#if defined(_WIN32)
  struct _stat st;
  return ezcore_stat(buf, &st) == 0 && (st.st_mode & _S_IFDIR);
#else
  struct stat st;
  return ezcore_stat(buf, &st) == 0 && S_ISDIR(st.st_mode);
#endif
}

/* The save directory a core is given: one folder per game inside the host's
 * save location, named after the content the same way its battery file is.
 * Cores that save by file (the SNES core writes <game>.srm) put everything
 * there, so two games never share a file name and the whole folder is what a
 * backup copies. Empty when no save directory is configured, which leaves
 * GET_SAVE_DIRECTORY answering with the working directory, as before. */
static void game_save_dir_derive(char *out, size_t out_len,
                                 const char *rom_path) {
  out[0] = '\0';
  if (!rom_path || !rom_path[0] || !g_save_dir[0]) return;
  const char *base = rom_path;
  for (const char *p = rom_path; *p; p++)
    if (*p == '/' || *p == '\\') base = p + 1;
  if (!base[0]) return;
  size_t stem = strlen(base);
  for (size_t i = stem; i > 0; i--) {
    if (base[i - 1] == '.') {
      if (i > 1) stem = i - 1;
      break;
    }
  }
  if (stem > 200) stem = 200;
  int n = snprintf(out, out_len, "%s/%.*s", g_save_dir, (int)stem, base);
  if (n < 0 || (size_t)n >= out_len) out[0] = '\0';
}

bool ezcore_game_save_dir_for(const char *content_path, char *out,
                              size_t out_len) {
  if (!out || out_len == 0) return false;
  game_save_dir_derive(out, out_len, content_path);
  return out[0] != '\0';
}

/* ---- Carrying old shared saves into a game's own folder ---------------- */

typedef struct {
  char dir[300];
  char file[201];
  char to[201];
} carry_entry;

static carry_entry g_carry[EZCORE_SAVE_CARRY_OVER_MAX];
static unsigned g_carry_count;

bool ezcore_set_save_carry_over(const char *const (*entries)[3],
                                unsigned count) {
  g_carry_count = 0;
  if (!entries) return true;
  if (count > EZCORE_SAVE_CARRY_OVER_MAX) return false;
  for (unsigned i = 0; i < count; i++) {
    for (int part = 0; part < 3; part++) {
      const char *v = entries[i][part];
      if (!v || !v[0]) return false;
    }
    if (strlen(entries[i][0]) >= sizeof(g_carry[i].dir) ||
        strlen(entries[i][1]) >= sizeof(g_carry[i].file) ||
        strlen(entries[i][2]) >= sizeof(g_carry[i].to))
      return false;
  }
  for (unsigned i = 0; i < count; i++) {
    snprintf(g_carry[i].dir, sizeof(g_carry[i].dir), "%s", entries[i][0]);
    snprintf(g_carry[i].file, sizeof(g_carry[i].file), "%s", entries[i][1]);
    snprintf(g_carry[i].to, sizeof(g_carry[i].to), "%s", entries[i][2]);
  }
  g_carry_count = count;
  return true;
}

/* Writes [data] to [path] through a temporary name and a rename, so an
 * interrupted write never leaves a half file that later looks complete. */
static bool carry_write(const char *path, const unsigned char *data, size_t len) {
  char tmp[1300];
  int n = snprintf(tmp, sizeof(tmp), "%s.ezcarry", path);
  if (n <= 0 || (size_t)n >= sizeof(tmp)) return false;
  FILE *f = ezcore_fopen(tmp, "wb");
  if (!f) return false;
  bool ok = fwrite(data, 1, len, f) == len;
  if (fclose(f) != 0) ok = false;
  if (!ok || !ezcore_file_replace(tmp, path)) {
    ezcore_remove(tmp);
    return false;
  }
  return true;
}

/* Copies each declared old shared save into the game's own save folder.
 *
 * Runs after the per-game folder exists and after the game's battery archive
 * was restored, and only when the core's folder holds nothing yet: a save the
 * runtime restored for this game always wins over the shared one. Every game
 * may receive the same copy, because the old file holds all games' saves and
 * the core picks its own out of it. The old file is only read. */
static void ezcore_carry_over_saves(const char *rom_path, const char *game_dir) {
  if (!g_carry_count || !rom_path || !game_dir[0]) return;
  /* A restored save is in the folder before the core starts; do not touch it. */
  ezcore_dir_iter *it = ezcore_dir_open(game_dir);
  if (!it) return;
  char name[300];
  bool is_dir = false;
  unsigned long long size = 0;
  bool empty = !ezcore_dir_next(it, name, sizeof(name), &is_dir, &size);
  ezcore_dir_close(it);
  if (!empty) return;

  const char *base = rom_path;
  for (const char *p = rom_path; *p; p++)
    if (*p == '/' || *p == '\\') base = p + 1;
  size_t stem = strlen(base);
  for (size_t i = stem; i > 0; i--) {
    if (base[i - 1] == '.') {
      if (i > 1) stem = i - 1;
      break;
    }
  }
  if (stem > 200) stem = 200;

  for (unsigned i = 0; i < g_carry_count; i++) {
    char source[1300], target[1300], name_out[400];
    snprintf(source, sizeof(source), "%s/%s/%s", g_system_dir, g_carry[i].dir,
             g_carry[i].file);
    FILE *in = ezcore_fopen(source, "rb");
    if (!in) continue;  /* nothing to carry for this game */
    /* The target name: %s becomes the content stem, the name these cores
     * give their per-game files. */
    const char *fmt = g_carry[i].to;
    const char *mark = strstr(fmt, "%s");
    if (mark) {
      snprintf(name_out, sizeof(name_out), "%.*s%.*s%s", (int)(mark - fmt), fmt,
               (int)stem, base, mark + 2);
    } else {
      snprintf(name_out, sizeof(name_out), "%s", fmt);
    }
    int n = snprintf(target, sizeof(target), "%s/%s", game_dir, name_out);
    if (n <= 0 || (size_t)n >= sizeof(target)) {
      fclose(in);
      continue;
    }
    FILE *existing = ezcore_fopen(target, "rb");
    if (existing) {
      fclose(existing);
      fclose(in);
      continue;
    }
    fseek(in, 0, SEEK_END);
    long len = ftell(in);
    fseek(in, 0, SEEK_SET);
    unsigned char *data = len > 0 ? (unsigned char *)malloc((size_t)len) : NULL;
    bool got = len > 0 && data && fread(data, 1, (size_t)len, in) == (size_t)len;
    fclose(in);
    if (!got || !carry_write(target, data, (size_t)len)) {
      emit_log(3, "[ezcore] cannot carry over a save into: %s\n", game_dir);
    }
    free(data);
  }
}

/* The session's battery-backed region, through whichever interface the core
 * offers: the legacy pair is the documented battery path, and a core that
 * only flags a memory descriptor keeps its save there instead. Callers own
 * the "is a game loaded" question; the pointer is only valid while the core
 * has the content loaded. */
static bool ezcore_battery_region(ezcore_session *s, void **ptr, size_t *len) {
  if (!s) return false;
  if (s->retro_get_memory_data && s->retro_get_memory_size) {
    void *p = s->retro_get_memory_data(RETRO_MEMORY_SAVE_RAM);
    size_t n = s->retro_get_memory_size(RETRO_MEMORY_SAVE_RAM);
    if (p && n && n <= EZCORE_SAVE_RAM_MAX) {
      *ptr = p;
      *len = n;
      return true;
    }
  }
  for (unsigned i = 0; i < s->num_mem_descs; i++) {
    const struct ezcore_mem_desc *md = &s->mem_descs[i];
    if (!(md->flags & RETRO_MEMDESC_SAVE_RAM)) continue;
    if (!md->ptr || !md->len || md->len > EZCORE_SAVE_RAM_MAX) continue;
    *ptr = (char *)md->ptr + md->offset;
    *len = md->len;
    return true;
  }
  return false;
}

/* Copies a saved battery image into the core's save RAM. A file of the wrong
 * size is a different cart revision or a damaged file: playing on from the
 * core's own initial fill beats a half-restored save. */
static void ezcore_battery_restore(ezcore_session *s, const char *path) {
  void *p;
  size_t n;
  if (!path[0] || !ezcore_battery_region(s, &p, &n)) return;
  FILE *f = ezcore_fopen(path, "rb");
  if (!f) return; /* no save yet: the first run of this content */
  unsigned char *buf = (unsigned char *)malloc(n);
  size_t got = buf ? fread(buf, 1, n, f) : 0;
  bool at_end = buf && fgetc(f) == EOF;
  fclose(f);
  /* A shorter file is the same save written before the core detected its
   * cart type: mGBA answers 1M of flash until the game reads the save
   * region, then the cart's real 32K. Restore it at the start of the region
   * and leave the rest at the core's erased fill; a file longer than the
   * region is a different cart revision and is still refused. */
  if (at_end && got == n)
    memcpy(p, buf, n);
  else if (at_end && got > 0 && got < n)
    memcpy(p, buf, got);
  else if (buf)
    emit_log(2, "[ezcore] ignoring battery save with the wrong size: %s\n", path);
  free(buf);
}

/* Writes a battery image, atomically: a half-written file must never replace
 * a good save, because the next load would splice two cart generations. The
 * caller passes the bytes rather than the core pointer because a core frees
 * its save buffer in retro_unload_game (SameBoy's GB_free releases mbc_ram),
 * so the region cannot be read once teardown has begun. */
static bool ezcore_battery_write(const char *path, const unsigned char *data,
                                 size_t len) {
  if (!path[0] || !data || !len) return false;
  char tmp[1200];
  int n = snprintf(tmp, sizeof(tmp), "%s.tmp", path);
  if (n < 0 || (size_t)n >= sizeof(tmp)) return false;
  FILE *f = ezcore_fopen(tmp, "wb");
  if (!f) {
    emit_log(3, "[ezcore] cannot write battery save: %s\n", path);
    return false;
  }
  bool ok = fwrite(data, 1, len, f) == len;
  if (fclose(f) != 0) ok = false;
  if (!ok || !ezcore_file_replace(tmp, path)) {
    ezcore_remove(tmp);
    emit_log(3, "[ezcore] cannot write battery save: %s\n", path);
    return false;
  }
  return true;
}

void ezcore_battery_flush(ezcore_session *s) {
  void *region;
  size_t len;
  if (!s || !s->game_loaded || !s->save_path[0] ||
      !ezcore_battery_region(s, &region, &len))
    return;
  if (s->battery_flushed && s->battery_flushed_len == len &&
      memcmp(s->battery_flushed, region, len) == 0)
    return;
  unsigned char *copy = (unsigned char *)malloc(len);
  if (!copy) return;
  memcpy(copy, region, len);
  if (!ezcore_battery_write(s->save_path, copy, len)) {
    free(copy); /* tried again next time */
    return;
  }
  free(s->battery_flushed);
  s->battery_flushed = copy;
  s->battery_flushed_len = len;
}

/* ---- File-based battery saves ------------------------------------------
 *
 * Some cores keep no SAVE_RAM region at all: they answer GET_SAVE_DIRECTORY
 * and write their own save file into it (<game>.srm is the usual name). The
 * frontend cannot see those bytes in memory, so the folder is what it backs
 * up: when the core unloads, every file it left there is packed into the
 * host's battery file, and before the next load that file is unpacked back.
 *
 * A packed file is a plain sequence of records -- a 32-bit name length, the
 * name, a 64-bit size, the bytes -- little-endian, so the archive can be
 * inspected without this code. Anything that does not parse exactly to the
 * end is ignored whole: a damaged archive must never leave a half save.
 */

/* Two PlayStation 2 memory cards (8 MiB each) plus their spare areas are
 * more than 16 MiB, and a PSP memory stick holds many saves, so the archive
 * ceiling is 64 MiB. It bounds what an archive can hold, not what is held in
 * memory: members are read and written one at a time. */
#define EZCORE_SAVE_ARCHIVE_MAX (64u * 1024u * 1024u)
/* A save folder is not a file system, but a memory card is a tree: Dolphin
 * keeps its configuration, caches, logs and the memory card under one user
 * folder, and a PSP memory stick holds many SAVEDATA folders. The ceiling
 * fits those and stays bounded, because the archive is read back into
 * memory. */
#define EZCORE_SAVE_ARCHIVE_MEMBERS 512
#define EZCORE_SAVE_NAME_MAX 200
/* How deep a member path may go: a save tree is a folder or two under the
 * save directory, never a file system. Bounds the walk and the restore. */
#define EZCORE_SAVE_PATH_DEPTH 8
/* The record that ends an archive: a name length no member can have. Without
 * it a damaged tail that still parses as a record would be read as a whole
 * save, and a save cut short would be restored as if complete. */
#define EZCORE_SAVE_ARCHIVE_END 0xFFFFFFFFu

typedef struct {
  char name[EZCORE_SAVE_NAME_MAX + 1];
  unsigned char *data;
  size_t len;
} save_member;

static bool read_exact(FILE *f, void *buf, size_t len) {
  return len == 0 || fread(buf, 1, len, f) == len;
}

static bool write_exact(FILE *f, const void *buf, size_t len) {
  return len == 0 || fwrite(buf, 1, len, f) == len;
}

/* Little-endian on every target, so an archive written on one platform
 * reads on another -- the same reason save states themselves are portable. */
static bool write_u32(FILE *f, uint32_t v) {
  unsigned char b[4] = {(unsigned char)v, (unsigned char)(v >> 8),
                       (unsigned char)(v >> 16), (unsigned char)(v >> 24)};
  return write_exact(f, b, 4);
}

static bool write_u64(FILE *f, uint64_t v) {
  unsigned char b[8];
  for (int i = 0; i < 8; i++) b[i] = (unsigned char)(v >> (8 * i));
  return write_exact(f, b, 8);
}

static bool read_u32(FILE *f, uint32_t *v) {
  unsigned char b[4];
  if (!read_exact(f, b, 4)) return false;
  *v = (uint32_t)b[0] | ((uint32_t)b[1] << 8) | ((uint32_t)b[2] << 16) |
       ((uint32_t)b[3] << 24);
  return true;
}

static bool read_u64(FILE *f, uint64_t *v) {
  unsigned char b[8];
  if (!read_exact(f, b, 8)) return false;
  *v = 0;
  for (int i = 7; i >= 0; i--) *v = (*v << 8) | b[i];
  return true;
}

static void free_members(save_member *m, unsigned count) {
  for (unsigned i = 0; i < count; i++) free(m[i].data);
}

/* A member name is a path relative to the save folder: no absolute path, no
 * backslash, no ":" (a drive or stream name on Windows, which would turn
 * "a:b" into a different file), no "." or ".." component, no empty
 * component, and at most EZCORE_SAVE_PATH_DEPTH components. Anything else
 * could write outside the folder the archive is restored into. */
static bool valid_member_name(const char *name) {
  if (!name[0] || name[0] == '/' || strchr(name, '\\') || strchr(name, ':'))
    return false;
  const char *p = name;
  unsigned depth = 0;
  while (*p) {
    const char *end = strchr(p, '/');
    size_t len = end ? (size_t)(end - p) : strlen(p);
    if (len == 0 || (len == 1 && p[0] == '.') ||
        (len == 2 && p[0] == '.' && p[1] == '.') ||
        ++depth > EZCORE_SAVE_PATH_DEPTH)
      return false;
    if (!end) break;
    p = end + 1;
  }
  return true;
}

/* Reads one archive into memory. False on any malformed record, a member
 * larger than the ceiling, or trailing bytes after the last member -- an
 * archive this function did not write is not one to trust with a save.
 *
 * An archive written here ends with an explicit end record, and the reader
 * requires it: a tail cut short is then refused instead of being read as a
 * clean end (which would restore a save missing its last member, or none at
 * all). The format has never been in a release, so no player holds an
 * archive without the end record. */
static bool read_archive(const char *archive, save_member *out, unsigned *count) {
  FILE *f = ezcore_fopen(archive, "rb");
  if (!f) return false;
  unsigned n = 0;
  bool ok = true;
  uint64_t total = 0;
  while (ok) {
    uint32_t name_len = 0;
    if (!read_u32(f, &name_len)) {
      /* An archive must end with its end record: a tail cut exactly at a
       * member boundary is otherwise indistinguishable from a whole save.
       * Nothing older is ever read: the format has not been released. */
      ok = false;
      break;
    }
    if (name_len == EZCORE_SAVE_ARCHIVE_END) {
      /* The end record must be the last thing in the file. */
      ok = fgetc(f) == EOF;
      break;
    }
    if (name_len == 0 || name_len > EZCORE_SAVE_NAME_MAX ||
        n >= EZCORE_SAVE_ARCHIVE_MEMBERS) {
      ok = false;
      break;
    }
    if (!read_exact(f, out[n].name, name_len)) { ok = false; break; }
    out[n].name[name_len] = '\0';
    if (!valid_member_name(out[n].name)) {
      ok = false;
      break;
    }
    uint64_t size = 0;
    if (!read_u64(f, &size) || size > EZCORE_SAVE_ARCHIVE_MAX ||
        total + size > EZCORE_SAVE_ARCHIVE_MAX) {
      ok = false;
      break;
    }
    total += size;
    out[n].data = (unsigned char *)malloc(size ? (size_t)size : 1);
    if (!out[n].data || !read_exact(f, out[n].data, (size_t)size)) {
      ok = false;
      break;
    }
    out[n].len = (size_t)size;
    n++;
  }
  fclose(f);
  if (!ok) {
    free_members(out, n);
    return false;
  }
  *count = n;
  return n > 0;
}

/* A file that is regenerated rather than saved: a log or a cache. Dolphin
 * writes its shader pipeline caches and its log under the same per-game save
 * folder as the memory card (User/Cache/Shaders, User/Cache, User/Logs,
 * seen in a GameCube run), and a cache that grows can push the real save
 * over the archive ceiling. Losing a cache costs one slow boot; losing the
 * save costs the game. */
static bool is_regenerable(const char *name, size_t name_len) {
  static const char *const suffixes[] = {".log", ".cache"};
  for (size_t i = 0; i < sizeof(suffixes) / sizeof(suffixes[0]); i++) {
    size_t len = strlen(suffixes[i]);
    if (name_len > len && !strncmp(name + name_len - len, suffixes[i], len))
      return true;
  }
  return false;
}

/* Every regular file in `dir` and its sub-folders becomes one member, named
 * by its path relative to `dir` with '/' separators. A core's save is often a
 * tree, not one file -- a GameCube memory card lives in <save>/User/GC/EUR/
 * Card A, a PSP save in <save>/PSP/SAVEDATA/<game> -- so keeping only the top
 * level would drop most of the save. Skips the temporary names this code
 * itself uses, symbolic links (the iterator reports them as neither file nor
 * folder), folders deeper than EZCORE_SAVE_PATH_DEPTH, and anything whose
 * name could not be written back safely. Returns false when the folder is
 * missing, holds no file, or a file cannot be read or be kept; the caller
 * then leaves the previous archive in place. */
static bool collect_members_dir(const char *root, const char *dir,
                                unsigned depth, save_member *out,
                                unsigned *count, uint64_t *total) {
  ezcore_dir_iter *it = ezcore_dir_open(dir);
  if (!it) return false;
  bool ok = true;
  char name[300];
  bool is_dir = false;
  unsigned long long size = 0;
  while (ok && ezcore_dir_next(it, name, sizeof(name), &is_dir, &size)) {
    char path[1200];
    ezcore_path_join(path, sizeof(path), dir, name);
    if (is_dir) {
      if (depth >= EZCORE_SAVE_PATH_DEPTH) {
        /* One deep folder is skipped, not the whole save: what sits above
         * it is still kept, and the line says what was left out. */
        emit_log(2, "[ezcore] save folder is deeper than %d levels, not kept: %s\n",
                 EZCORE_SAVE_PATH_DEPTH, path);
        continue;
      }
      ok = collect_members_dir(root, path, depth + 1, out, count, total);
      continue;
    }
    if (!size) continue;  /* not a regular file (a link, a socket) */
    /* The member name is the path below the root, which is what restore
     * joins back onto a fresh folder. */
    const char *rel = path + strlen(root);
    if (*rel == '/') rel++;
    size_t name_len = strlen(rel);
    if (name_len == 0 || name_len > EZCORE_SAVE_NAME_MAX ||
        !valid_member_name(rel) || strstr(name, ".tmp")) {
      emit_log(2, "[ezcore] save file has a name that cannot be kept: %s\n", path);
      continue;
    }
    if (is_regenerable(name, strlen(name))) continue;
    if (*count >= EZCORE_SAVE_ARCHIVE_MEMBERS ||
        *total + name_len + size + 12 > EZCORE_SAVE_ARCHIVE_MAX) {
      /* Not a broken save, but it cannot be kept whole, and a partial one
       * is worse than none: say so once, in plain words. */
      emit_log(3, "[ezcore] save is too big to keep (%u files, %llu bytes): %s\n",
               *count, (unsigned long long)*total, root);
      ok = false;
      break;
    }
    FILE *in = ezcore_fopen(path, "rb");
    if (!in) {
      ok = false;
      break;
    }
    unsigned char *buf = (unsigned char *)malloc(size ? (size_t)size : 1);
    bool got = buf && read_exact(in, buf, (size_t)size) && fgetc(in) == EOF;
    fclose(in);
    if (!got) {
      free(buf);
      ok = false;
      break;
    }
    snprintf(out[*count].name, sizeof(out[*count].name), "%s", rel);
    out[*count].data = buf;
    out[*count].len = (size_t)size;
    *total += name_len + size + 12;
    (*count)++;
  }
  ezcore_dir_close(it);
  return ok;
}

static bool collect_members(const char *dir, save_member *out, unsigned *count) {
  *count = 0;
  uint64_t total = 0;
  if (!collect_members_dir(dir, dir, 0, out, count, &total)) {
    free_members(out, *count);
    *count = 0;
    return false;
  }
  return *count > 0;
}

/* Packs the core's save folder into the host's battery file, atomically.
 * Called after the core unloaded, so nothing is writing there any more. */
static void ezcore_backup_save_dir(const char *dir, const char *archive) {
  if (!dir[0] || !archive[0]) return;
  save_member members[EZCORE_SAVE_ARCHIVE_MEMBERS];
  unsigned count = 0;
  if (!collect_members(dir, members, &count)) return;
  char tmp[1200];
  int n = snprintf(tmp, sizeof(tmp), "%s.tmp", archive);
  FILE *f = (n > 0 && (size_t)n < sizeof(tmp)) ? ezcore_fopen(tmp, "wb") : NULL;
  bool ok = f != NULL;
  for (unsigned i = 0; ok && i < count; i++) {
    uint32_t name_len = (uint32_t)strlen(members[i].name);
    ok = write_u32(f, name_len) && write_exact(f, members[i].name, name_len) &&
         write_u64(f, members[i].len) && write_exact(f, members[i].data, members[i].len);
  }
  if (ok) ok = write_u32(f, EZCORE_SAVE_ARCHIVE_END);
  if (f && fclose(f) != 0) ok = false;
  if (!ok || !ezcore_file_replace(tmp, archive)) {
    ezcore_remove(tmp);
    emit_log(3, "[ezcore] cannot back up the core's save folder: %s\n", dir);
  }
  free_members(members, count);
}

/* Unpacks the host's battery file into the core's save folder, creating it.
 * A member is written under a temporary name and renamed into place, so a
 * failure leaves no half save. An existing file is never overwritten: the
 * folder may hold a save the core just wrote, and the archive is older. */
static void ezcore_restore_save_dir(const char *dir, const char *archive) {
  if (!dir[0] || !archive[0]) return;
  save_member members[EZCORE_SAVE_ARCHIVE_MEMBERS];
  unsigned count = 0;
  if (!read_archive(archive, members, &count)) return;
  if (!ezcore_make_dirs(dir)) {
    emit_log(3, "[ezcore] cannot restore a battery save into: %s\n", dir);
    free_members(members, count);
    return;
  }
  for (unsigned i = 0; i < count; i++) {
    char path[1200], tmp[1200];
    int n = snprintf(path, sizeof(path), "%s/%s", dir, members[i].name);
    int m = snprintf(tmp, sizeof(tmp), "%s.ezload", path);
    if (n <= 0 || (size_t)n >= sizeof(path) || m <= 0 || (size_t)m >= sizeof(tmp)) {
      emit_log(3, "[ezcore] cannot restore a battery save into: %s\n", dir);
      break;
    }
    FILE *existing = ezcore_fopen(path, "rb");
    if (existing) {
      fclose(existing);
      continue;
    }
    /* The member may sit in a folder the archive kept but this fresh folder
     * does not have yet: make its parents before writing the file. */
    char parents[1200];
    snprintf(parents, sizeof(parents), "%s", path);
    char *slash = strrchr(parents, '/');
    if (slash) {
      *slash = '\0';
      ezcore_make_dirs(parents);
    }
    FILE *f = ezcore_fopen(tmp, "wb");
    bool wrote = f && write_exact(f, members[i].data, members[i].len);
    if (f && fclose(f) != 0) wrote = false;
    if (!wrote || !ezcore_file_replace(tmp, path)) {
      ezcore_remove(tmp);
      emit_log(3, "[ezcore] cannot restore a battery save into: %s\n", dir);
      break;
    }
  }
  free_members(members, count);
}

/* --- Free deep-copied capability storage in a session --- */

static void ezcore_free_core_options(ezcore_session *s) {
  if (!s->core_options) return;
  free_option_array(s->core_options, s->num_core_options);
  s->core_options = NULL;
  s->num_core_options = 0;
}

static void ezcore_free_input_descs(ezcore_session *s) {
  if (!s->input_descs) return;
  for (unsigned i = 0; i < s->num_input_descs; i++)
    free(s->input_descs[i].description);
  free(s->input_descs);
  s->input_descs = NULL;
  s->num_input_descs = 0;
}

static void ezcore_free_controller_ports(ezcore_session *s) {
  if (!s->controller_ports) return;
  for (unsigned i = 0; i < s->num_controller_ports; i++) {
    struct ezcore_controller_port *p = &s->controller_ports[i];
    if (p->types) {
      for (unsigned j = 0; j < p->num_types; j++) free(p->types[j].desc);
      free(p->types);
    }
  }
  free(s->controller_ports);
  s->controller_ports = NULL;
  s->num_controller_ports = 0;
}

static void ezcore_free_mem_descs(ezcore_session *s) {
  if (!s->mem_descs) return;
  for (unsigned i = 0; i < s->num_mem_descs; i++)
    free(s->mem_descs[i].addrspace);
  free(s->mem_descs);
  s->mem_descs = NULL;
  s->num_mem_descs = 0;
}

/* Releases everything a player can hold: buttons on all four ports, sticks,
 * mouse buttons and motion, keys and the pointer. Used at the game boundary
 * and on reset, for the stuck-input reasons noted at the top of this file.
 * The keyboard callback is a core registration, not input, and survives. */
static void clear_input(ezcore_session *s) {
  memset(s->input_buttons, 0, sizeof(s->input_buttons));
  memset(s->analog, 0, sizeof(s->analog));
  s->mouse_pending_dx = s->mouse_pending_dy = 0;
  s->mouse_frame_dx = s->mouse_frame_dy = 0;
  s->mouse_buttons = 0;
  memset(s->keys, 0, sizeof(s->keys));
  s->pointer_x = s->pointer_y = 0;
  s->pointer_pressed = false;
}

/* Sends each port's device to the core: the one the app selected, or
 * RETRO_DEVICE_JOYPAD (libretro's assumed default) for a port it never chose
 * one for -- RETRO_DEVICE_NONE would tell a core the port has no input at
 * all. A core without the entry point keeps its own defaults. */
static void apply_controller_devices(ezcore_session *s) {
  if (!s->retro_set_controller_port_device) return;
  for (unsigned port = 0; port < 4; port++) {
    unsigned device = s->controller_device[port];
    s->retro_set_controller_port_device(
        port, device ? device : RETRO_DEVICE_JOYPAD);
  }
}

/* Replace the session's option set with [count] zeroed entries. The old set
 * is handed back through [previous] so the caller can carry the player's
 * current values into the new definitions and free it afterwards. Every
 * registration path (legacy variables, v1, v1 INTL, v2, v2 INTL) goes
 * through it, because a core may re-register while a game is loading. */
static bool begin_option_set(unsigned count,
                             struct ezcore_core_option **previous,
                             unsigned *previous_count) {
  if (!g_active) return false;
  *previous = g_active->core_options;
  *previous_count = g_active->num_core_options;
  g_active->core_options = NULL;
  g_active->num_core_options = 0;
  if (count == 0) return true;
  g_active->core_options =
      (struct ezcore_core_option *)calloc(count, sizeof(*g_active->core_options));
  if (!g_active->core_options) return false;
  g_active->num_core_options = count;
  return true;
}

/* Keeps the player's current value for [co] when the previous set had the
 * same key and the new definition still allows that value. Otherwise the
 * option keeps its new default. */
static void carry_over_value(const struct ezcore_core_option *previous,
                             unsigned previous_count,
                             struct ezcore_core_option *co) {
  for (unsigned i = 0; i < previous_count; i++) {
    const struct ezcore_core_option *old = &previous[i];
    if (!old->key || !co->key || strcmp(old->key, co->key) != 0) continue;
    if (!old->value) return;
    /* A definition that lists no values restricts nothing, so the old
     * choice is kept; one that lists values must still offer it. */
    bool allowed = co->num_values == 0;
    for (unsigned j = 0; j < co->num_values; j++)
      if (co->values[j] && strcmp(co->values[j], old->value) == 0)
        allowed = true;
    if (allowed) {
      free(co->value);
      co->value = ezcore_strdup(old->value);
    }
    return;
  }
}

/* Deep-copy one option's value list. Shared by the v1 and v2 structs:
 * both carry the same retro_core_option_value array, terminated by a
 * NULL value. */
static void copy_option_values(struct ezcore_core_option *co,
                               const struct retro_core_option_value *values) {
  unsigned nv = 0;
  while (nv < RETRO_NUM_CORE_OPTION_VALUES_MAX && values[nv].value) nv++;
  co->num_values = nv;
  if (nv == 0) return;
  co->values = (char **)calloc(nv + 1, sizeof(char *));
  co->labels = (char **)calloc(nv + 1, sizeof(char *));
  if (!co->values || !co->labels) return;
  for (unsigned j = 0; j < nv; j++) {
    co->values[j] = ezcore_strdup(values[j].value);
    co->labels[j] = ezcore_strdup(values[j].label);
  }
}

/* A definition that leaves default_value NULL means its first value is the
 * default (libretro.h, retro_core_option_definition::default_value). */
static const char *option_default(const char *declared,
                                  char *const *values) {
  if (declared) return declared;
  return values && values[0] ? values[0] : NULL;
}

/* Deep-copy a v2 option set into the active session. Shared by
 * SET_CORE_OPTIONS_V2 and SET_CORE_OPTIONS_V2_INTL. */
static bool store_core_options_v2(const struct retro_core_options_v2 *opts) {
  /* The core retains ownership of all strings; we duplicate them so they
   * survive beyond the env_cb call. */
  if (!g_active) return false;
  struct ezcore_core_option *previous = NULL;
  unsigned previous_count = 0;
  /* definitions is terminated by a zeroed-out struct (key == NULL) */
  unsigned count = 0;
  if (opts && opts->definitions)
    while (count < 1024 && opts->definitions[count].key) count++;
  if (!begin_option_set(count, &previous, &previous_count)) {
    free_option_array(previous, previous_count);
    return false;
  }
  for (unsigned i = 0; i < count; i++) {
    const struct retro_core_option_v2_definition *d = &opts->definitions[i];
    struct ezcore_core_option *co = &g_active->core_options[i];
    co->key = ezcore_strdup(d->key);
    co->desc = ezcore_strdup(d->desc);
    copy_option_values(co, d->values);
    co->default_value =
        ezcore_strdup(option_default(d->default_value, co->values));
    co->value = ezcore_strdup(co->default_value); /* init current = default */
    co->visible = true; /* libretro.h: everything is visible by default */
    carry_over_value(previous, previous_count, co);
  }
  free_option_array(previous, previous_count);
  return true;
}

/* Deep-copy a v1 option set (SET_CORE_OPTIONS, and the US half of
 * SET_CORE_OPTIONS_INTL) into the session. */
static bool store_core_options_v1(const struct retro_core_option_definition *defs) {
  if (!g_active) return false;
  struct ezcore_core_option *previous = NULL;
  unsigned previous_count = 0;
  unsigned count = 0;
  if (defs)
    while (count < 1024 && defs[count].key) count++;
  if (!begin_option_set(count, &previous, &previous_count)) {
    free_option_array(previous, previous_count);
    return false;
  }
  for (unsigned i = 0; i < count; i++) {
    const struct retro_core_option_definition *d = &defs[i];
    struct ezcore_core_option *co = &g_active->core_options[i];
    co->key = ezcore_strdup(d->key);
    co->desc = ezcore_strdup(d->desc);
    copy_option_values(co, d->values);
    co->default_value =
        ezcore_strdup(option_default(d->default_value, co->values));
    co->value = ezcore_strdup(co->default_value);
    co->visible = true;
    carry_over_value(previous, previous_count, co);
  }
  free_option_array(previous, previous_count);
  return true;
}

/* Deep-copy the legacy variable list (SET_VARIABLES). Each entry is
 * "Title; first|second|third": the text before ';' is the description,
 * the first value is the default. The array ends at a NULL key. */
static bool store_legacy_variables(const struct retro_variable *vars) {
  if (!g_active) return false;
  struct ezcore_core_option *previous = NULL;
  unsigned previous_count = 0;
  unsigned count = 0;
  if (vars)
    while (count < 1024 && vars[count].key) count++;
  if (!begin_option_set(count, &previous, &previous_count)) {
    free_option_array(previous, previous_count);
    return false;
  }
  for (unsigned i = 0; i < count; i++) {
    struct ezcore_core_option *co = &g_active->core_options[i];
    co->key = ezcore_strdup(vars[i].key);
    co->visible = true;
    const char *spec = vars[i].value ? vars[i].value : "";
    const char *semi = strchr(spec, ';');
    if (semi) {
      size_t dlen = (size_t)(semi - spec);
      co->desc = (char *)malloc(dlen + 1);
      if (co->desc) {
        memcpy(co->desc, spec, dlen);
        co->desc[dlen] = '\0';
      }
      spec = semi + 1;
      while (*spec == ' ') spec++;
    }
    /* Count '|'-separated values so the arrays are exact. */
    unsigned nv = spec[0] ? 1 : 0;
    for (const char *p = spec; *p; p++)
      if (*p == '|') nv++;
    co->values = (char **)calloc(nv + 1, sizeof(char *));
    co->labels = (char **)calloc(nv + 1, sizeof(char *));
    if (!co->values) {
      free_option_array(previous, previous_count);
      return false;
    }
    const char *at = spec;
    for (unsigned j = 0; j < nv; j++) {
      const char *bar = strchr(at, '|');
      size_t len = bar ? (size_t)(bar - at) : strlen(at);
      co->values[j] = (char *)malloc(len + 1);
      if (co->values[j]) {
        memcpy(co->values[j], at, len);
        co->values[j][len] = '\0';
      }
      at = bar ? bar + 1 : at + len;
    }
    co->num_values = nv;
    co->default_value = nv ? ezcore_strdup(co->values[0]) : NULL;
    co->value = ezcore_strdup(co->default_value);
    carry_over_value(previous, previous_count, co);
  }
  free_option_array(previous, previous_count);
  return true;
}

/* Ask the core to re-compute which options it hides. The callback calls
 * back into env_cb, i.e. it runs core code, so it may only run on the thread
 * that runs frames. When the runtime-owned loop drives this session the app
 * reaches this function from another thread, and taking the run lock would
 * serialise it but still run the core on the wrong thread -- so it is queued
 * to the loop instead, like every other core call from outside it. On the
 * loop's own thread (a value set through the control queue) it runs here,
 * between two frames. With no loop there is only one thread and it runs. */
static bool run_option_display_callback(ezcore_session *s) {
  if (!s || !s->options_update_display) return false;
  ezcore_loop *loop = ezcore_session_loop(s);
  /* No loop, or already on its thread: enter the core here, between frames. */
  if (!loop || ezcore_loop_thread_is_current(loop)) {
    ezcore_session *prev = g_active;
    g_active = s;
    bool changed = s->options_update_display();
    g_active = prev;
    return changed;
  }
  bool result = false;
  uint64_t token = ezcore_loop_control_option_display(loop);
  if (!token) return false;
  ezcore_loop_control_wait(loop, token, 2000, &result);
  return result;
}

/* Every environment call by name, so a declined one can be reported. */
static const struct { unsigned cmd; const char *name; } k_env_names[] = {
#ifdef RETRO_ENVIRONMENT_EXEC_MEM_ALLOC
  {RETRO_ENVIRONMENT_EXEC_MEM_ALLOC, "EXEC_MEM_ALLOC"},
#endif
#ifdef RETRO_ENVIRONMENT_EXEC_MEM_FREE
  {RETRO_ENVIRONMENT_EXEC_MEM_FREE, "EXEC_MEM_FREE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_AUDIO_SAMPLE_BATCH_FLOAT
  {RETRO_ENVIRONMENT_GET_AUDIO_SAMPLE_BATCH_FLOAT, "GET_AUDIO_SAMPLE_BATCH_FLOAT"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE
  {RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE, "GET_AUDIO_VIDEO_ENABLE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_CAMERA_INTERFACE
  {RETRO_ENVIRONMENT_GET_CAMERA_INTERFACE, "GET_CAMERA_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_CAN_DUPE
  {RETRO_ENVIRONMENT_GET_CAN_DUPE, "GET_CAN_DUPE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_CONTENT_DIRECTORY
  {RETRO_ENVIRONMENT_GET_CONTENT_DIRECTORY, "GET_CONTENT_DIRECTORY"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY
  {RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY, "GET_CORE_ASSETS_DIRECTORY"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION
  {RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION, "GET_CORE_OPTIONS_VERSION"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_CURRENT_SOFTWARE_FRAMEBUFFER
  {RETRO_ENVIRONMENT_GET_CURRENT_SOFTWARE_FRAMEBUFFER, "GET_CURRENT_SOFTWARE_FRAMEBUFFER"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_DEVICE_POWER
  {RETRO_ENVIRONMENT_GET_DEVICE_POWER, "GET_DEVICE_POWER"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_DISK_CONTROL_INTERFACE_VERSION
  {RETRO_ENVIRONMENT_GET_DISK_CONTROL_INTERFACE_VERSION, "GET_DISK_CONTROL_INTERFACE_VERSION"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_FASTFORWARDING
  {RETRO_ENVIRONMENT_GET_FASTFORWARDING, "GET_FASTFORWARDING"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_FILE_BROWSER_START_DIRECTORY
  {RETRO_ENVIRONMENT_GET_FILE_BROWSER_START_DIRECTORY, "GET_FILE_BROWSER_START_DIRECTORY"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_GAME_INFO_EXT
  {RETRO_ENVIRONMENT_GET_GAME_INFO_EXT, "GET_GAME_INFO_EXT"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_HDR_EXPAND_GAMUT
  {RETRO_ENVIRONMENT_GET_HDR_EXPAND_GAMUT, "GET_HDR_EXPAND_GAMUT"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_HDR_MAX_NITS
  {RETRO_ENVIRONMENT_GET_HDR_MAX_NITS, "GET_HDR_MAX_NITS"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_HDR_OUTPUT_MODE
  {RETRO_ENVIRONMENT_GET_HDR_OUTPUT_MODE, "GET_HDR_OUTPUT_MODE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_HDR_PAPER_WHITE_NITS
  {RETRO_ENVIRONMENT_GET_HDR_PAPER_WHITE_NITS, "GET_HDR_PAPER_WHITE_NITS"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT
  {RETRO_ENVIRONMENT_GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT, "GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE
  {RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE, "GET_HW_RENDER_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_INPUT_BITMASKS
  {RETRO_ENVIRONMENT_GET_INPUT_BITMASKS, "GET_INPUT_BITMASKS"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES
  {RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES, "GET_INPUT_DEVICE_CAPABILITIES"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_INPUT_MAX_USERS
  {RETRO_ENVIRONMENT_GET_INPUT_MAX_USERS, "GET_INPUT_MAX_USERS"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_JIT_CAPABLE
  {RETRO_ENVIRONMENT_GET_JIT_CAPABLE, "GET_JIT_CAPABLE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_LANGUAGE
  {RETRO_ENVIRONMENT_GET_LANGUAGE, "GET_LANGUAGE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_LED_INTERFACE
  {RETRO_ENVIRONMENT_GET_LED_INTERFACE, "GET_LED_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_LIBRETRO_PATH
  {RETRO_ENVIRONMENT_GET_LIBRETRO_PATH, "GET_LIBRETRO_PATH"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_LOCATION_INTERFACE
  {RETRO_ENVIRONMENT_GET_LOCATION_INTERFACE, "GET_LOCATION_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_LOG_INTERFACE
  {RETRO_ENVIRONMENT_GET_LOG_INTERFACE, "GET_LOG_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_MEMORY_STATUS
  {RETRO_ENVIRONMENT_GET_MEMORY_STATUS, "GET_MEMORY_STATUS"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION
  {RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION, "GET_MESSAGE_INTERFACE_VERSION"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_MICROPHONE_INTERFACE
  {RETRO_ENVIRONMENT_GET_MICROPHONE_INTERFACE, "GET_MICROPHONE_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_MIDI_INTERFACE
  {RETRO_ENVIRONMENT_GET_MIDI_INTERFACE, "GET_MIDI_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_NETPLAY_CLIENT_INDEX
  {RETRO_ENVIRONMENT_GET_NETPLAY_CLIENT_INDEX, "GET_NETPLAY_CLIENT_INDEX"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_OVERSCAN
  {RETRO_ENVIRONMENT_GET_OVERSCAN, "GET_OVERSCAN"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_PERF_INTERFACE
  {RETRO_ENVIRONMENT_GET_PERF_INTERFACE, "GET_PERF_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_PLAYLIST_DIRECTORY
  {RETRO_ENVIRONMENT_GET_PLAYLIST_DIRECTORY, "GET_PLAYLIST_DIRECTORY"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER
  {RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER, "GET_PREFERRED_HW_RENDER"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_RUMBLE_INTERFACE
  {RETRO_ENVIRONMENT_GET_RUMBLE_INTERFACE, "GET_RUMBLE_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_SAVESTATE_CONTEXT
  {RETRO_ENVIRONMENT_GET_SAVESTATE_CONTEXT, "GET_SAVESTATE_CONTEXT"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY
  {RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY, "GET_SAVE_DIRECTORY"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_SCREEN_10BPC_CAPABLE
  {RETRO_ENVIRONMENT_GET_SCREEN_10BPC_CAPABLE, "GET_SCREEN_10BPC_CAPABLE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_SENSOR_INTERFACE
  {RETRO_ENVIRONMENT_GET_SENSOR_INTERFACE, "GET_SENSOR_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY
  {RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY, "GET_SYSTEM_DIRECTORY"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_TARGET_REFRESH_RATE
  {RETRO_ENVIRONMENT_GET_TARGET_REFRESH_RATE, "GET_TARGET_REFRESH_RATE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_TARGET_SAMPLE_RATE
  {RETRO_ENVIRONMENT_GET_TARGET_SAMPLE_RATE, "GET_TARGET_SAMPLE_RATE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_THROTTLE_STATE
  {RETRO_ENVIRONMENT_GET_THROTTLE_STATE, "GET_THROTTLE_STATE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_USERNAME
  {RETRO_ENVIRONMENT_GET_USERNAME, "GET_USERNAME"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_VARIABLE
  {RETRO_ENVIRONMENT_GET_VARIABLE, "GET_VARIABLE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE
  {RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE, "GET_VARIABLE_UPDATE"},
#endif
#ifdef RETRO_ENVIRONMENT_GET_VFS_INTERFACE
  {RETRO_ENVIRONMENT_GET_VFS_INTERFACE, "GET_VFS_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_AUDIO_BUFFER_STATUS_CALLBACK
  {RETRO_ENVIRONMENT_SET_AUDIO_BUFFER_STATUS_CALLBACK, "SET_AUDIO_BUFFER_STATUS_CALLBACK"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_AUDIO_CALLBACK
  {RETRO_ENVIRONMENT_SET_AUDIO_CALLBACK, "SET_AUDIO_CALLBACK"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_CONTENT_INFO_OVERRIDE
  {RETRO_ENVIRONMENT_SET_CONTENT_INFO_OVERRIDE, "SET_CONTENT_INFO_OVERRIDE"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_CONTROLLER_INFO
  {RETRO_ENVIRONMENT_SET_CONTROLLER_INFO, "SET_CONTROLLER_INFO"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_CORE_OPTIONS
  {RETRO_ENVIRONMENT_SET_CORE_OPTIONS, "SET_CORE_OPTIONS"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY
  {RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY, "SET_CORE_OPTIONS_DISPLAY"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL
  {RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL, "SET_CORE_OPTIONS_INTL"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK
  {RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK, "SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2
  {RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2, "SET_CORE_OPTIONS_V2"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL
  {RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL, "SET_CORE_OPTIONS_V2_INTL"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_DISK_CONTROL_EXT_INTERFACE
  {RETRO_ENVIRONMENT_SET_DISK_CONTROL_EXT_INTERFACE, "SET_DISK_CONTROL_EXT_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE
  {RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE, "SET_DISK_CONTROL_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_FASTFORWARDING_OVERRIDE
  {RETRO_ENVIRONMENT_SET_FASTFORWARDING_OVERRIDE, "SET_FASTFORWARDING_OVERRIDE"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK
  {RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK, "SET_FRAME_TIME_CALLBACK"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_GEOMETRY
  {RETRO_ENVIRONMENT_SET_GEOMETRY, "SET_GEOMETRY"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_HW_RENDER
  {RETRO_ENVIRONMENT_SET_HW_RENDER, "SET_HW_RENDER"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE
  {RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE, "SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_HW_SHARED_CONTEXT
  {RETRO_ENVIRONMENT_SET_HW_SHARED_CONTEXT, "SET_HW_SHARED_CONTEXT"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS
  {RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS, "SET_INPUT_DESCRIPTORS"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK
  {RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK, "SET_KEYBOARD_CALLBACK"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_MEMORY_MAPS
  {RETRO_ENVIRONMENT_SET_MEMORY_MAPS, "SET_MEMORY_MAPS"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_MESSAGE
  {RETRO_ENVIRONMENT_SET_MESSAGE, "SET_MESSAGE"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_MESSAGE_EXT
  {RETRO_ENVIRONMENT_SET_MESSAGE_EXT, "SET_MESSAGE_EXT"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_MINIMUM_AUDIO_LATENCY
  {RETRO_ENVIRONMENT_SET_MINIMUM_AUDIO_LATENCY, "SET_MINIMUM_AUDIO_LATENCY"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_NETPACKET_INTERFACE
  {RETRO_ENVIRONMENT_SET_NETPACKET_INTERFACE, "SET_NETPACKET_INTERFACE"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL
  {RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL, "SET_PERFORMANCE_LEVEL"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_PIXEL_FORMAT
  {RETRO_ENVIRONMENT_SET_PIXEL_FORMAT, "SET_PIXEL_FORMAT"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_PROC_ADDRESS_CALLBACK
  {RETRO_ENVIRONMENT_SET_PROC_ADDRESS_CALLBACK, "SET_PROC_ADDRESS_CALLBACK"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_ROTATION
  {RETRO_ENVIRONMENT_SET_ROTATION, "SET_ROTATION"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS
  {RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS, "SET_SERIALIZATION_QUIRKS"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO
  {RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO, "SET_SUBSYSTEM_INFO"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_SUPPORT_ACHIEVEMENTS
  {RETRO_ENVIRONMENT_SET_SUPPORT_ACHIEVEMENTS, "SET_SUPPORT_ACHIEVEMENTS"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME
  {RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME, "SET_SUPPORT_NO_GAME"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO
  {RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO, "SET_SYSTEM_AV_INFO"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_VARIABLE
  {RETRO_ENVIRONMENT_SET_VARIABLE, "SET_VARIABLE"},
#endif
#ifdef RETRO_ENVIRONMENT_SET_VARIABLES
  {RETRO_ENVIRONMENT_SET_VARIABLES, "SET_VARIABLES"},
#endif
#ifdef RETRO_ENVIRONMENT_SHUTDOWN
  {RETRO_ENVIRONMENT_SHUTDOWN, "SHUTDOWN"},
#endif
};

/* Commands declined this session; each is reported once. */
static unsigned g_env_declined[64];
static int g_env_declined_count = 0;

static void env_declined(unsigned cmd) {
  for (int i = 0; i < g_env_declined_count; i++)
    if (g_env_declined[i] == cmd) return;
  if (g_env_declined_count < (int)(sizeof g_env_declined / sizeof g_env_declined[0]))
    g_env_declined[g_env_declined_count++] = cmd;
  const char *name = NULL;
  for (size_t i = 0; i < sizeof k_env_names / sizeof k_env_names[0]; i++)
    if (k_env_names[i].cmd == cmd) { name = k_env_names[i].name; break; }
  emit_log(2, "[runtime] unsupported frontend feature requested: %s (%u)\n",
           name ? name : "unknown", cmd & ~(unsigned)RETRO_ENVIRONMENT_EXPERIMENTAL);
}

/* The answer for a host that configured no directory: the current directory,
 * made absolute. Cores write into whatever they are given, and an absolute
 * path stays valid if the process changes directory after asking, unlike a
 * bare "." which would follow it to the new one. */
static void dir_or_cwd(char *dir, size_t len) {
  if (dir[0]) return;
  char *abs = ezcore_getcwd_abs();
  if (abs) {
    snprintf(dir, len, "%s", abs);
    free(abs);
    return;
  }
  snprintf(dir, len, ".");
}

/* Copies [dir] into [out] as an absolute path. An empty directory stays
 * empty, so a caller can still tell "not configured" from "configured as
 * the working directory". A relative path is joined to the current
 * directory; "." and ".." are resolved textually, because the folder may
 * not exist yet (a save folder is created later).
 *
 * A core resolves the answer against its own working directory, so this is
 * what keeps a launcher's "../system" pointing at the same folder after the
 * process changes directory -- and "." from pointing at the working
 * directory at all. On Windows both separators separate and a drive letter
 * ("C:") is kept as written. */
static void ezcore_abs_dir(char *out, size_t out_len, const char *dir) {
  out[0] = '\0';
  if (!dir || !dir[0]) return;
  /* An absolute folder is kept exactly as given: a Windows network (UNC)
   * path must keep its two leading separators. */
  if (ezcore_is_abs_path(dir)) {
    snprintf(out, out_len, "%s", dir);
    return;
  }
  char joined[1400];
  char *cwd = ezcore_getcwd_abs();
  if (!cwd) { snprintf(out, out_len, "%s", dir); return; }
  int jn = snprintf(joined, sizeof(joined), "%s/%s", cwd, dir);
  free(cwd);
  if (jn < 0 || (size_t)jn >= sizeof(joined)) { snprintf(out, out_len, "%s", dir); return; }
  size_t used = 0;
  char norm[1400];
  norm[0] = '\0';
  const char *at = joined;
#if defined(_WIN32)
  /* "C:" (and a following separator) is the root itself, not a component. */
  if (at[0] && at[1] == ':') {
    norm[used++] = at[0];
    norm[used++] = at[1];
    at += 2;
  }
#endif
  while (*at) {
    while (*at == '/' || *at == '\\') at++;
    if (!*at) break;
    const char *start = at;
    while (*at && *at != '/' && *at != '\\') at++;
    size_t n = (size_t)(at - start);
    if (n == 1 && start[0] == '.') continue;
    if (n == 2 && start[0] == '.' && start[1] == '.') {
      /* Drop the last component, never past the root. */
      while (used > 0 && norm[used - 1] != '/') used--;
      if (used > 0) used--;
#if defined(_WIN32)
      if (used == 2 && norm[1] == ':') used = 2;
#endif
      norm[used] = '\0';
      continue;
    }
    if (used + n + 2 >= sizeof(norm)) {
      /* Too long to resolve: keep the folder as given rather than cut it. */
      snprintf(out, out_len, "%s", dir);
      return;
    }
    norm[used++] = '/';
    memcpy(norm + used, start, n);
    used += n;
    norm[used] = '\0';
  }
  if (!norm[0]) snprintf(norm, sizeof(norm), "/");
#if defined(_WIN32)
  if (!norm[2]) snprintf(norm, sizeof(norm), "%.2s/", norm);
#endif
  snprintf(out, out_len, "%s", norm);
}

/* Rate the frontend targets, in Hz, reported to a core that asks
 * (RETRO_ENVIRONMENT_GET_TARGET_REFRESH_RATE). The runtime has no display of
 * its own, so the host sets it; 60 is the rate every release target's screen
 * runs at when nothing says otherwise. */
static float g_target_refresh_rate = 60.0f;

/* ---- Live AV record -----------------------------------------------------
 *
 * A core may change its picture size, aspect, frame rate or orientation at
 * any frame (a resolution switch, a vertical arcade game, overscan). Those
 * changes arrive as environment calls, and the record below is what the rest
 * of the frontend reads afterwards: the app player, the run loop's pacing and
 * the video texture. Without it every consumer kept the values read once at
 * load, so the picture was cropped, stretched or sideways for the rest of the
 * session.
 */

/* Fills whatever the record still lacks from the core's own report. Only
 * called once loading or resetting is over: several cores crash when AV info
 * is queried before content is loaded. A value the core already announced
 * during load is kept, because a getter frequently reports the maximum
 * geometry while the announcement is the current one. */
static void av_record_fill_from_core(ezcore_session *s) {
  if (!s || !s->retro_get_system_av_info) return;
  struct retro_system_av_info av;
  memset(&av, 0, sizeof(av));
  s->retro_get_system_av_info(&av);
  if (!s->base_w || !s->base_h) {
    s->base_w = av.geometry.base_width;
    s->base_h = av.geometry.base_height;
  }
  if (s->fps <= 0.0) s->fps = av.timing.fps;
  if (s->sample_rate <= 0.0) s->sample_rate = av.timing.sample_rate;
  if (s->aspect_ratio <= 0.0 && s->base_h) {
    s->aspect_ratio = (double)s->base_w / (double)s->base_h;
  }
}

/* Drops everything a session knows about its AV state. Used when content
 * loads and when the core is reset, so a stale announcement from the last
 * session cannot outlive it. */
static void av_record_clear(ezcore_session *s) {
  s->base_w = s->base_h = 0;
  s->fps = 0.0;
  s->aspect_ratio = 0.0;
  s->sample_rate = 0.0;
  s->rotation = 0;
  memset(&s->av_answers, 0, sizeof(s->av_answers));
  s->av_answers_recorded = false;
}

/* Applies a geometry announcement (SET_GEOMETRY, SET_SYSTEM_AV_INFO). */
static void av_record_set_geometry(ezcore_session *s,
                                   const struct retro_game_geometry *geo) {
  if (!s || !geo || geo->base_width == 0 || geo->base_height == 0) return;
  s->base_w = geo->base_width;
  s->base_h = geo->base_height;
  s->aspect_ratio = geo->aspect_ratio > 0.0f
                        ? (double)geo->aspect_ratio
                        : (double)geo->base_width / (double)geo->base_height;
}

static bool env_cb(unsigned cmd, void *data) {
  switch (cmd) {
    case RETRO_ENVIRONMENT_GET_CAN_DUPE:
      /* We keep the last decoded frame, so dupes are free. */
      if (data) *(bool *)data = true;
      return true;
    case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
      /* Required at init by several cores (mupen64plus strncpy's this
       * without a NULL check — returning false segfaults them). */
      dir_or_cwd(g_system_dir, sizeof(g_system_dir));
      if (data) *(const char **)data = g_system_dir;
      return true;
    case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
      /* Per game when the host configured a save location: cores that save by
       * file write into it, and one folder per game keeps two games' files
       * apart. Without one, the working directory as an absolute path. */
      if (g_active && g_active->game_save_dir[0]) {
        if (data) *(const char **)data = g_active->game_save_dir;
        return true;
      }
      dir_or_cwd(g_save_answer, sizeof(g_save_answer));
      if (data) *(const char **)data = g_save_answer;
      return true;
    case RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY:
      dir_or_cwd(g_system_dir, sizeof(g_system_dir));
      if (data) *(const char **)data = g_system_dir;
      return true;
    case RETRO_ENVIRONMENT_GET_LIBRETRO_PATH:
      /* The core's own file, as libretro.h defines it ("the absolute path
       * from which this core was loaded"). A core uses it to find assets
       * beside its library; declining leaves it with no path at all, and a
       * core that then guesses ends up in the working directory. The path
       * the host loaded us from is inside the host's own folders. */
      if (!data) return false;
      if (!g_active || !g_active->core_path[0]) {
        *(const char **)data = NULL;
        return true;
      }
      *(const char **)data = g_active->core_path;
      return true;
#ifdef RETRO_ENVIRONMENT_GET_CURRENT_SOFTWARE_FRAMEBUFFER
    case RETRO_ENVIRONMENT_GET_CURRENT_SOFTWARE_FRAMEBUFFER:
      /* We hand cores their frames through the video callback, so there is
       * no frontend-owned buffer to lend. libretro.h says the call returns
       * true only when the framebuffer was successfully returned: refusing
       * is the honest answer. A core that gets true with the struct left
       * untouched (an earlier version did exactly that) reads an unset data
       * pointer and format as if the frontend had filled them in. */
      return false;
#endif
    case RETRO_ENVIRONMENT_GET_TARGET_SAMPLE_RATE:
      /* The device rate, so a core can resample to it itself. Answering this
       * is not an optimisation: a core that is not answered falls back to its
       * own hardware clock. SameBoy asks here and, on a false, samples its APU
       * at GB_get_clock_rate()/2 = 2097152 Hz -- a rate no audio device in the
       * app will open and ~35 000 stereo frames per emulated frame against a
       * 8192-frame ring. The command carries the experimental bit; a core asks
       * with the bit set and we compare the whole value, as libretro.h defines
       * it. */
      if (!data) return false;
      *(unsigned *)data = g_target_sample_rate;
      return true;
    case RETRO_ENVIRONMENT_GET_OVERSCAN:
      /* Overscan stays on: the core's full picture is drawn and the player
       * fits it, so nothing a core puts in the overscan border is cropped.
       * The record keeps the answer for a frontend that wants to know what
       * the core was told. */
      if (g_active) {
        g_active->av_answers.overscan_asked = true;
        g_active->av_answers.overscan = true;
        g_active->av_answers_recorded = true;
      }
      if (data) *(bool *)data = true;
      return true;
    case RETRO_ENVIRONMENT_GET_TARGET_REFRESH_RATE:
      /* The rate the frontend aims to display at, which a core uses to choose
       * among its own refresh rates. `data` is a float OUT-param. */
      if (!data) return false;
      *(float *)data = g_target_refresh_rate;
      if (g_active) {
        g_active->av_answers.refresh_asked = true;
        g_active->av_answers.target_refresh_rate = g_target_refresh_rate;
        g_active->av_answers_recorded = true;
      }
      return true;
    case RETRO_ENVIRONMENT_GET_LANGUAGE:
      /* The language a game's text should be in, as RETRO_LANGUAGE_*. The app
       * picks it from the player's settings; English until set. */
      if (!data) return false;
      *(unsigned *)data = g_language;
      return true;
    case RETRO_ENVIRONMENT_GET_USERNAME:
      /* The player's name, for games that greet or ask for one. An empty
       * string is a valid answer: the core falls back to its own default. */
      if (!data) return false;
      *(const char **)data = g_username;
      return true;
    case RETRO_ENVIRONMENT_GET_FASTFORWARDING:
      /* The core asks whether the frontend is running it faster than real
       * time. A core that is not answered assumes normal speed and throttles
       * itself to its own clock, which cancels the frontend's fast-forward:
       * the DOS core did exactly that and measured 1.29 at both 2x and 4x. */
      if (!data) return false;
      if (g_active) {
        *(bool *)data = g_active->throttle.mode == EZCORE_THROTTLE_FAST_FORWARD;
        g_active->fastforward_answer = *(bool *)data;
        g_active->fastforward_answered = true;
      } else {
        *(bool *)data = false;
      }
      return true;
    case RETRO_ENVIRONMENT_GET_THROTTLE_STATE: {
      /* The rate the frontend aims to call retro_run at, as the run loop
       * actually runs. A core uses it to skip its own frame limiter and to
       * decide how much of its work it can afford. */
      if (!data) return false;
      struct retro_throttle_state *state = (struct retro_throttle_state *)data;
      if (g_active) {
        state->mode = g_active->throttle.mode;
        state->rate = g_active->throttle.rate;
        g_active->throttle_answer = g_active->throttle;
        g_active->throttle_answered = true;
      } else {
        state->mode = RETRO_THROTTLE_UNBLOCKED;
        state->rate = 0.0f;
      }
      return true;
    }
    case RETRO_ENVIRONMENT_SET_FASTFORWARDING_OVERRIDE:
      /* The core asks the frontend to fast-forward for it (a loading screen it
       * cannot shorten). The frontend's own control stays in charge, so the
       * request is accepted as understood but not acted on: a core cannot
       * speed up a player who did not ask for it. */
      return true;
    case RETRO_ENVIRONMENT_SET_ROTATION: {
      /* Quarter turns counter-clockwise, applied to the displayed picture.
       * The frame buffer keeps its own size; a frontend that ignored this
       * showed a vertical arcade game on its side. */
      if (!g_active || !data) return false;
      unsigned rotation = *(const unsigned *)data;
      if (rotation > 3) return false;
      g_active->rotation = rotation;
      return true;
    }
    case RETRO_ENVIRONMENT_SET_GEOMETRY: {
      /* A new viewport without reinitialising the video driver. */
      if (!g_active || !data) return false;
      av_record_set_geometry(g_active,
                             (const struct retro_game_geometry *)data);
      return true;
    }
    case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO: {
      /* New video and audio parameters, possibly a new frame rate and sample
       * rate. The run loop reads the record to re-time its pacing and the
       * audio device reads it to keep the sound in step with the picture. */
      if (!g_active || !data) return false;
      const struct retro_system_av_info *av =
          (const struct retro_system_av_info *)data;
      av_record_set_geometry(g_active, &av->geometry);
      if (av->timing.fps > 0.0) g_active->fps = av->timing.fps;
      if (av->timing.sample_rate > 0.0)
        g_active->sample_rate = av->timing.sample_rate;
      return true;
    }
    case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
      enum retro_pixel_format fmt = *(const enum retro_pixel_format *)data;
      if (fmt != RETRO_PIXEL_FORMAT_0RGB1555 &&
          fmt != RETRO_PIXEL_FORMAT_XRGB8888 &&
          fmt != RETRO_PIXEL_FORMAT_RGB565) {
        return false;
      }
      if (g_active) g_active->pixfmt = fmt;
      return true;
    }
    case RETRO_ENVIRONMENT_GET_LOG_INTERFACE: {
      struct retro_log_callback *cb = data;
      if (cb) cb->log = bridge_log;
      return true;
    }
    case RETRO_ENVIRONMENT_SET_MESSAGE: {
      const struct retro_message *msg = data;
      if (msg && msg->msg) emit_log(1, "[core] %s\n", msg->msg);
      return true;
    }
    /* ---- P1b: core options & capability surface ---- */
    case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
      /* Core asks the host which options API version it supports.
       * We report v2, enabling SET_CORE_OPTIONS_V2 / V2_INTL. */
      if (data) *(unsigned *)data = EZCORE_CORE_OPTIONS_VERSION;
      return true;
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
      return store_core_options_v2((const struct retro_core_options_v2 *)data);
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL: {
      /* We report options version 2, which promises this call too. An
       * earlier version had no case for it, so every core built from the
       * standard libretro options template (PPSSPP among them) had all of
       * its options silently dropped and GET_VARIABLE failed for every key.
       * Like the v1 INTL case we keep the canonical US definitions; option
       * keys and values are language-independent. */
      const struct retro_core_options_v2_intl *intl = data;
      return store_core_options_v2(intl ? intl->us : NULL);
    }
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL: {
      /* v1 INTL variant: the US (English) definitions are stored; the
       * translated `local` set is not, because option keys and values are
       * language-independent and the host surface exposes the canonical
       * strings. */
      const struct retro_core_options_intl *opts_intl = data;
      return store_core_options_v1(opts_intl ? opts_intl->us : NULL);
    }
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
      /* v1: a plain retro_core_option_definition array. */
      return store_core_options_v1(
          (const struct retro_core_option_definition *)data);
    case RETRO_ENVIRONMENT_SET_VARIABLES:
      /* The oldest options API, still used by the LCD-handheld and Atari
       * 2600 cores. Stored exactly like the newer sets so the host option
       * surface and GET_VARIABLE work for them too. */
      return store_legacy_variables((const struct retro_variable *)data);
    case RETRO_ENVIRONMENT_SET_VARIABLE: {
      /* The core forces one option's value (its own hotkey, a migrated
       * setting). A NULL struct only asks whether the call is available. */
      const struct retro_variable *var = data;
      if (!g_active) return false;
      if (!var) return true;
      if (!var->key || !var->value) return false;
      for (unsigned i = 0; i < g_active->num_core_options; i++) {
        struct ezcore_core_option *co = &g_active->core_options[i];
        if (!co->key || strcmp(co->key, var->key) != 0) continue;
        /* libretro.h: the value must be one the option defines. */
        bool defined = false;
        for (unsigned j = 0; j < co->num_values; j++)
          if (co->values[j] && strcmp(co->values[j], var->value) == 0)
            defined = true;
        if (!defined) return false;
        if (!co->value || strcmp(co->value, var->value) != 0) {
          free(co->value);
          co->value = ezcore_strdup(var->value);
          g_active->core_options_dirty = true;
        }
        return true;
      }
      return false;
    }
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY: {
      /* Shows or hides one option. A NULL struct only asks whether the
       * call is available; an unknown key is a core's mistake, not ours. */
      const struct retro_core_option_display *display = data;
      if (!g_active) return false;
      if (!display) return true;
      if (!display->key) return false;
      for (unsigned i = 0; i < g_active->num_core_options; i++) {
        struct ezcore_core_option *co = &g_active->core_options[i];
        if (co->key && strcmp(co->key, display->key) == 0) {
          co->visible = display->visible;
          return true;
        }
      }
      return false;
    }
    case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK: {
      /* The core registers the function that re-computes visibility. A
       * NULL struct unsets it but still proves the call is available. */
      const struct retro_core_options_update_display_callback *update = data;
      if (!g_active) return false;
      g_active->options_update_display = update ? update->callback : NULL;
      return true;
    }
    case RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK: {
      /* Keyboard-driven cores (DOS, computers) want key events, not only
       * polled state; ezcore_set_key delivers both. */
      const struct retro_keyboard_callback *kb = data;
      if (!g_active || !kb) return false;
      g_active->keyboard_cb = kb->callback;
      return true;
    }
    case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
      /* The joypad state already answers RETRO_DEVICE_ID_JOYPAD_MASK. */
      return true;
    case RETRO_ENVIRONMENT_GET_VARIABLE: {
      /* How a core reads an option value. Without this every core runs on
       * its own defaults whatever the host set. An unknown key is answered
       * "no such option" (value NULL, false) per libretro.h. */
      struct retro_variable *var = data;
      if (!g_active || !var || !var->key) return false;
      var->value = NULL;
      for (unsigned i = 0; i < g_active->num_core_options; i++) {
        const struct ezcore_core_option *co = &g_active->core_options[i];
        if (co->key && strcmp(co->key, var->key) == 0) {
          var->value = co->value;
          return co->value != NULL;
        }
      }
      return false;
    }
    case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE: {
      /* Reports, then clears, whether any value changed since the last ask.
       * Clearing on read is the libretro contract: cores poll this every
       * frame and reconfigure when it is true. */
      if (!g_active || !data) return false;
      *(bool *)data = g_active->core_options_dirty;
      g_active->core_options_dirty = false;
      return true;
    }
    case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS: {
      /* Array is terminated by a zeroed-out descriptor (description == NULL). */
      const struct retro_input_descriptor *descs = data;
      if (!g_active) return false;
      ezcore_free_input_descs(g_active);
      if (!descs) return true;
      unsigned count = 0;
      while (count < 1024 && descs[count].description) count++;
      if (count == 0) return true;
      g_active->input_descs =
          (struct ezcore_input_desc *)calloc(count, sizeof(*g_active->input_descs));
      if (!g_active->input_descs) return false;
      g_active->num_input_descs = count;
      for (unsigned i = 0; i < count; i++) {
        g_active->input_descs[i].port = descs[i].port;
        g_active->input_descs[i].device = descs[i].device;
        g_active->input_descs[i].index = descs[i].index;
        g_active->input_descs[i].id = descs[i].id;
        g_active->input_descs[i].description = ezcore_strdup(descs[i].description);
      }
      return true;
    }
    case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO: {
      /* Array is terminated by a zeroed-out entry. */
      const struct retro_controller_info *infos = data;
      if (!g_active) return false;
      ezcore_free_controller_ports(g_active);
      if (!infos) return true;
      unsigned count = 0;
      while (count < 1024 && (infos[count].types || infos[count].num_types))
        count++;
      if (count == 0) return true;
      g_active->controller_ports =
          (struct ezcore_controller_port *)calloc(count, sizeof(*g_active->controller_ports));
      if (!g_active->controller_ports) return false;
      g_active->num_controller_ports = count;
      for (unsigned i = 0; i < count; i++) {
        unsigned nt = infos[i].num_types;
        g_active->controller_ports[i].num_types = nt;
        if (nt > 0 && infos[i].types) {
          g_active->controller_ports[i].types =
              (struct ezcore_controller_desc *)calloc(nt, sizeof(struct ezcore_controller_desc));
          for (unsigned j = 0; j < nt; j++) {
            g_active->controller_ports[i].types[j].desc =
                ezcore_strdup(infos[i].types[j].desc);
            g_active->controller_ports[i].types[j].id = infos[i].types[j].id;
          }
        }
      }
      return true;
    }
    case RETRO_ENVIRONMENT_SET_MEMORY_MAPS: {
      const struct retro_memory_map *map = data;
      if (!g_active) return false;
      ezcore_free_mem_descs(g_active);
      if (!map || !map->descriptors) return true;
      unsigned count = map->num_descriptors;
      if (count == 0) return true;
      g_active->mem_descs =
          (struct ezcore_mem_desc *)calloc(count, sizeof(*g_active->mem_descs));
      if (!g_active->mem_descs) return false;
      g_active->num_mem_descs = count;
      for (unsigned i = 0; i < count; i++) {
        const struct retro_memory_descriptor *md = &map->descriptors[i];
        g_active->mem_descs[i].flags = md->flags;
        /* ptr aliases core-owned memory; we store it but do NOT free it */
        g_active->mem_descs[i].ptr = md->ptr;
        g_active->mem_descs[i].offset = md->offset;
        g_active->mem_descs[i].start = md->start;
        g_active->mem_descs[i].select = md->select;
        g_active->mem_descs[i].disconnect = md->disconnect;
        g_active->mem_descs[i].len = md->len;
        g_active->mem_descs[i].addrspace = ezcore_strdup(md->addrspace);
      }
      return true;
    }
    /* ---- Save-state contract ----
     *
     * SET_SERIALIZATION_QUIRKS is a two-way answer: the core sends the flags
     * it wants and the frontend keeps the ones it can honour, clearing the
     * rest (libretro.h:1714-1727). Silently keeping a flag we do not
     * implement would tell a core its states are portable when they are not.
     *
     * What this host can promise: states are written to disk and may be
     * loaded in a later session, so a core's single-session, endian- and
     * platform-dependent state cannot be honoured -- those bytes would be
     * restored into a session they were never meant for, or on another
     * machine. They are cleared here and the app refuses to export such a
     * state (ezcore_serialization_flags says which). Variable size is
     * honoured: a snapshot is always taken at the size the core reports at
     * that moment, and loading checks the size the core accepts, never a
     * remembered one.
     *
     * MUST_INITIALIZE is the core telling us its first serialize_size may
     * be 0; the harness and the app already treat a 0 as "probe again after
     * a frame" rather than "no save states", so it is kept. INCOMPLETE is
     * informational -- the state is usable for save/load, just not for
     * frame-exact netplay -- and is kept so the app can say so. */
    case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS: {
      if (!g_active || !data) return false;
      uint64_t asked = *(const uint64_t *)data;
      const uint64_t honoured =
          RETRO_SERIALIZATION_QUIRK_INCOMPLETE |
          RETRO_SERIALIZATION_QUIRK_MUST_INITIALIZE |
          RETRO_SERIALIZATION_QUIRK_CORE_VARIABLE_SIZE |
          RETRO_SERIALIZATION_QUIRK_FRONT_VARIABLE_SIZE;
      g_active->serialization_quirks = asked & honoured;
      *(uint64_t *)data = g_active->serialization_quirks;
      return true;
    }
    /* The legacy shim for the same call (libretro.h:2788-2794). A core that
     * sends it gets the same answer; a core that sends both is not asked to
     * care, because the answer is the same either way. */
    case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS_2: {
      if (!g_active || !data) return false;
      uint64_t asked = *(const uint64_t *)data;
      const uint64_t honoured =
          RETRO_SERIALIZATION_QUIRK_INCOMPLETE |
          RETRO_SERIALIZATION_QUIRK_MUST_INITIALIZE |
          RETRO_SERIALIZATION_QUIRK_CORE_VARIABLE_SIZE |
          RETRO_SERIALIZATION_QUIRK_FRONT_VARIABLE_SIZE;
      g_active->serialization_quirks = asked & honoured;
      *(uint64_t *)data = g_active->serialization_quirks;
      return true;
    }
    /* A state taken here is the one the player writes to disk and may load
     * into a later session of the same game, so the answer is NORMAL --
     * never the runahead or rollback contexts, which allow pointers and a
     * different byte order. Answering NORMAL is what makes a core leave
     * those out; answering with a context it is not in would corrupt its
     * state instead. `data` may be NULL: the call is then a probe for
     * support, and it is still true (libretro.h:2463-2478). */
    case RETRO_ENVIRONMENT_GET_SAVESTATE_CONTEXT:
      if (data) *(int *)data = RETRO_SAVESTATE_CONTEXT_NORMAL;
      return true;
    /* ---- P8: GPU render context (the GPU render-context design) ----
     *
     * These four answers are what unblocks a GL- or Vulkan-defaulting core.
     * Two of them are the reason this is not a one-liner:
     *
     *   SET_HW_RENDER must answer FALSE when no context can be made, so the
     *   core falls back to software. Answering true without a working context
     *   is the worst possible outcome: the core stops using its own renderer
     *   and renders into nothing.
     *
     *   GET_PREFERRED_HW_RENDER must not advertise a context type we cannot
     *   actually create, for the same reason. A core that trusts this and then
     *   gets a false from SET_HW_RENDER may not have a software path, so
     *   over-advertising here is a crash, not a downgrade.
     */
    case RETRO_ENVIRONMENT_SET_HW_RENDER: {
      if (!g_active || !data) return false;
      const struct retro_hw_render_callback *cb =
          (const struct retro_hw_render_callback *)data;

      enum ezcore_gpu_api api;
      switch (cb->context_type) {
        case RETRO_HW_CONTEXT_OPENGL:       api = EZCORE_GPU_OPENGL; break;
        case RETRO_HW_CONTEXT_OPENGLES2:    api = EZCORE_GPU_OPENGLES2; break;
        case RETRO_HW_CONTEXT_OPENGL_CORE:  api = EZCORE_GPU_OPENGL_CORE; break;
        case RETRO_HW_CONTEXT_OPENGLES3:    api = EZCORE_GPU_OPENGLES3; break;
        case RETRO_HW_CONTEXT_VULKAN:
          /* Refused until frames can be handed over. ezcore_gpu_vulkan.c makes
           * an instance and a device, but there is no set_image handoff and
           * no readback, so saying yes would leave the core drawing into
           * nothing -- Flycast then crashes on a renderer it never created.
           * Refusing sends it to its OpenGL path, which works. */
          emit_log(2, "[ezcore] SET_HW_RENDER vulkan refused: frame "
                      "handoff not implemented yet\n");
          return false;
        default: return false;   /* D3D/Metal/PS2: not offered, say so */
      }

      /* Create a context, replacing any previous one for this session. */
      ezcore_gpu_destroy(g_active->gpu);
      g_active->gpu = NULL;
      char err[192] = {0};
      enum ezcore_gpu_init_result r = ezcore_gpu_init(
          &g_active->gpu, api, cb->version_major, cb->version_minor, true, err,
          sizeof(err));
      if (r != EZCORE_GPU_INIT_OK) {
        /* Deliberately NOT logged as a failure: a machine with no GPU is a
         * normal state, and a core falling back to software is correct
         * behaviour. Set EZCORE_GPU_DEBUG to see why, when debugging. */
        emit_log(2, "[ezcore] SET_HW_RENDER %s refused: %s\n",
                 ezcore_gpu_api_name(api), err);
        return false;
      }
      g_active->gpu_api = api;
      g_active->hw_render_cb = (struct retro_hw_render_callback *)cb;
      g_active->gpu_negotiated = false;   /* no context_reset seen yet */
      hw_install_callbacks(g_active->hw_render_cb);
      return true;
    }
    case RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER: {
      /* `data` is an OUT-PARAM (`unsigned *`): the frontend writes the context
       * type it prefers. An earlier version read it as an input and echoed it
       * back, but cores pass it uninitialised (Flycast: `u32 preferred;`), so
       * the answer depended on stack garbage. When it came back false Flycast
       * fell through to Vulkan, which we could not actually serve.
       *
       * Desktop GL first (what RetroArch's GL driver answers, and the path the
       * most cores are tested on), GLES3 where only that exists. Never Vulkan
       * while SET_HW_RENDER refuses it. Probing does not create a context. */
      if (!data) return false;
      if (ezcore_gpu_supported(EZCORE_GPU_OPENGL)) {
        *(unsigned *)data = RETRO_HW_CONTEXT_OPENGL;
        return true;
      }
      if (ezcore_gpu_supported(EZCORE_GPU_OPENGLES3)) {
        *(unsigned *)data = RETRO_HW_CONTEXT_OPENGLES3;
        return true;
      }
      return false;
    }
    case RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE: {
      if (!g_active || !g_active->gpu || !data) return false;
      /* libretro.h:1638 requires context_reset to have been called before
       * this returns anything. Answering before then hands the core an
       * interface for a context it has not been told about. */
      if (!g_active->gpu_negotiated) return false;

      /* `data` is an OUT-PARAM ONLY: `const retro_hw_render_interface **`.
       * The first version of this file read `in->interface_type` out of it as
       * though the core had sent a struct in, but the core only passes a
       * pointer to receive one -- so it branched on uninitialised memory and
       * refused to answer a GLES3 core. The active API is already recorded in
       * the session from SET_HW_RENDER, so there is nothing to read. */
      if (g_active->gpu_api == EZCORE_GPU_VULKAN) {
        g_active->hw_iface_vk.interface_type = RETRO_HW_RENDER_INTERFACE_VULKAN;
        g_active->hw_iface_vk.interface_version =
            EZCORE_HW_RENDER_INTERFACE_VULKAN_VERSION;
        g_active->hw_iface_vk.get_device_proc_addr =
            ezcore_gpu_get_proc_address(g_active->gpu, "vkGetDeviceProcAddr");
        g_active->hw_iface_vk.get_instance_proc_addr =
            ezcore_gpu_get_proc_address(g_active->gpu, "vkGetInstanceProcAddr");
        g_active->hw_iface_vk.handle = g_active->gpu;
        *(struct retro_hw_render_interface **)data =
            (struct retro_hw_render_interface *)&g_active->hw_iface_vk;
        return true;
      }

      /* GL/GLES cores use the plain retro_hw_render_interface, and there is NO
       * retro_hw_render_interface_gl: the enum (libretro.h:3768-3801) is
       * Vulkan, D3D9/10/11/12 and GSkit-PS2 only. An earlier version tagged
       * the GL interface RETRO_HW_RENDER_INTERFACE_VULKAN, which would have
       * had a GL core cast our two-field struct to the Vulkan struct and read a
       * VkInstance out of bytes holding interface_version. */
      g_active->hw_iface_gl.interface_type = RETRO_HW_RENDER_INTERFACE_DUMMY;
      g_active->hw_iface_gl.interface_version = 0;
      *(struct retro_hw_render_interface **)data =
          (struct retro_hw_render_interface *)&g_active->hw_iface_gl;
      return true;
    }
    case RETRO_ENVIRONMENT_SET_PROC_ADDRESS_CALLBACK: {
      /* libretro.h: the CORE hands the frontend a lookup for the core's own
       * extensions (`const struct retro_get_proc_address_interface *`), and
       * "the frontend must maintain its own copy". An earlier version read
       * this backwards and wrote our GL resolver into the core's const
       * struct -- corrupting core memory in every core that announces one.
       * A core gets GL functions from retro_hw_render_callback's
       * get_proc_address, which hw_install_callbacks sets. */
      const struct retro_get_proc_address_interface *iface = data;
      if (!g_active || !iface) return false;
      g_active->core_proc_iface = *iface;
      return true;
    }
    case RETRO_ENVIRONMENT_SHUTDOWN:
      /* The core is done: its main loop returned, or it hit a fatal error it
       * cannot recover from. Answer true (libretro: the request was seen) and
       * remember it, so the host closes the game screen and the run loop
       * stops feeding the core instead of calling into a dead emulator
       * (ScummVM's emulation thread has already exited when it asks). */
      if (g_active) atomic_store(&g_active->shutdown_requested, true);
      return true;
    default:
      env_declined(cmd);
      return false;
  }
}

/* Copies a GPU-rendered frame (OpenGL / GLES) into s->frame as XRGB8888, so
 * the rest of the pipeline -- the player, screenshots, save-state checks --
 * sees it exactly like a software frame. Reads the framebuffer the core drew
 * into, then flips it when GL's origin is bottom-left (the libretro default).
 * Returns false when there is nothing to read (no negotiated GL context, or
 * a Vulkan core, whose frames arrive differently and are not handled yet). */
static bool hw_readback(ezcore_session *s, unsigned width, unsigned height) {
  if (!s->gpu || !s->gpu_negotiated) return false;
  if (ezcore_gpu_api_of(s->gpu) == EZCORE_GPU_VULKAN) return false;
  typedef void (*bindfb_t)(unsigned, unsigned);
  typedef void (*readpixels_t)(int, int, int, int, unsigned, unsigned, void *);
  typedef void (*pixelstore_t)(unsigned, int);
  bindfb_t bind = (bindfb_t)ezcore_gpu_get_proc_address(s->gpu, "glBindFramebuffer");
  readpixels_t read = (readpixels_t)ezcore_gpu_get_proc_address(s->gpu, "glReadPixels");
  pixelstore_t store = (pixelstore_t)ezcore_gpu_get_proc_address(s->gpu, "glPixelStorei");
  if (!bind || !read) return false;
  size_t n = (size_t)width * height;
  if (width != s->frame_w || height != s->frame_h || !s->frame) {
    free(s->frame);
    s->frame = malloc(n * 4);
    if (!s->frame) { s->frame_w = s->frame_h = 0; return false; }
    s->frame_w = width;
    s->frame_h = height;
  }
  uint8_t *rgba = malloc(n * 4);
  if (!rgba) return false;
  bind(0x8D40 /* GL_FRAMEBUFFER */, ezcore_gpu_current_framebuffer(s->gpu));
  if (store) store(0x0D05 /* GL_PACK_ALIGNMENT */, 1);
  /* GL_RGBA + GL_UNSIGNED_BYTE is the one combination GLES guarantees. */
  read(0, 0, (int)width, (int)height, 0x1908 /* GL_RGBA */,
       0x1401 /* GL_UNSIGNED_BYTE */, rgba);
  bool flip = !s->hw_render_cb || s->hw_render_cb->bottom_left_origin;
  for (unsigned y = 0; y < height; y++) {
    const uint8_t *src = rgba + (size_t)(flip ? height - 1 - y : y) * width * 4;
    uint32_t *dst = s->frame + (size_t)y * width;
    for (unsigned x = 0; x < width; x++, src += 4) {
      dst[x] = 0xFF000000u | ((uint32_t)src[0] << 16) |
               ((uint32_t)src[1] << 8) | src[2];
    }
  }
  free(rgba);
  return true;
}

static void video_cb(const void *data, unsigned width, unsigned height,
                     size_t pitch) {
  if (!g_active || !data || width == 0 || height == 0) return;
  ezcore_session *s = g_active;
  /* A GPU core passes this sentinel instead of pixels: the frame is in its
   * framebuffer. It is (void *)-1, so it must never be read as memory. */
  if (data == RETRO_HW_FRAME_BUFFER_VALID) {
    hw_readback(s, width, height);
    return;
  }
  if (width != s->frame_w || height != s->frame_h) {
    free(s->frame);
    s->frame = malloc((size_t)width * height * 4);
    if (!s->frame) return;
    s->frame_w = width;
    s->frame_h = height;
  }
  if (s->pixfmt == RETRO_PIXEL_FORMAT_XRGB8888) {
    const uint8_t *src = data;
    for (unsigned y = 0; y < height; y++) {
      memcpy(s->frame + (size_t)y * width,
             src + (size_t)y * pitch, (size_t)width * 4);
    }
    return;
  }
  /* 0RGB1555 / RGB565 -> XRGB8888 expansion. */
  const uint8_t *src = data;
  for (unsigned y = 0; y < height; y++) {
    const uint16_t *row = (const uint16_t *)(src + (size_t)y * pitch);
    for (unsigned x = 0; x < width; x++) {
      uint16_t p = row[x];
      unsigned r, g, b;
      if (s->pixfmt == RETRO_PIXEL_FORMAT_RGB565) {
        r = (p >> 11) & 0x1F;
        g = (p >> 5) & 0x3F;
        b = p & 0x1F;
        r = (r << 3) | (r >> 2);
        g = (g << 2) | (g >> 4);
        b = (b << 3) | (b >> 2);
      } else {
        r = (p >> 10) & 0x1F;
        g = (p >> 5) & 0x1F;
        b = p & 0x1F;
        r = (r << 3) | (r >> 2);
        g = (g << 3) | (g >> 2);
        b = (b << 3) | (b >> 2);
      }
      s->frame[(size_t)y * width + x] =
          (uint32_t)((r << 16) | (g << 8) | b);
    }
  }
}

static void audio_sample_cb(int16_t left, int16_t right) {
  if (!g_active) return;

  /* The native device, when open, gets the same samples through a lock-free
   * ring. This runs before the legacy buffer check: that buffer is drained by
   * the Dart caller and must never starve the device clock. */
  int16_t frame[2] = {left, right};
  ezcore_audio_feed(frame, 1);

  ezcore_session *s = g_active;
  if (s->audio_len + 1 > s->audio_cap) return; /* drop on overflow (v0) */
  s->audio[s->audio_len * 2] = left;
  s->audio[s->audio_len * 2 + 1] = right;
  s->audio_len++;
}

static size_t audio_batch_cb(const int16_t *data, size_t frames) {
  for (size_t i = 0; i < frames; i++)
    audio_sample_cb(data[i * 2], data[i * 2 + 1]);
  return frames;
}

static void input_poll_cb(void) {}

/* Answers a core's input queries from the state the host set. */
static int16_t input_state_cb(unsigned port, unsigned device,
                              unsigned index, unsigned id) {
  ezcore_session *s = g_active;
  if (!s || port >= 4) return 0;
  switch (device) {
    case RETRO_DEVICE_JOYPAD: {
      uint32_t mask = s->input_buttons[port];
      if (id < 16) return (int16_t)((mask >> id) & 1);
      /* RETRO_DEVICE_ID_JOYPAD_MASK: return full bitmask */
      if (id == RETRO_DEVICE_ID_JOYPAD_MASK) return (int16_t)mask;
      return 0;
    }
    case RETRO_DEVICE_ANALOG:
      if (index == RETRO_DEVICE_INDEX_ANALOG_BUTTON) {
        /* Analog buttons (pressure triggers) follow the digital button:
         * pressed reads fully pulled. */
        if (id >= 16) return 0;
        return ((s->input_buttons[port] >> id) & 1) ? 0x7fff : 0;
      }
      if (index > 1 || id > 1) return 0;
      return s->analog[port][index][id];
    case RETRO_DEVICE_MOUSE:
      if (port != 0) return 0;
      if (id == RETRO_DEVICE_ID_MOUSE_X) return s->mouse_frame_dx;
      if (id == RETRO_DEVICE_ID_MOUSE_Y) return s->mouse_frame_dy;
      return id < 32 ? (int16_t)((s->mouse_buttons >> id) & 1) : 0;
    case RETRO_DEVICE_KEYBOARD:
      if (port != 0 || id >= RETROK_LAST) return 0;
      return (s->keys[id / 8] >> (id % 8)) & 1;
    case RETRO_DEVICE_POINTER:
      if (port != 0 || index != 0) return 0;
      if (id == RETRO_DEVICE_ID_POINTER_X) return s->pointer_x;
      if (id == RETRO_DEVICE_ID_POINTER_Y) return s->pointer_y;
      if (id == RETRO_DEVICE_ID_POINTER_PRESSED) return s->pointer_pressed;
      if (id == RETRO_DEVICE_ID_POINTER_COUNT) return s->pointer_pressed ? 1 : 0;
      return 0;
    default:
      return 0;
  }
}

/* ---- public API ---- */

int ezcore_abi_version(void) { return EZCORE_ABI_VERSION; }

#define LOAD_SYM(s, field, sym)                                  \
  do {                                                           \
    s->field = ez_dyn_sym(s->handle, sym);                       \
    if (!s->field) {                                             \
      snprintf(err, err_len, "core missing symbol: %s", sym);    \
      ez_dyn_close(s->handle);                                   \
      free(s);                                                   \
      return NULL;                                               \
    }                                                            \
  } while (0)

ezcore_session *ezcore_load(const char *core_path, char *err, size_t err_len) {
  ezcore_session *s = calloc(1, sizeof(*s));
  if (!s) return NULL;
  snprintf(s->core_path, sizeof(s->core_path), "%s", core_path);

  /* Initialize the render platform before mapping any core. Mapping a large
   * core library can perturb the host GL stack: with Mesa 26.2.4, dlopen()ing
   * Play! or LRPS2 before EGL is initialized makes the later eglInitialize
   * segfault inside the DRI screen path, while initializing EGL first leaves
   * the same core working. The probe is soft (failure is ignored: cores that
   * need no GPU and machines with no GL are unaffected) and runs once per
   * process; the display stays initialized for the session's SET_HW_RENDER. */
  static bool s_render_prewarmed = false;
  if (!s_render_prewarmed) {
    struct ezcore_gpu_context *warm = NULL;
    char werr[128];
    (void)ezcore_gpu_init(&warm, EZCORE_GPU_OPENGLES3, 3, 2, true, werr,
                          sizeof werr);
    if (warm) ezcore_gpu_destroy(warm);
    s_render_prewarmed = true;
  }

  s->handle = ez_dyn_open(core_path, err, err_len);
  if (!s->handle) {
    free(s);
    return NULL;
  }
  LOAD_SYM(s, retro_init, "retro_init");
  LOAD_SYM(s, retro_deinit, "retro_deinit");
  LOAD_SYM(s, retro_api_version, "retro_api_version");
  LOAD_SYM(s, retro_get_system_info, "retro_get_system_info");
  LOAD_SYM(s, retro_get_system_av_info, "retro_get_system_av_info");
  LOAD_SYM(s, retro_load_game, "retro_load_game");
  LOAD_SYM(s, retro_run, "retro_run");
  LOAD_SYM(s, retro_reset, "retro_reset");
  /* Optional: a core may not export it, and then the device stays whatever
   * the core defaults to. */
  s->retro_set_controller_port_device =
      ez_dyn_sym(s->handle, "retro_set_controller_port_device");
  s->retro_unload_game = ez_dyn_sym(s->handle, "retro_unload_game");
  s->retro_get_memory_data = ez_dyn_sym(s->handle, "retro_get_memory_data");
  s->retro_get_memory_size = ez_dyn_sym(s->handle, "retro_get_memory_size");
  /* Cheat entry points are core-optional; cores without cheat support still
   * need to load for video, audio, input, and save-state functionality. */
  s->retro_cheat_reset = ez_dyn_sym(s->handle, "retro_cheat_reset");
  s->retro_cheat_set = ez_dyn_sym(s->handle, "retro_cheat_set");
  /* Save-state entry points are core-optional (older cores may omit them). */
  s->retro_serialize_size = ez_dyn_sym(s->handle, "retro_serialize_size");
  s->retro_serialize = ez_dyn_sym(s->handle, "retro_serialize");
  s->retro_unserialize = ez_dyn_sym(s->handle, "retro_unserialize");

  if (s->retro_api_version() != 1) {
    snprintf(err, err_len, "unsupported libretro API version");
    ez_dyn_close(s->handle);
    free(s);
    return NULL;
  }
  struct retro_system_info info = {0};
  s->retro_get_system_info(&info);
  snprintf(s->name, sizeof(s->name), "%s",
           info.library_name ? info.library_name : "?");
  snprintf(s->version, sizeof(s->version), "%s",
           info.library_version ? info.library_version : "?");

  void (*set_env)(retro_environment_t) =
      ez_dyn_sym(s->handle, "retro_set_environment");
  void (*set_video)(retro_video_refresh_t) =
      ez_dyn_sym(s->handle, "retro_set_video_refresh");
  void (*set_audio)(retro_audio_sample_t) =
      ez_dyn_sym(s->handle, "retro_set_audio_sample");
  void (*set_audio_batch)(retro_audio_sample_batch_t) =
      ez_dyn_sym(s->handle, "retro_set_audio_sample_batch");
  void (*set_poll)(retro_input_poll_t) =
      ez_dyn_sym(s->handle, "retro_set_input_poll");
  void (*set_state)(retro_input_state_t) =
      ez_dyn_sym(s->handle, "retro_set_input_state");

  /* audio_cap is in FRAMES (stereo frame = 2 int16_t = 4 bytes).
   * Buffer bytes = audio_cap * 2 * sizeof(int16_t) = audio_cap * 4. */
  s->audio_cap = 8192;
  s->audio = malloc(s->audio_cap * 2 * sizeof(int16_t));
  if (!s->audio) {
    snprintf(err, err_len, "audio buffer alloc failed");
    ez_dyn_close(s->handle);
    free(s);
    return NULL;
  }
  s->pixfmt = RETRO_PIXEL_FORMAT_0RGB1555; /* libretro default */
  g_active = s;

  g_env_declined_count = 0;
  if (set_env) set_env(env_cb);

  /* QUIRK init-before-callbacks: Mesen's retro_set_video_refresh
   * dereferences its Console, which only exists after retro_init
   * (spec-violating, verified in Mesen/Libretro/libretro.cpp).
   * Every other core keeps the spec order. */
  bool early_init = info.library_name &&
                    strstr(info.library_name, "Mesen") != NULL;
  if (early_init) {
    s->retro_init();
    s->inited = true;
  }

  if (set_video) set_video(video_cb);
  if (set_audio) set_audio(audio_sample_cb);
  if (set_audio_batch) set_audio_batch(audio_batch_cb);
  if (set_poll) set_poll(input_poll_cb);
  if (set_state) set_state(input_state_cb);
  return s;
}

void ezcore_unload(ezcore_session *s) {
  if (!s) return;
  /* Teardown order, matching RetroArch's core_unload_game (the frontend
   * cores are written against), with this session active so any callback
   * the core makes during it reaches the right place:
   *   1. the core's hw context_destroy, while the context still exists --
   *      RetroArch runs it (video_driver_free_hw_context) before
   *      retro_unload_game. PPSSPP depends on that: it deletes its graphics
   *      context object in retro_unload_game, so a context_destroy after it
   *      dereferenced freed memory. (An earlier version called it second.)
   *   2. retro_unload_game -- cores flush battery saves and caches here.
   *   3. retro_deinit, still with a live context: a core frees GL handles
   *      here, and they are only valid while a context is current.
   *   4. only now the GPU context itself. It used to go first, so a core's
   *      last GL calls hit a dead context (Mupen64Plus-Next crashed writing
   *      its shader cache). */
  ezcore_session *prev = g_active;
  g_active = s;
  /* context_destroy pairs with context_reset: a core whose load failed
   * before it was ever given its context must not be told to tear one down
   * (Dolphin then shut down a GL backend it never set up, calling NULL). */
  if (s->gpu && s->gpu_negotiated && s->hw_render_cb &&
      s->hw_render_cb->context_destroy) {
    s->hw_render_cb->context_destroy();
  }
  /* Battery bytes are copied out before retro_unload_game: the region belongs
   * to the core and teardown frees it, so a copy is the only thing that is
   * still readable afterwards. Persisting a save is the frontend's job in
   * libretro, and no session is a save-less session -- an unmodified region
   * writes back exactly what was restored, which is a no-op on disk. */
  unsigned char *battery = NULL;
  size_t battery_len = 0;
  if (s->game_loaded && s->save_path[0]) {
    void *region;
    size_t len;
    if (ezcore_battery_region(s, &region, &len)) {
      battery = (unsigned char *)malloc(len);
      if (battery) {
        memcpy(battery, region, len);
        battery_len = len;
      }
    }
  }
  if (s->game_loaded && s->retro_unload_game) s->retro_unload_game();
  if (battery_len) ezcore_battery_write(s->save_path, battery, battery_len);
  free(battery);
  /* Cores that save by file wrote into their per-game folder instead of a
   * memory region; the folder is packed into the same battery file so it is
   * backed up (and restored) exactly like one. Runs after unload_game, when
   * the core has flushed its save and closed it. */
  if (s->save_path[0]) ezcore_backup_save_dir(s->game_save_dir, s->save_path);
  s->game_loaded = false;
  /* The core is done with its content: release the mapping the session
   * loaded through ezcore_load_game_from_file. */
  ezcore_content_map_close(s->content_map);
  s->content_map = NULL;
  if (s->inited) {
    s->retro_deinit();
    s->inited = false;
  }
  if (s->gpu) {
    ezcore_gpu_destroy(s->gpu);
    s->gpu = NULL;
  }
  s->hw_render_cb = NULL;
  s->gpu_negotiated = false;
  g_active = prev == s ? NULL : prev;

  ezcore_free_core_options(s);
  ezcore_free_input_descs(s);
  ezcore_free_controller_ports(s);
  ezcore_free_mem_descs(s);
  ez_dyn_close(s->handle);
  free(s->frame);
  free(s->audio);
  free(s->battery_flushed);
  free(s);
}

bool ezcore_init(ezcore_session *s) {
  if (!s) return false;
  g_active = s;
  if (!s->inited) {
    s->retro_init();
    s->inited = true;
  }
  return true;
}

/* Load content into the session. Also releases every held button on all four
 * ports when the new game takes over (same stuck-input class as
 * ezcore_reset, see the note at the top of this file): frontends sample the
 * pad asynchronously, so a button still down when the user loads a game into
 * a live session stays latched in input_buttons and the freshly loaded core
 * reads 1 for that bit on its very first frames — phantom input held across
 * the game boundary. ezcore_unload needs no clear because it frees the
 * session outright.
 *
 * Placement is deliberate: after retro_load_game() and only on success. A
 * failed load leaves the session still running the previous game, so its
 * input state is live player input and must survive the attempt — clearing
 * unconditionally at the top would silently drop held buttons for a game that
 * never went away. Only the game boundary itself resets the pad. */
bool ezcore_load_game(ezcore_session *s, const char *rom_path, const void *data,
                   size_t size) {
  if (!s) return false;
  /* A load replaces the content, so the AV record of the previous one -- its
   * geometry, frame rate, rotation and recorded answers -- goes first. */
  av_record_clear(s);
  /* A new game starts at normal speed, and the answers the previous content's
   * core recorded are not this one's. */
  s->throttle.mode = EZCORE_THROTTLE_NONE;
  s->throttle.rate = 0.0f;
  s->fastforward_answered = false;
  s->fastforward_answer = false;
  s->throttle_answered = false;
  /* The save locations are derived BEFORE the core is loaded, because a core
   * asks GET_SAVE_DIRECTORY while retro_load_game runs and reads its own save
   * file there then (the SNES core reads its .srm with the cart). Deriving
   * them after the call would answer the first query with the bare save
   * directory and restore the save too late to be seen.
   *
   * Restoring here is the reason the bytes are authoritative: the core has
   * not run a frame yet, so a saved image can only be loaded now. The folder
   * is created first, so a core that saves at any point finds somewhere. */
  ezcore_save_path_for(s->save_path, sizeof(s->save_path), rom_path);
  game_save_dir_derive(s->game_save_dir, sizeof(s->game_save_dir), rom_path);
  if (s->game_save_dir[0]) ezcore_make_dirs(s->game_save_dir);
  ezcore_restore_save_dir(s->game_save_dir, s->save_path);
  /* After the restore, so a save this game already had always wins over an
   * old shared one, and before the core starts, so it sees the card. */
  ezcore_carry_over_saves(rom_path, s->game_save_dir);
  struct retro_game_info info = {rom_path, data, size, NULL};
  bool ok = s->retro_load_game(&info);
  /* Loading a game is what clears a previous session's shutdown request: a
   * core that asked to stop is replaced by the new one, which has not. */
  if (ok) atomic_store(&s->shutdown_requested, false);
  if (ok) clear_input(s);
  /* The core may have reset its ports while loading (a fresh console starts
   * with its defaults), so every port gets its device again now: the one the
   * app chose, or a plain joypad, which libretro assumes by default. Before
   * the input clear, because a core may reconfigure its input descriptors
   * here. */
  if (ok) apply_controller_devices(s);
  /* The memory-interface save is restored after the load: the core allocates
   * its save RAM in retro_load_game, so the region does not exist before. */
  if (ok) {
    ezcore_battery_restore(s, s->save_path);
  } else {
    s->save_path[0] = '\0';
    s->game_save_dir[0] = '\0';
  }
  /* libretro: the frontend asks for the AV info after loading content, and
   * cores rely on that. ClownMDEmu chooses its scanline renderer there, so a
   * host that only asked GPU cores left it with an unset callback and the
   * first frame jumped to a null pointer. The answer is also what the GPU
   * sizing below needs, so it is asked once, for every core. */
  struct retro_system_av_info av;
  memset(&av, 0, sizeof(av));
  if (ok) s->retro_get_system_av_info(&av);
  /* A GPU core renders into our framebuffer; size it to the largest frame
   * the core can produce, now that it can say (SET_HW_RENDER came during
   * load, before the geometry was known). */
  if (ok && s->gpu) {
    unsigned mw = av.geometry.max_width ? av.geometry.max_width : av.geometry.base_width;
    unsigned mh = av.geometry.max_height ? av.geometry.max_height : av.geometry.base_height;
    if (mw && mh) ezcore_gpu_resize(s->gpu, (int)mw, (int)mh);
    /* libretro: the FRONTEND calls context_reset once the context is usable
     * -- that is where a core creates its GL resources and resolves its GL
     * functions. Never calling it left every real GL core running with no
     * resources and NULL function pointers (Mupen64Plus-Next crashed in
     * glsm_ctl). Our shim runs first, then the core's own. */
    if (s->hw_render_cb && s->hw_render_cb->context_reset) {
      ezcore_session *prev = g_active;
      g_active = s;
      s->hw_render_cb->context_reset();
      g_active = prev;
    }
  }
  s->game_loaded = ok;
  /* The AV record starts fresh for this content and takes whatever the core
   * announced while loading; the rest comes from its own report now that
   * loading is over and querying is safe. */
  if (ok) av_record_fill_from_core(s);
  /* A core that asks the speed questions during load gets the same answer a
   * frame would give it: normal speed at its own rate. */
  if (ok) ezcore_set_throttle(s, EZCORE_THROTTLE_NONE, (float)s->fps);
  /* libretro.h: the host may call the visibility callback after loading a
   * game, to learn each option's initial visibility. */
  if (ok) run_option_display_callback(s);
  return ok;
}

/* Load content straight from a file: the runtime maps it copy-on-write and
 * hands the core a view of the mapping, so a multi-gigabyte disc image costs
 * the pages the core actually touches instead of its whole size in the heap.
 * Private and writable on purpose: some cores patch or byte-swap content in
 * place, and those writes stay in this process's private pages. A core that
 * declares need_fullpath gets the path and no data, exactly as with
 * ezcore_load_game. The mapping lives until ezcore_unload (the core may keep
 * pointers into content for the whole session).
 *
 * `content_offset` is where the content starts inside the file, for a disc's
 * data track or a container with a header; 0 means the whole file.
 *
 * Returns false when the file cannot be opened or mapped, or the core refuses
 * the content. */
bool ezcore_load_game_from_file(ezcore_session *s, const char *rom_path,
                                size_t content_offset) {
  if (!s || !rom_path) return false;
  struct retro_system_info sys = {0};
  s->retro_get_system_info(&sys);
  if (sys.need_fullpath) {
    return ezcore_load_game(s, rom_path, NULL, 0);
  }

  struct ezcore_content_map *map =
      ezcore_content_map_open(rom_path, content_offset);
  if (!map) return false;
  bool ok = ezcore_load_game(s, rom_path, ezcore_content_map_data(map),
                             ezcore_content_map_size(map));
  if (!ok) {
    ezcore_content_map_close(map);
    return false;
  }
  /* Loaded: the mapping is now owned by the session. An earlier one (a
   * second load without an unload) is released. */
  ezcore_content_map_close(s->content_map);
  s->content_map = map;
  return true;
}

void ezcore_run_frame(ezcore_session *s) {
  if (!s) return;
  /* A core that asked to shut down is not run again: its emulation thread
   * may already be gone (ScummVM returns from its main loop and asks), and
   * calling retro_run into that is undefined. The host reads
   * ezcore_shutdown_requested and closes the game screen. */
  if (atomic_load(&s->shutdown_requested)) return;
  g_active = s;
  /* One mouse snapshot per frame: every read inside retro_run sees the same
   * delta, and motion reported meanwhile waits for the next frame. */
  s->mouse_frame_dx = (int16_t)(s->mouse_pending_dx > 32767 ? 32767
                       : s->mouse_pending_dx < -32768 ? -32768 : s->mouse_pending_dx);
  s->mouse_frame_dy = (int16_t)(s->mouse_pending_dy > 32767 ? 32767
                       : s->mouse_pending_dy < -32768 ? -32768 : s->mouse_pending_dy);
  s->mouse_pending_dx = s->mouse_pending_dy = 0;
  s->retro_run();
  s->mouse_frame_dx = s->mouse_frame_dy = 0;
}

/* Reset the currently loaded game. Safe to call only after load_game.
 * Also releases every held button on all four ports (see the note at the top
 * of this file): clearing happens after the guard, so the early-out stays a
 * true no-op, but before retro_reset() so the core sees a clean input state
 * as it resets. A session that is valid and has a game loaded but no
 * retro_reset is left untouched — such a core cannot be reset at all, so
 * silently dropping the player's current input there would change behaviour
 * without delivering a reset. */
void ezcore_reset(ezcore_session *s) {
  if (!s || !s->game_loaded || !s->retro_reset) return;
  clear_input(s);
  /* A reset returns the core to its boot state, so an AV change the previous
   * run announced is gone with it: rotation back to upright, then the core's
   * own report is read again for geometry, rate and sample rate. */
  av_record_clear(s);
  s->retro_reset();
  av_record_fill_from_core(s);
}

const char *ezcore_core_name(ezcore_session *s) { return s ? s->name : "?"; }
const char *ezcore_core_version(ezcore_session *s) { return s ? s->version : "?"; }

/* Requires a loaded game: several cores (e.g. mGBA) dereference active
 * content here and segfault when called pre-load. Frontends must only
 * query geometry after ezcore_load_game succeeds. Answers from the live AV
 * record, which follows the core's own SET_GEOMETRY / SET_SYSTEM_AV_INFO
 * announcements, so a resolution switch is reported without asking the core. */
void ezcore_system_geometry(ezcore_session *s, unsigned *w, unsigned *h,
                         double *fps) {
  if (!s || !s->game_loaded) {
    if (w) *w = 0;
    if (h) *h = 0;
    if (fps) *fps = 0;
    return;
  }
  if (w) *w = s->base_w;
  if (h) *h = s->base_h;
  if (fps) *fps = s->fps;
}

void ezcore_aspect_ratio(ezcore_session *s, double *ratio) {
  if (ratio) *ratio = s && s->game_loaded ? s->aspect_ratio : 0.0;
}

double ezcore_current_fps(ezcore_session *s) {
  return s && s->game_loaded ? s->fps : 0.0;
}

void ezcore_set_throttle(ezcore_session *s, ezcore_throttle_mode mode,
                         float rate) {
  if (!s) return;
  s->throttle.mode = (unsigned)mode;
  s->throttle.rate = rate > 0.0f ? rate : 0.0f;
}

bool ezcore_shutdown_requested(ezcore_session *s) {
  return s && atomic_load(&s->shutdown_requested);
}

bool ezcore_last_fastforwarding_answer(ezcore_session *s, bool *out) {
  if (out) *out = false;
  if (!s || !s->fastforward_answered) return false;
  if (out) *out = s->fastforward_answer;
  return true;
}

bool ezcore_last_throttle_answer(ezcore_session *s, ezcore_throttle_state *out) {
  if (out) memset(out, 0, sizeof(*out));
  if (!s || !s->throttle_answered) return false;
  if (out) *out = s->throttle_answer;
  return true;
}

unsigned ezcore_rotation(ezcore_session *s) {
  return s && s->game_loaded ? s->rotation : 0;
}

bool ezcore_last_av_answers(ezcore_session *s, ezcore_av_query_answers *out) {
  if (out) memset(out, 0, sizeof(*out));
  if (!s || !s->game_loaded || !s->av_answers_recorded) return false;
  if (out) *out = s->av_answers;
  return true;
}

/* Sample rate from AV timing (valid after load_game). Returns 0 if unavailable. */
double ezcore_sample_rate(ezcore_session *s) {
  if (!s || !s->game_loaded) return 0.0;
  return s->sample_rate;
}

void ezcore_cheat_reset(ezcore_session *s) {
  if (s && s->retro_cheat_reset) s->retro_cheat_reset();
}

bool ezcore_cheat_set(ezcore_session *s, unsigned index, bool enabled,
                   const char *code) {
  if (!s || !code || !s->retro_cheat_set) return false;
  /* The libretro hook is void; true means dispatch was attempted, not that
   * the core validated the code. */
  s->retro_cheat_set(index, enabled, code);
  return true;
}

void ezcore_set_button(ezcore_session *s, unsigned port, unsigned button_id,
                    bool pressed) {
  if (!s || port >= 4 || button_id >= 16) return;
  if (pressed)
    s->input_buttons[port] |= (1u << button_id);
  else
    s->input_buttons[port] &= ~(1u << button_id);
}

/* Clear all buttons for a port. */
void ezcore_clear_buttons(ezcore_session *s, unsigned port) {
  if (!s || port >= 4) return;
  s->input_buttons[port] = 0;
}

void ezcore_set_analog(ezcore_session *s, unsigned port, unsigned stick,
                       unsigned axis, int16_t value) {
  if (!s || port >= 4 || stick > 1 || axis > 1) return;
  s->analog[port][stick][axis] = value;
}

void ezcore_mouse_move(ezcore_session *s, int dx, int dy) {
  if (!s) return;
  /* Saturate rather than overflow if a host floods motion between frames. */
  int64_t x = (int64_t)s->mouse_pending_dx + dx;
  int64_t y = (int64_t)s->mouse_pending_dy + dy;
  s->mouse_pending_dx = (int32_t)(x > 1000000 ? 1000000 : x < -1000000 ? -1000000 : x);
  s->mouse_pending_dy = (int32_t)(y > 1000000 ? 1000000 : y < -1000000 ? -1000000 : y);
}

void ezcore_set_mouse_button(ezcore_session *s, unsigned id, bool pressed) {
  if (!s || id >= 32) return;
  if (pressed) s->mouse_buttons |= (1u << id);
  else s->mouse_buttons &= ~(1u << id);
}

void ezcore_set_key(ezcore_session *s, unsigned keycode, bool pressed,
                    uint32_t character, uint16_t modifiers) {
  if (!s || keycode >= RETROK_LAST) return;
  if (pressed) s->keys[keycode / 8] |= (uint8_t)(1u << (keycode % 8));
  else s->keys[keycode / 8] &= (uint8_t)~(1u << (keycode % 8));
  if (s->keyboard_cb) {
    ezcore_session *prev = g_active;
    g_active = s; /* the callback may query input state */
    s->keyboard_cb(pressed, keycode, character, modifiers);
    g_active = prev;
  }
}

void ezcore_set_pointer(ezcore_session *s, int16_t x, int16_t y, bool pressed) {
  if (!s) return;
  s->pointer_x = x;
  s->pointer_y = y;
  s->pointer_pressed = pressed;
}

/* --- Safe frame/audio access (copies) --- */

/* Copies the latest frame's pixels into `out` as RGBA bytes.
 * `out` must be at least width*height*4 bytes.
 * Returns the number of bytes copied (width*height*4), or 0 if no frame yet. */
size_t ezcore_frame_pixels_copy(ezcore_session *s, uint8_t *out,
                             size_t out_size) {
  if (!s || !out) return 0;
  size_t need = (size_t)s->frame_w * s->frame_h * 4;
  if (need == 0 || need > out_size) return 0;
  for (size_t i = 0; i < need / 4; ++i) {
    uint32_t pixel = s->frame[i];
    out[i * 4] = (uint8_t)(pixel >> 16);
    out[i * 4 + 1] = (uint8_t)(pixel >> 8);
    out[i * 4 + 2] = (uint8_t)pixel;
    out[i * 4 + 3] = 255;
  }
  return need;
}

/* Returns width/height of latest frame. 0 when no frame yet. */
void ezcore_frame_size(ezcore_session *s, unsigned *w, unsigned *h) {
  if (!s) { if (w) *w = 0; if (h) *h = 0; return; }
  if (w) *w = s->frame_w;
  if (h) *h = s->frame_h;
}

/* Returns a const pointer to the latest frame (XRGB8888). Use for fast access
 * when the frame is only read. Do NOT free. */
const uint32_t *ezcore_frame_pixels(ezcore_session *s, unsigned *w, unsigned *h) {
  if (!s) return NULL;
  if (w) *w = s->frame_w;
  if (h) *h = s->frame_h;
  return s->frame;
}

/* Audio: frames appended by the audio batch callback; drained by player. */
size_t ezcore_audio_drain(ezcore_session *s, int16_t *out, size_t frames) {
  if (!s || !out) return 0;
  size_t n = s->audio_len < frames ? s->audio_len : frames;
  memcpy(out, s->audio, n * 2 * sizeof(int16_t));
  memmove(s->audio, s->audio + n * 2,
          (s->audio_len - n) * 2 * sizeof(int16_t));
  s->audio_len -= n;
  return n;
}

/* Drains up to `max_frames` stereo s16 samples into `out`.
 * `out` must be at least max_frames * 2 * sizeof(int16_t) bytes.
 * Returns number of frames actually drained. */
size_t ezcore_audio_drain_copy(ezcore_session *s, int16_t *out,
                            size_t max_frames) {
  return ezcore_audio_drain(s, out, max_frames);
}

/* Current number of audio frames queued in the ring buffer. */
size_t ezcore_audio_pending(ezcore_session *s) {
  return s ? s->audio_len : 0;
}

/* Save states live in the runtime (local vault today, sync providers
 * tomorrow). All three require a loaded game and degrade to 0/false
 * when the core omits the entry points. */
size_t ezcore_serialize_size(ezcore_session *s) {
  if (!s || !s->game_loaded || !s->retro_serialize_size) return 0;
  return s->retro_serialize_size();
}

bool ezcore_serialize(ezcore_session *s, void *out, size_t size) {
  if (!s || !s->game_loaded || !s->retro_serialize || !out) return false;
  return s->retro_serialize(out, size);
}

bool ezcore_unserialize(ezcore_session *s, const void *data, size_t size) {
  if (!s || !s->game_loaded || !s->retro_unserialize || !data) return false;
  return s->retro_unserialize(data, size);
}

uint64_t ezcore_serialization_flags(ezcore_session *s) {
  if (!s || !s->game_loaded) return 0;
  return s->serialization_quirks;
}

const char *ezcore_game_save_dir(ezcore_session *s) {
  if (!s || !s->game_loaded || !s->game_save_dir[0]) return NULL;
  return s->game_save_dir;
}

/* ---- Core Options & Capability Surface ---- */

/* Returns the version that the host reported to the core via
 * RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION.  Stored by the core in its
 * library_version string at load time; callers verify it there. */

unsigned ezcore_get_core_option_count(ezcore_session *s) {
  return s ? s->num_core_options : 0;
}

bool ezcore_get_core_option(ezcore_session *s, unsigned index,
                            const char **key, const char **default_value,
                            const char **value) {
  if (!s || index >= s->num_core_options) return false;
  const struct ezcore_core_option *co = &s->core_options[index];
  if (key) *key = co->key;
  if (default_value) *default_value = co->default_value;
  if (value) *value = co->value;
  return true;
}

bool ezcore_get_core_option_visible(ezcore_session *s, unsigned index) {
  if (!s || index >= s->num_core_options) return true;
  return s->core_options[index].visible;
}

bool ezcore_update_core_option_display(ezcore_session *s) {
  return run_option_display_callback(s);
}

bool ezcore_set_core_option(ezcore_session *s, const char *key,
                            const char *value) {
  if (!s || !key) return false;
  for (unsigned i = 0; i < s->num_core_options; i++) {
    struct ezcore_core_option *co = &s->core_options[i];
    if (co->key && strcmp(co->key, key) == 0) {
      /* Re-setting the current value is not a change: raising the update
       * flag would make the core reconfigure for nothing. */
      bool same = co->value && value && strcmp(co->value, value) == 0;
      if (!same) {
        free(co->value);
        co->value = ezcore_strdup(value);
        s->core_options_dirty = true;
        /* The core decides which options still apply to this value. */
        run_option_display_callback(s);
      }
      return true;
    }
  }
  return false;
}

unsigned ezcore_get_input_descriptor_count(ezcore_session *s) {
  return s ? s->num_input_descs : 0;
}

bool ezcore_get_input_descriptor(ezcore_session *s, unsigned index,
                                 unsigned *port, unsigned *device,
                                 unsigned *desc_index, unsigned *id,
                                 const char **description) {
  if (!s || index >= s->num_input_descs) return false;
  const struct ezcore_input_desc *d = &s->input_descs[index];
  if (port) *port = d->port;
  if (device) *device = d->device;
  if (desc_index) *desc_index = d->index;
  if (id) *id = d->id;
  if (description) *description = d->description;
  return true;
}

unsigned ezcore_get_controller_port_count(ezcore_session *s) {
  return s ? s->num_controller_ports : 0;
}

unsigned ezcore_get_controller_port_type_count(ezcore_session *s, unsigned port) {
  if (!s || port >= s->num_controller_ports) return 0;
  return s->controller_ports[port].num_types;
}

bool ezcore_get_controller_port_type(ezcore_session *s, unsigned port,
                                     unsigned type_index, unsigned *id,
                                     const char **description) {
  if (!s || port >= s->num_controller_ports) return false;
  const struct ezcore_controller_port *p = &s->controller_ports[port];
  if (type_index >= p->num_types) return false;
  const struct ezcore_controller_desc *d = &p->types[type_index];
  if (id) *id = d->id;
  if (description) *description = d->desc;
  return true;
}

bool ezcore_set_controller_port_device(ezcore_session *s, unsigned port,
                                       unsigned device) {
  if (!s || port >= 4 || !s->game_loaded || !s->retro_set_controller_port_device)
    return false;
  s->controller_device[port] = device;
  s->retro_set_controller_port_device(port, device);
  return true;
}

unsigned ezcore_get_controller_port_device(ezcore_session *s, unsigned port) {
  if (!s || port >= 4) return 0;
  return s->controller_device[port];
}

unsigned ezcore_get_memory_descriptor_count(ezcore_session *s) {
  return s ? s->num_mem_descs : 0;
}

bool ezcore_get_legacy_memory(ezcore_session *s, unsigned id,
                              void **ptr, size_t *size) {
  if (!s || !s->game_loaded || !s->retro_get_memory_data ||
      !s->retro_get_memory_size) return false;
  void *p = s->retro_get_memory_data(id);
  size_t n = s->retro_get_memory_size(id);
  if (!p || !n || n > (16u * 1024u * 1024u)) return false;
  if (ptr) *ptr = p;
  if (size) *size = n;
  return true;
}

bool ezcore_get_memory_descriptor(ezcore_session *s, unsigned index,
                                  uint64_t *flags, void **ptr,
                                  size_t *offset, size_t *start,
                                  size_t *select, size_t *disconnect,
                                  size_t *len, const char **addrspace) {
  if (!s || index >= s->num_mem_descs) return false;
  const struct ezcore_mem_desc *md = &s->mem_descs[index];
  if (flags) *flags = md->flags;
  if (ptr) *ptr = md->ptr;
  if (offset) *offset = md->offset;
  if (start) *start = md->start;
  if (select) *select = md->select;
  if (disconnect) *disconnect = md->disconnect;
  if (len) *len = md->len;
  if (addrspace) *addrspace = md->addrspace;
  return true;
}
