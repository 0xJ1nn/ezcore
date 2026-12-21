// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* ezview.c — one libretro core in a window (or headless), driven by the same
 * native run loop the app uses, with a JSON control channel on stdin.
 *
 * Why it exists
 * -------------
 * The app hides core failures: a black frame, a silent device, a core that
 * logged one warning before dying. ezview runs a core through
 * libezcore_runtime and shows what the runtime sees — the newest frame, the
 * run-loop percentiles, the log lines — while accepting line commands so a
 * person at the keyboard and an agent over a pipe can do the same things:
 * press buttons, take screenshots, save and load states, read statistics.
 *
 * The loop is the runtime's own (ezcore_loop_*): its thread calls retro_run and
 * publishes frames into a three-slot buffer. This process only reads, presents,
 * and writes input and controls through the loop API, which is exactly the
 * concurrency contract the loop documents. Audio is the runtime's native device
 * too (ezcore_audio_*); no second audio stack is introduced here.
 *
 * Exit codes follow the play harness where they apply:
 *   0 pass, 1 load/init failed, 2 load_game failed, 7 a capture could not be
 *   written, 10 bad arguments. Exit 9 (crash) is not produced: this player runs
 *   the core in-process, so a core that faults kills the process instead of
 *   reporting it. Run it under a supervisor if that distinction matters.
 */
#define _CRT_SECURE_NO_WARNINGS 1
#define SDL_MAIN_HANDLED 1

#include <SDL3/SDL.h>

#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#else
#include <time.h>
#endif

#include "ezcore_runtime.h"
#include "libretro.h"
#include "png_write.h"

#define MAX_TOKENS 8
#define LOG_RING 256
#define LOG_TEXT 480
#define CMD_QUEUE 256
#define CMD_TEXT 512
#define MAX_SHOTS 128
#define MAX_ERRORS 32
#define ERROR_TEXT 240
#define OVERLAY_LOG_LINES 12
#define PANE_LOG_LINES 16
#define PANE_LINE_H 10
#define MAX_OPTIONS 64

/* ------------------------------------------------------------------ */
/* Clock and sleep, monotonic, shared by every target. */
static uint64_t g_clock_origin;

static uint64_t now_ms(void) {
#if defined(_WIN32)
  static LARGE_INTEGER freq;
  static bool freq_ready;
  LARGE_INTEGER counter;
  if (!freq_ready) {
    QueryPerformanceFrequency(&freq);
    freq_ready = true;
  }
  QueryPerformanceCounter(&counter);
  if (freq.QuadPart == 0) return 0;
  return (uint64_t)(counter.QuadPart * 1000LL / freq.QuadPart);
#else
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
#endif
}

static uint64_t since_start_ms(void) {
  uint64_t now = now_ms();
  return now > g_clock_origin ? now - g_clock_origin : 0;
}

static void nap_ms(unsigned ms) {
#if defined(_WIN32)
  Sleep(ms);
#else
  struct timespec ts;
  ts.tv_sec = (time_t)(ms / 1000u);
  ts.tv_nsec = (long)(ms % 1000u) * 1000000L;
  nanosleep(&ts, NULL);
#endif
}

/* ------------------------------------------------------------------ */
/* Log ring. The runtime calls its log callback from whatever thread a core
 * logged on (usually the loop thread), so the ring and the file share one
 * mutex; the overlay and the `log` command copy out under it. */
typedef struct {
  uint64_t ms;
  int level;
  char text[LOG_TEXT];
} log_entry;

static SDL_Mutex *g_log_lock;
static log_entry g_log_ring[LOG_RING];
static unsigned g_log_count;   /* total lines ever pushed */
static FILE *g_log_file;

static const char *level_name(int level) {
  switch (level) {
    case 0: return "debug";
    case 1: return "info";
    case 2: return "warn";
    case 3: return "error";
    default: return "log";
  }
}

static void log_push(int level, const char *text) {
  if (!g_log_lock) return;
  SDL_LockMutex(g_log_lock);
  log_entry *slot = &g_log_ring[g_log_count % LOG_RING];
  slot->ms = since_start_ms();
  slot->level = level;
  snprintf(slot->text, sizeof(slot->text), "%s", text ? text : "");
  g_log_count++;
  if (g_log_file) {
    /* One line, one timestamp, whatever the core's message contained. */
    fprintf(g_log_file, "%llu %s %s", (unsigned long long)slot->ms,
            level_name(level), slot->text);
    size_t n = strlen(slot->text);
    if (n && slot->text[n - 1] != '\n') fputc('\n', g_log_file);
    fflush(g_log_file);
  }
  SDL_UnlockMutex(g_log_lock);
}

/* Our own lines go to the same place as the runtime's. */
static void app_log(int level, const char *fmt, ...) {
  char buf[LOG_TEXT];
  va_list args;
  va_start(args, fmt);
  vsnprintf(buf, sizeof(buf), fmt, args);
  va_end(args);
  log_push(level, buf);
}

/* The runtime's hook: int level is enum retro_log_level (0 debug .. 3 error). */
static void runtime_log_cb(int level, const char *msg, void *user) {
  (void)user;
  log_push(level, msg);
}

/* ------------------------------------------------------------------ */
/* Run state shared by the main loop, the command handler and the overlay. */
typedef struct {
  char name[64];
  char value[256];
} cli_option;

static struct {
  const char *core_path;
  const char *content_path;
  const char *system_dir;
  const char *save_dir;
  const char *out_dir;
  int scale;
  bool headless;
  bool control_stdio;
  bool mute;
  uint64_t frame_limit;
  int ff;
  cli_option options[MAX_OPTIONS];
  int noptions;
  int log_pane;        /* log lines shown below the picture; 0 = none */
  const char *label;   /* status text for the pane header, e.g. a sweep step */
} g_cli;

static ezcore_session *g_session;
static ezcore_loop *g_loop;
static bool g_paused;
static int g_ff = 1;

static SDL_Window *g_window;
static SDL_Renderer *g_renderer;
static SDL_Texture *g_texture;
static unsigned g_tex_w, g_tex_h;
static unsigned g_frame_w, g_frame_h;   /* newest geometry seen, for the overlay */
static bool g_overlay_on = true;
static bool g_pane_on;          /* log pane below the picture (--log-pane) */
static const char *g_capture_path;   /* set while present_frame should read the window back */
static bool g_capture_ok;
static bool g_overlay_dirty = true;
static uint64_t g_last_presented;
static SDL_Gamepad *g_gamepad;
static uint32_t g_button_mask;   /* port 0 union, bit = RETRO_DEVICE_ID_JOYPAD_* */
static uint32_t g_keyboard_mask;
static uint32_t g_gamepad_mask;
/* One command mask per port: the control channel can drive all four, which is
 * what a four-player session or a multi-tap core needs. */
static uint32_t g_command_masks[4];
static bool g_quit;
static int g_exit_code;

static ezcore_loop_statistics g_stats;
static bool g_stats_valid;
static uint64_t g_loop_start_ms;

static struct { char name[80]; } g_shots[MAX_SHOTS];
static int g_shots_count;
static struct { char text[ERROR_TEXT]; } g_errors[MAX_ERRORS];
static int g_errors_count;

static char g_content_base[256];
static char g_content_sha1[13];
static char g_core_name[128];
static char g_core_version[64];

/* Command thread plumbing. */
static SDL_Thread *g_cmd_thread;
static SDL_Mutex *g_cmd_lock;
static char g_cmd_queue[CMD_QUEUE][CMD_TEXT];
static unsigned g_cmd_head, g_cmd_tail;
static bool g_cmd_eof;

static void record_error(const char *fmt, ...) {
  if (g_errors_count >= MAX_ERRORS) return;
  char buf[ERROR_TEXT];
  va_list args;
  va_start(args, fmt);
  vsnprintf(buf, sizeof(buf), fmt, args);
  va_end(args);
  /* Runtime error strings end in a newline; run.json wants the line, not it. */
  size_t n = strlen(buf);
  while (n && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) buf[--n] = '\0';
  snprintf(g_errors[g_errors_count].text, sizeof(g_errors[g_errors_count].text),
           "%s", buf);
  g_errors_count++;
  app_log(3, "ezview: %s", buf);
}

/* ------------------------------------------------------------------ */
/* JSON output. Replies are one object per line on stdout, nothing else ever
 * writes there, so a reader can split on newlines. */
static void json_string(FILE *o, const char *s) {
  fputc('"', o);
  for (; s && *s; s++) {
    unsigned char c = (unsigned char)*s;
    if (c == '"' || c == '\\') fprintf(o, "\\%c", c);
    else if (c == '\n') fputs("\\n", o);
    else if (c == '\r') fputs("\\r", o);
    else if (c == '\t') fputs("\\t", o);
    else if (c < 0x20) fprintf(o, "\\u%04x", (unsigned)c);
    else fputc((int)c, o);
  }
  fputc('"', o);
}

static void reply_begin(void) {
  fputs("{\"ok\":true", stdout);
}

static void reply_end(void) {
  fputs("}\n", stdout);
  fflush(stdout);
}

static void reply_error(const char *fmt, ...) {
  char buf[ERROR_TEXT];
  va_list args;
  va_start(args, fmt);
  vsnprintf(buf, sizeof(buf), fmt, args);
  va_end(args);
  fputs("{\"ok\":false,\"error\":", stdout);
  json_string(stdout, buf);
  fputs("}\n", stdout);
  fflush(stdout);
}

/* ------------------------------------------------------------------ */
/* SHA-1, for the content identity in run.json. Self-contained: the player has
 * no crypto library and needs only the first twelve hex digits. */
static uint32_t rol32(uint32_t v, unsigned n) { return (v << n) | (v >> (32 - n)); }

static void sha1_bytes(const unsigned char *data, size_t len, unsigned char out[20]) {
  uint32_t h[5] = {0x67452301u, 0xEFCDAB89u, 0x98BADCFEu, 0x10325476u,
                   0xC3D2E1F0u};
  uint64_t bits = (uint64_t)len * 8;
  size_t padded_len = ((len + 8) / 64 + 1) * 64;
  unsigned char *padded = (unsigned char *)calloc(1, padded_len);
  if (!padded) return;
  memcpy(padded, data, len);
  padded[len] = 0x80;
  for (unsigned i = 0; i < 8; i++)
    padded[padded_len - 1 - i] = (unsigned char)(bits >> (8u * i));

  for (size_t off = 0; off < padded_len; off += 64) {
    uint32_t w[80];
    for (unsigned i = 0; i < 16; i++)
      w[i] = ((uint32_t)padded[off + i * 4] << 24) |
             ((uint32_t)padded[off + i * 4 + 1] << 16) |
             ((uint32_t)padded[off + i * 4 + 2] << 8) |
             (uint32_t)padded[off + i * 4 + 3];
    for (unsigned i = 16; i < 80; i++)
      w[i] = rol32(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    uint32_t a = h[0], b = h[1], c = h[2], d = h[3], e = h[4];
    for (unsigned i = 0; i < 80; i++) {
      uint32_t f, k;
      if (i < 20) { f = (b & c) | ((~b) & d); k = 0x5A827999u; }
      else if (i < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1u; }
      else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDCu; }
      else { f = b ^ c ^ d; k = 0xCA62C1D6u; }
      uint32_t t = rol32(a, 5) + f + e + k + w[i];
      e = d; d = c; c = rol32(b, 30); b = a; a = t;
    }
    h[0] += a; h[1] += b; h[2] += c; h[3] += d; h[4] += e;
  }
  free(padded);
  for (unsigned i = 0; i < 5; i++) {
    out[i * 4] = (unsigned char)(h[i] >> 24);
    out[i * 4 + 1] = (unsigned char)(h[i] >> 16);
    out[i * 4 + 2] = (unsigned char)(h[i] >> 8);
    out[i * 4 + 3] = (unsigned char)h[i];
  }
}

static void path_basename(const char *path, char *out, size_t len) {
  const char *base = path ? path : "";
  for (const char *p = base; *p; p++)
    if (*p == '/' || *p == '\\') base = p + 1;
  snprintf(out, len, "%s", base);
}

/* ------------------------------------------------------------------ */
/* Content loading mirrors ezplay: a core that wants bytes gets them, and the
 * path goes along for cores that want a file instead. */
static void *read_content(const char *path, size_t *size_out, char *err, size_t err_len) {
  *size_out = 0;
  FILE *f = fopen(path, "rb");
  if (!f) {
    snprintf(err, err_len, "cannot open content '%s'", path);
    return NULL;
  }
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    snprintf(err, err_len, "cannot seek content '%s'", path);
    return NULL;
  }
  long size = ftell(f);
  if (size <= 0) {
    fclose(f);
    snprintf(err, err_len, "content '%s' is empty", path);
    return NULL;
  }
  rewind(f);
  void *data = malloc((size_t)size);
  if (!data) {
    fclose(f);
    snprintf(err, err_len, "out of memory reading content");
    return NULL;
  }
  if (fread(data, 1, (size_t)size, f) != (size_t)size) {
    free(data);
    fclose(f);
    snprintf(err, err_len, "short read of content '%s'", path);
    return NULL;
  }
  fclose(f);
  *size_out = (size_t)size;
  return data;
}

/* ------------------------------------------------------------------ */
/* Input mapping. One mask for port 0 is the single source of truth, so a
 * keyboard chord and a pad button cannot fight over the same bit. */

static const struct { const char *name; unsigned id; } g_button_names[] = {
  {"b", RETRO_DEVICE_ID_JOYPAD_B}, {"y", RETRO_DEVICE_ID_JOYPAD_Y},
  {"select", RETRO_DEVICE_ID_JOYPAD_SELECT}, {"start", RETRO_DEVICE_ID_JOYPAD_START},
  {"up", RETRO_DEVICE_ID_JOYPAD_UP}, {"down", RETRO_DEVICE_ID_JOYPAD_DOWN},
  {"left", RETRO_DEVICE_ID_JOYPAD_LEFT}, {"right", RETRO_DEVICE_ID_JOYPAD_RIGHT},
  {"a", RETRO_DEVICE_ID_JOYPAD_A}, {"x", RETRO_DEVICE_ID_JOYPAD_X},
  {"l", RETRO_DEVICE_ID_JOYPAD_L}, {"r", RETRO_DEVICE_ID_JOYPAD_R},
  {"l2", RETRO_DEVICE_ID_JOYPAD_L2}, {"r2", RETRO_DEVICE_ID_JOYPAD_R2},
  {"l3", RETRO_DEVICE_ID_JOYPAD_L3}, {"r3", RETRO_DEVICE_ID_JOYPAD_R3},
};

static bool button_from_name(const char *name, unsigned *id) {
  for (size_t i = 0; i < sizeof(g_button_names) / sizeof(g_button_names[0]); i++) {
    if (strcmp(name, g_button_names[i].name) == 0) {
      *id = g_button_names[i].id;
      return true;
    }
  }
  return false;
}

/* Each input source keeps its own mask, and the port mask is their union. A
 * key that is not held only clears the keyboard's bit, so it can never cancel
 * a button held through the control channel or a pad. */
static void sync_button_mask(void) {
  uint32_t want = g_keyboard_mask | g_gamepad_mask | g_command_masks[0];
  uint32_t changed = want ^ g_button_mask;
  g_button_mask = want;
  if (g_loop) {
    /* Port 0 is the keyboard/gamepad/command union; the other three ports are
     * driven by the control channel alone. Publishing every port each time is
     * cheap: the loop copies the atomics once per frame. */
    for (unsigned id = 0; id < 16 && changed; id++) {
      if (!(changed & (1u << id))) continue;
      ezcore_loop_set_button(g_loop, 0, id, (want & (1u << id)) != 0);
    }
    for (unsigned port = 1; port < 4; port++)
      for (unsigned id = 0; id < 16; id++)
        ezcore_loop_set_button(g_loop, port, id,
                               (g_command_masks[port] & (1u << id)) != 0);
  }
  if (changed) g_overlay_dirty = true;
}

/* Writes a bit into one source mask and republishes the union. The loop copies
 * its atomics into the session every frame, so this never runs per frame. */
static void set_source_bit(uint32_t *mask, unsigned id, bool down) {
  if (id >= 16) return;
  uint32_t bit = 1u << id;
  uint32_t next = down ? (*mask | bit) : (*mask & ~bit);
  if (next == *mask) return;
  *mask = next;
  sync_button_mask();
}

static void set_button_bit(unsigned id, bool down) {
  set_source_bit(&g_keyboard_mask, id, down);
}

static void press_port(unsigned port, unsigned id, bool down) {
  if (port >= 4) return;
  set_source_bit(&g_command_masks[port], id, down);
}

/* Keyboard: arrows are the d-pad, Z/X/A/S the face buttons, Q/W the shoulders,
 * Enter and RShift the menu pair. */
static void update_keyboard(void) {
  if (!g_window) return; /* headless: no window, so no keyboard state to read */
  static const struct { SDL_Scancode sc; unsigned id; } map[] = {
    {SDL_SCANCODE_UP, RETRO_DEVICE_ID_JOYPAD_UP},
    {SDL_SCANCODE_DOWN, RETRO_DEVICE_ID_JOYPAD_DOWN},
    {SDL_SCANCODE_LEFT, RETRO_DEVICE_ID_JOYPAD_LEFT},
    {SDL_SCANCODE_RIGHT, RETRO_DEVICE_ID_JOYPAD_RIGHT},
    {SDL_SCANCODE_Z, RETRO_DEVICE_ID_JOYPAD_B},
    {SDL_SCANCODE_X, RETRO_DEVICE_ID_JOYPAD_A},
    {SDL_SCANCODE_A, RETRO_DEVICE_ID_JOYPAD_Y},
    {SDL_SCANCODE_S, RETRO_DEVICE_ID_JOYPAD_X},
    {SDL_SCANCODE_Q, RETRO_DEVICE_ID_JOYPAD_L},
    {SDL_SCANCODE_W, RETRO_DEVICE_ID_JOYPAD_R},
    {SDL_SCANCODE_RETURN, RETRO_DEVICE_ID_JOYPAD_START},
    {SDL_SCANCODE_RSHIFT, RETRO_DEVICE_ID_JOYPAD_SELECT},
  };
  const bool *keys = SDL_GetKeyboardState(NULL);
  if (!keys) return;
  for (size_t i = 0; i < sizeof(map) / sizeof(map[0]); i++)
    set_button_bit(map[i].id, keys[map[i].sc]);
}

static void update_gamepad(void) {
  if (!g_gamepad) return;
  static const struct { SDL_GamepadButton b; unsigned id; } map[] = {
    {SDL_GAMEPAD_BUTTON_SOUTH, RETRO_DEVICE_ID_JOYPAD_B},
    {SDL_GAMEPAD_BUTTON_EAST, RETRO_DEVICE_ID_JOYPAD_A},
    {SDL_GAMEPAD_BUTTON_WEST, RETRO_DEVICE_ID_JOYPAD_Y},
    {SDL_GAMEPAD_BUTTON_NORTH, RETRO_DEVICE_ID_JOYPAD_X},
    {SDL_GAMEPAD_BUTTON_LEFT_SHOULDER, RETRO_DEVICE_ID_JOYPAD_L},
    {SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER, RETRO_DEVICE_ID_JOYPAD_R},
    {SDL_GAMEPAD_BUTTON_BACK, RETRO_DEVICE_ID_JOYPAD_SELECT},
    {SDL_GAMEPAD_BUTTON_START, RETRO_DEVICE_ID_JOYPAD_START},
    {SDL_GAMEPAD_BUTTON_DPAD_UP, RETRO_DEVICE_ID_JOYPAD_UP},
    {SDL_GAMEPAD_BUTTON_DPAD_DOWN, RETRO_DEVICE_ID_JOYPAD_DOWN},
    {SDL_GAMEPAD_BUTTON_DPAD_LEFT, RETRO_DEVICE_ID_JOYPAD_LEFT},
    {SDL_GAMEPAD_BUTTON_DPAD_RIGHT, RETRO_DEVICE_ID_JOYPAD_RIGHT},
    {SDL_GAMEPAD_BUTTON_LEFT_STICK, RETRO_DEVICE_ID_JOYPAD_L3},
    {SDL_GAMEPAD_BUTTON_RIGHT_STICK, RETRO_DEVICE_ID_JOYPAD_R3},
  };
  for (size_t i = 0; i < sizeof(map) / sizeof(map[0]); i++)
    set_source_bit(&g_gamepad_mask, map[i].id,
                   SDL_GetGamepadButton(g_gamepad, map[i].b));

  /* Triggers are analog on a pad but digital buttons to libretro. */
  set_source_bit(&g_gamepad_mask, RETRO_DEVICE_ID_JOYPAD_L2,
                 SDL_GetGamepadAxis(g_gamepad, SDL_GAMEPAD_AXIS_LEFT_TRIGGER) > 16384);
  set_source_bit(&g_gamepad_mask, RETRO_DEVICE_ID_JOYPAD_R2,
                 SDL_GetGamepadAxis(g_gamepad, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER) > 16384);

  /* Both sticks reach the core as RETRO_DEVICE_ANALOG, in libretro's -32768..
   * 32767 range, which is also SDL's. */
  if (g_loop) {
    ezcore_loop_set_analog(g_loop, 0, 0, 0,
                           SDL_GetGamepadAxis(g_gamepad, SDL_GAMEPAD_AXIS_LEFTX));
    ezcore_loop_set_analog(g_loop, 0, 0, 1,
                           SDL_GetGamepadAxis(g_gamepad, SDL_GAMEPAD_AXIS_LEFTY));
    ezcore_loop_set_analog(g_loop, 0, 1, 0,
                           SDL_GetGamepadAxis(g_gamepad, SDL_GAMEPAD_AXIS_RIGHTX));
    ezcore_loop_set_analog(g_loop, 0, 1, 1,
                           SDL_GetGamepadAxis(g_gamepad, SDL_GAMEPAD_AXIS_RIGHTY));
  }
}

static void open_first_gamepad(void) {
  int count = 0;
  SDL_JoystickID *ids = SDL_GetGamepads(&count);
  if (!ids) return;
  for (int i = 0; i < count && !g_gamepad; i++) {
    if (SDL_IsGamepad(ids[i])) g_gamepad = SDL_OpenGamepad(ids[i]);
  }
  SDL_free(ids);
  if (g_gamepad)
    app_log(1, "ezview: gamepad '%s' opened", SDL_GetGamepadName(g_gamepad));
}

/* ------------------------------------------------------------------ */
/* Presentation: newest frame into a streaming XRGB8888 texture, letterboxed
 * and integer-scaled, with the debug overlay drawn on top. */
static void refresh_stats(void) {
  if (!g_loop) return;
  ezcore_loop_statistics st;
  if (ezcore_loop_stats(g_loop, &st)) {
    g_stats = st;
    g_stats_valid = true;
  }
}

static void ensure_texture(unsigned w, unsigned h) {
  if (!g_renderer) return;
  g_frame_w = w;
  g_frame_h = h;
  if (g_texture && g_tex_w == w && g_tex_h == h) return;
  if (g_texture) SDL_DestroyTexture(g_texture);
  g_texture = SDL_CreateTexture(g_renderer, SDL_PIXELFORMAT_XRGB8888,
                                SDL_TEXTUREACCESS_STREAMING, (int)w, (int)h);
  if (!g_texture) {
    record_error("renderer texture: %s", SDL_GetError());
    g_tex_w = g_tex_h = 0;
    return;
  }
  SDL_SetTextureScaleMode(g_texture, SDL_SCALEMODE_NEAREST);
  SDL_SetTextureBlendMode(g_texture, SDL_BLENDMODE_NONE);
  g_tex_w = w;
  g_tex_h = h;
}

static const char *pressed_buttons_text(char *out, size_t len) {
  out[0] = '\0';
  bool any = false;
  for (size_t i = 0; i < sizeof(g_button_names) / sizeof(g_button_names[0]); i++) {
    if (!(g_button_mask & (1u << g_button_names[i].id))) continue;
    size_t used = strlen(out);
    snprintf(out + used, len - used, "%s%s", any ? "+" : "", g_button_names[i].name);
    any = true;
  }
  if (!any) snprintf(out, len, "none");
  return out;
}

static void draw_overlay(void) {
  if (!g_renderer || !g_overlay_on) return;
  char line[7][160];
  int lines = 0;

  const char *core = g_core_name[0] ? g_core_name : (g_session ? ezcore_core_name(g_session) : "?");
  const char *version = g_core_version[0] ? g_core_version : "?";
  snprintf(line[lines++], sizeof(line[0]), "%s %s", core ? core : "?",
           version ? version : "?");

  unsigned fw = g_frame_w, fh = g_frame_h;
  double fps = 0.0;
  if (g_stats_valid && g_loop_start_ms && now_ms() > g_loop_start_ms)
    fps = (double)g_stats.frames_run * 1000.0 / (double)(now_ms() - g_loop_start_ms);

  snprintf(line[lines++], sizeof(line[0]), "%s  %ux%u", g_content_base, fw, fh);
  snprintf(line[lines++], sizeof(line[0]), "fps %.1f  frames %llu", fps,
           (unsigned long long)(g_stats_valid ? g_stats.frames_run : 0));
  snprintf(line[lines++], sizeof(line[0]),
           "p50 %.2f p99 %.2f max %.2f ms",
           g_stats_valid ? g_stats.frame_p50_ms : 0.0,
           g_stats_valid ? g_stats.frame_p99_ms : 0.0,
           g_stats_valid ? g_stats.frame_max_ms : 0.0);
  snprintf(line[lines++], sizeof(line[0]), "dropped %llu  underruns %llu  ff x%d%s",
           (unsigned long long)(g_stats_valid ? g_stats.dropped_frames : 0),
           (unsigned long long)(g_stats_valid ? g_stats.audio_underruns : 0),
           g_ff, g_paused ? "  PAUSED" : "");
  {
    char pressed[160];
    snprintf(line[lines++], sizeof(line[0]), "buttons %s",
             pressed_buttons_text(pressed, sizeof(pressed)));
  }

  /* Last log lines, newest last, so the newest is the one nearest the picture. */
  char logs[OVERLAY_LOG_LINES][LOG_TEXT];
  unsigned n = 0;
  if (g_log_lock && !g_pane_on) {
    SDL_LockMutex(g_log_lock);
    unsigned have = g_log_count < LOG_RING ? g_log_count : LOG_RING;
    n = have < OVERLAY_LOG_LINES ? have : OVERLAY_LOG_LINES;
    for (unsigned i = 0; i < n; i++) {
      const log_entry *e =
          &g_log_ring[(g_log_count - n + i) % (g_log_count ? LOG_RING : 1)];
      snprintf(logs[i], sizeof(logs[i]), "%s", e->text);
    }
    SDL_UnlockMutex(g_log_lock);
  }

  int dw = 0, dh = 0;
  SDL_GetRenderOutputSize(g_renderer, &dw, &dh);
  int width = (int)(14 + 8 * 78);
  if (width > dw - 8) width = dw - 8;
  int height = 12 + (lines + (int)n) * 10;
  if (height > dh - 8) height = dh - 8;

  SDL_SetRenderDrawBlendMode(g_renderer, SDL_BLENDMODE_BLEND);
  SDL_SetRenderDrawColor(g_renderer, 0, 0, 0, 190);
  SDL_FRect bg = {4.0f, 4.0f, (float)width, (float)height};
  SDL_RenderFillRect(g_renderer, &bg);
  SDL_SetRenderDrawColor(g_renderer, 255, 255, 255, 255);

  float y = 8.0f;
  for (int i = 0; i < lines; i++) {
    SDL_RenderDebugText(g_renderer, 8.0f, y, line[i]);
    y += 10.0f;
  }
  for (unsigned i = 0; i < n && y < (float)(4 + height - 10); i++) {
    char trimmed[LOG_TEXT];
    snprintf(trimmed, sizeof(trimmed), "%.78s", logs[i]);
    SDL_RenderDebugText(g_renderer, 8.0f, y, trimmed);
    y += 10.0f;
  }
}

/* The log pane: a strip below the picture with a status line and the newest
 * log lines, coloured by level, so a run can be watched and read at once. */
static int pane_height(void) {
  return g_pane_on ? 8 + (g_cli.log_pane + 1) * PANE_LINE_H : 0;
}

static void draw_pane(int top, int dw, int dh) {
  if (!g_pane_on || top >= dh) return;
  SDL_SetRenderDrawBlendMode(g_renderer, SDL_BLENDMODE_NONE);
  SDL_SetRenderDrawColor(g_renderer, 16, 18, 24, 255);
  SDL_FRect bg = {0.0f, (float)top, (float)dw, (float)(dh - top)};
  SDL_RenderFillRect(g_renderer, &bg);
  SDL_SetRenderDrawColor(g_renderer, 70, 76, 92, 255);
  SDL_RenderLine(g_renderer, 0.0f, (float)top, (float)dw, (float)top);

  int cols = (dw - 16) / 8;
  if (cols < 8) return;
  if (cols > LOG_TEXT - 1) cols = LOG_TEXT - 1;

  double fps = 0.0;
  if (g_stats_valid && g_loop_start_ms && now_ms() > g_loop_start_ms)
    fps = (double)g_stats.frames_run * 1000.0 / (double)(now_ms() - g_loop_start_ms);
  char status[LOG_TEXT];
  snprintf(status, sizeof(status), "%s | %s | %ux%u | fps %.1f | frames %llu | errors %d%s",
           g_cli.label && g_cli.label[0] ? g_cli.label
                                         : (g_core_name[0] ? g_core_name : "core"),
           g_content_base, g_frame_w, g_frame_h, fps,
           (unsigned long long)(g_stats_valid ? g_stats.frames_run : 0), g_errors_count,
           g_paused ? " | PAUSED" : "");
  status[cols] = '\0';
  float y = (float)top + 4.0f;
  SDL_SetRenderDrawColor(g_renderer, 140, 200, 255, 255);
  SDL_RenderDebugText(g_renderer, 8.0f, y, status);
  y += (float)PANE_LINE_H;

  int want = g_cli.log_pane;
  if (want > PANE_LOG_LINES * 4) want = PANE_LOG_LINES * 4;
  log_entry copy[PANE_LOG_LINES * 4];
  unsigned n = 0;
  if (g_log_lock) {
    SDL_LockMutex(g_log_lock);
    unsigned have = g_log_count < LOG_RING ? g_log_count : LOG_RING;
    n = have < (unsigned)want ? have : (unsigned)want;
    for (unsigned i = 0; i < n; i++)
      copy[i] = g_log_ring[(g_log_count - n + i) % LOG_RING];
    SDL_UnlockMutex(g_log_lock);
  }
  for (unsigned i = 0; i < n && y < (float)(dh - PANE_LINE_H + 2); i++) {
    char text[LOG_TEXT];
    snprintf(text, sizeof(text), "%6llu %-5s %s", (unsigned long long)copy[i].ms,
             level_name(copy[i].level), copy[i].text);
    size_t len = strlen(text);
    while (len && (text[len - 1] == '\n' || text[len - 1] == '\r')) text[--len] = '\0';
    text[cols] = '\0';
    switch (copy[i].level) {
      case 3: SDL_SetRenderDrawColor(g_renderer, 255, 110, 110, 255); break;
      case 2: SDL_SetRenderDrawColor(g_renderer, 255, 210, 100, 255); break;
      case 0: SDL_SetRenderDrawColor(g_renderer, 150, 150, 160, 255); break;
      default: SDL_SetRenderDrawColor(g_renderer, 225, 225, 230, 255); break;
    }
    SDL_RenderDebugText(g_renderer, 8.0f, y, text);
    y += (float)PANE_LINE_H;
  }
}

static void present_frame(void) {
  if (!g_renderer || !g_texture) return;
  unsigned w = 0, h = 0;
  const uint32_t *pixels = ezcore_loop_frame(g_loop, &w, &h);
  if (pixels) {
    ensure_texture(w, h);
    if (g_texture && g_tex_w == w && g_tex_h == h)
      SDL_UpdateTexture(g_texture, NULL, pixels, (int)(w * 4));
    ezcore_loop_frame_release(g_loop);
  }
  if (!g_texture) return;

  int dw = 0, dh = 0;
  SDL_GetRenderOutputSize(g_renderer, &dw, &dh);
  SDL_SetRenderDrawColor(g_renderer, 0, 0, 0, 255);
  SDL_RenderClear(g_renderer);
  int full_h = dh;
  dh -= pane_height();   /* the picture fills what the log pane leaves */
  if (dh < 1) dh = 1;

  /* Integer scale when the window allows one, aspect-fit otherwise. */
  int scale = dw / (int)g_tex_w;
  if (dh / (int)g_tex_h < scale) scale = dh / (int)g_tex_h;
  SDL_FRect dst;
  if (scale >= 1) {
    dst.w = (float)((int)g_tex_w * scale);
    dst.h = (float)((int)g_tex_h * scale);
  } else {
    float sx = (float)dw / (float)g_tex_w, sy = (float)dh / (float)g_tex_h;
    float s = sx < sy ? sx : sy;
    dst.w = (float)g_tex_w * s;
    dst.h = (float)g_tex_h * s;
  }
  dst.x = ((float)dw - dst.w) * 0.5f;
  dst.y = ((float)dh - dst.h) * 0.5f;
  /* A core that asked for rotation (a vertical arcade game) is drawn turned,
   * counter-clockwise in the libretro sense. SDL_RenderTexture has no rotation
   * of its own, so the destination is turned around its centre and its width
   * and height swapped for a quarter turn. */
  unsigned rotation = g_session ? ezcore_rotation(g_session) : 0u;
  if (rotation) {
    SDL_FPoint centre = {dst.x + dst.w * 0.5f, dst.y + dst.h * 0.5f};
    if (rotation % 2 == 1) {
      float w = dst.w;
      dst.w = dst.h;
      dst.h = w;
    }
    SDL_RenderTextureRotated(g_renderer, g_texture, NULL, &dst,
                             -(double)(rotation * 90), &centre,
                             SDL_FLIP_NONE);
  } else {
    SDL_RenderTexture(g_renderer, g_texture, NULL, &dst);
  }

  if (g_overlay_dirty) {
    g_overlay_dirty = false;
  }
  draw_overlay();
  draw_pane(dh, dw, full_h);
  if (g_capture_path) {
    /* The whole debug window as a person sees it: picture, overlay and pane. */
    SDL_Surface *shot = SDL_RenderReadPixels(g_renderer, NULL);
    SDL_Surface *rgba = shot ? SDL_ConvertSurface(shot, SDL_PIXELFORMAT_RGBA32) : NULL;
    g_capture_ok = false;
    if (rgba && SDL_LockSurface(rgba)) {
      unsigned char *packed = (unsigned char *)malloc((size_t)rgba->w * rgba->h * 4);
      if (packed) {
        for (int y = 0; y < rgba->h; y++)
          memcpy(packed + (size_t)y * rgba->w * 4,
                 (const unsigned char *)rgba->pixels + (size_t)y * rgba->pitch,
                 (size_t)rgba->w * 4);
        g_capture_ok = ezview_png_write_rgba(g_capture_path, packed,
                                             (unsigned)rgba->w, (unsigned)rgba->h);
        free(packed);
      }
      SDL_UnlockSurface(rgba);
    }
    if (rgba) SDL_DestroySurface(rgba);
    if (shot) SDL_DestroySurface(shot);
    g_capture_path = NULL;
  }
  SDL_RenderPresent(g_renderer);
}

/* ------------------------------------------------------------------ */
/* Waiting for the loop to advance. Commands are synchronous, so this blocks
 * the caller, but it keeps pumping window events and presentations, or a
 * dragged window would freeze for the whole wait. */
static bool wait_frames(uint64_t target, uint32_t timeout_ms, uint64_t *now_frames) {
  uint64_t start = now_ms();
  uint64_t last_present = 0;
  for (;;) {
    refresh_stats();
    if (g_stats_valid) {
      if (now_frames) *now_frames = g_stats.frames_run;
      if (g_stats.frames_run >= target) return true;
    }
    if (g_quit) return false;
    if (now_ms() - start >= timeout_ms) return false;
    if (g_window) {
      SDL_Event ev;
      while (SDL_PollEvent(&ev)) {
        /* Shortcuts are handled in pump_events; during a wait only the close
         * request and Escape matter, because the caller is mid-command. */
        if (ev.type == SDL_EVENT_QUIT) g_quit = true;
      }
      if (now_ms() - last_present >= 16) {
        last_present = now_ms();
        present_frame();
      }
    }
    nap_ms(1);
  }
}

/* ------------------------------------------------------------------ */
/* Screenshots and save states. */
static bool valid_shot_name(const char *name) {
  if (!name || !name[0]) return false;
  for (const char *p = name; *p; p++)
    if (*p == '/' || *p == '\\' || *p == ':') return false;
  if (strstr(name, "..")) return false;
  return true;
}

static bool take_screenshot(const char *name, char *path_out, size_t path_len,
                            unsigned *w_out, unsigned *h_out, char *err,
                            size_t err_len) {
  if (!valid_shot_name(name)) {
    snprintf(err, err_len, "invalid screenshot name '%s'", name ? name : "");
    return false;
  }
  char file[96];
  size_t n = strlen(name);
  if (n >= 4 && strcmp(name + n - 4, ".png") == 0)
    snprintf(file, sizeof(file), "%s", name);
  else
    snprintf(file, sizeof(file), "%s.png", name);
  snprintf(path_out, path_len, "%s/%s", g_cli.out_dir, file);

  /* A pinned slot cannot be replaced, so retire any read attempt at once and
   * retry briefly: a producer at fast-forward can hold all three slots. */
  unsigned w = 0, h = 0;
  const uint32_t *px = NULL;
  for (unsigned attempt = 0; attempt < 200 && !px; attempt++) {
    px = ezcore_loop_frame(g_loop, &w, &h);
    if (!px) nap_ms(1);
  }
  if (!px) {
    snprintf(err, err_len, "no frame to capture");
    return false;
  }
  unsigned char *rgba = (unsigned char *)malloc((size_t)w * h * 4);
  if (!rgba) {
    ezcore_loop_frame_release(g_loop);
    snprintf(err, err_len, "out of memory for the capture");
    return false;
  }
  for (size_t i = 0; i < (size_t)w * h; i++) {
    uint32_t p = px[i];
    rgba[i * 4] = (unsigned char)(p >> 16);
    rgba[i * 4 + 1] = (unsigned char)(p >> 8);
    rgba[i * 4 + 2] = (unsigned char)p;
    rgba[i * 4 + 3] = 255;
  }
  ezcore_loop_frame_release(g_loop);

  bool ok = ezview_png_write_rgba(path_out, rgba, w, h);
  free(rgba);
  if (!ok) {
    snprintf(err, err_len, "could not write '%s'", path_out);
    return false;
  }
  if (w_out) *w_out = w;
  if (h_out) *h_out = h;
  if (g_shots_count < MAX_SHOTS)
    snprintf(g_shots[g_shots_count++].name, sizeof(g_shots[0].name), "%s", file);
  app_log(1, "ezview: wrote %s (%ux%u)", path_out, w, h);
  return true;
}

static void slot_path(int slot, char *out, size_t len) {
  snprintf(out, len, "%s/slot%d.state", g_cli.out_dir, slot);
}

/* retro_serialize_size belongs to the emulation thread, so ask while the loop
 * is held still and hand the user's pause state back afterwards. The save
 * itself is a loop control and runs between frames. */
static size_t session_state_size(void) {
  if (!g_loop) return ezcore_serialize_size(g_session);
  bool paused_here = false;
  if (!g_paused) {
    bool applied = false;
    uint64_t token = ezcore_loop_control_pause(g_loop, true);
    if (token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) &&
        applied) {
      g_paused = true;
      paused_here = true;
    }
  }
  size_t size = ezcore_serialize_size(g_session);
  if (paused_here) {
    bool applied = false;
    uint64_t token = ezcore_loop_control_pause(g_loop, false);
    if (token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) &&
        applied) {
      g_paused = false;
      g_overlay_dirty = true;
    }
  }
  return size;
}

static bool save_slot(int slot, size_t *bytes_out, char *err, size_t err_len) {
  size_t size = session_state_size();
  if (size == 0) {
    snprintf(err, err_len, "core has no save states");
    return false;
  }
  void *buf = malloc(size);
  if (!buf) {
    snprintf(err, err_len, "out of memory for a %zu-byte state", size);
    return false;
  }
  bool applied = false;
  uint64_t token = ezcore_loop_control_save(g_loop, buf, size);
  bool ok = token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) && applied;
  if (!ok) {
    free(buf);
    snprintf(err, err_len, "the core refused the state save");
    return false;
  }
  char path[512];
  slot_path(slot, path, sizeof(path));
  FILE *f = fopen(path, "wb");
  if (!f) {
    free(buf);
    snprintf(err, err_len, "cannot write '%s'", path);
    return false;
  }
  bool written = fwrite(buf, 1, size, f) == size;
  if (fclose(f) != 0) written = false;
  free(buf);
  if (!written) {
    snprintf(err, err_len, "short write of '%s'", path);
    return false;
  }
  if (bytes_out) *bytes_out = size;
  app_log(1, "ezview: saved slot %d (%zu bytes)", slot, size);
  return true;
}

static bool load_slot(int slot, size_t *bytes_out, char *err, size_t err_len) {
  char path[512];
  slot_path(slot, path, sizeof(path));
  FILE *f = fopen(path, "rb");
  if (!f) {
    snprintf(err, err_len, "no saved state in slot %d", slot);
    return false;
  }
  if (fseek(f, 0, SEEK_END) != 0) {
    fclose(f);
    snprintf(err, err_len, "cannot read '%s'", path);
    return false;
  }
  long size = ftell(f);
  rewind(f);
  if (size <= 0) {
    fclose(f);
    snprintf(err, err_len, "'%s' is empty", path);
    return false;
  }
  void *buf = malloc((size_t)size);
  if (!buf) {
    fclose(f);
    snprintf(err, err_len, "out of memory for the state");
    return false;
  }
  bool read_ok = fread(buf, 1, (size_t)size, f) == (size_t)size;
  fclose(f);
  if (!read_ok) {
    free(buf);
    snprintf(err, err_len, "short read of '%s'", path);
    return false;
  }
  bool applied = false;
  uint64_t token = ezcore_loop_control_load(g_loop, buf, (size_t)size);
  bool ok = token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) && applied;
  free(buf);
  if (!ok) {
    snprintf(err, err_len, "the core refused the state load");
    return false;
  }
  if (bytes_out) *bytes_out = (size_t)size;
  app_log(1, "ezview: loaded slot %d (%ld bytes)", slot, size);
  return true;
}

/* ------------------------------------------------------------------ */
/* run.json: always written, whatever the exit path, so a failed run still
 * leaves an explanation next to the screenshots. */
static void write_run_json(int exit_code) {
  char path[600];
  snprintf(path, sizeof(path), "%s/run.json", g_cli.out_dir);
  FILE *f = fopen(path, "wb");
  if (!f) {
    record_error("cannot write '%s'", path);
    return;
  }
  uint64_t frames = g_stats_valid ? g_stats.frames_run : 0;
  double fps_mean = 0.0;
  if (g_loop_start_ms && now_ms() > g_loop_start_ms && frames)
    fps_mean = (double)frames * 1000.0 / (double)(now_ms() - g_loop_start_ms);

  fprintf(f, "{\n  \"core\": ");
  json_string(f, g_core_name[0] ? g_core_name
                                : (g_session ? ezcore_core_name(g_session)
                                             : g_cli.core_path));
  fprintf(f, ",\n  \"content\": ");
  json_string(f, g_content_base);
  fprintf(f, ",\n  \"sha1\": ");
  json_string(f, g_content_sha1);
  fprintf(f, ",\n  \"frames\": %llu", (unsigned long long)frames);
  fprintf(f, ",\n  \"fps_mean\": %.3f", fps_mean);
  fprintf(f, ",\n  \"p99_ms\": %.3f", g_stats_valid ? g_stats.frame_p99_ms : 0.0);
  fprintf(f, ",\n  \"underruns\": %llu",
          (unsigned long long)(g_stats_valid ? g_stats.audio_underruns : 0));
  fprintf(f, ",\n  \"dropped\": %llu",
          (unsigned long long)(g_stats_valid ? g_stats.dropped_frames : 0));
  fprintf(f, ",\n  \"screenshots\": [");
  for (int i = 0; i < g_shots_count; i++) {
    fprintf(f, "%s", i ? ", " : "");
    json_string(f, g_shots[i].name);
  }
  fprintf(f, "],\n  \"errors\": [");
  for (int i = 0; i < g_errors_count; i++) {
    fprintf(f, "%s", i ? ", " : "");
    json_string(f, g_errors[i].text);
  }
  fprintf(f, "],\n  \"exit_code\": %d\n}\n", exit_code);
  fclose(f);
  app_log(1, "ezview: wrote %s", path);
}

/* ------------------------------------------------------------------ */
/* Control channel. The reader thread only queues whole lines; every command
 * is executed on the main thread, where the frame boundary is observable through
 * the loop statistics. */
static int stdin_thread(void *arg) {
  (void)arg;
  char line[CMD_TEXT];
  while (fgets(line, sizeof(line), stdin)) {
    SDL_LockMutex(g_cmd_lock);
    unsigned next = (g_cmd_head + 1) % CMD_QUEUE;
    bool room = next != g_cmd_tail;
    if (room) {
      snprintf(g_cmd_queue[g_cmd_head], CMD_TEXT, "%s", line);
      g_cmd_head = next;
    }
    SDL_UnlockMutex(g_cmd_lock);
    if (!room) app_log(2, "ezview: command queue full, dropped a line");
  }
  SDL_LockMutex(g_cmd_lock);
  g_cmd_eof = true;
  SDL_UnlockMutex(g_cmd_lock);
  return 0;
}

static int tokenize(char *line, char *tokens[], int max) {
  int n = 0;
  char *p = line;
  while (*p && n < max) {
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (!*p) break;
    tokens[n++] = p;
    while (*p && *p != ' ' && *p != '\t' && *p != '\r' && *p != '\n') p++;
    if (*p) *p++ = '\0';
  }
  return n;
}

/* The remainder of the line after the first `skip` tokens, trimmed. Used where
 * a value may contain spaces (a cheat code, an option value). */
static char *rest_after(char *s, int skip) {
  int seen = 0;
  bool in_token = false;
  for (char *p = s; *p; p++) {
    bool sep = (*p == ' ' || *p == '\t');
    if (!sep && !in_token) {
      if (seen == skip) return p;
      seen++;
      in_token = true;
    } else if (sep && in_token) {
      in_token = false;
    }
  }
  return s + strlen(s);
}

static bool parse_u64(const char *s, uint64_t *out) {
  if (!s || !*s) return false;
  char *end = NULL;
  unsigned long long v = strtoull(s, &end, 10);
  if (!end || *end) return false;
  *out = (uint64_t)v;
  return true;
}

static bool parse_i32(const char *s, int32_t *out) {
  if (!s || !*s) return false;
  char *end = NULL;
  long v = strtol(s, &end, 10);
  if (!end || *end) return false;
  *out = (int32_t)v;
  return true;
}

static void handle_stats_command(void) {
  refresh_stats();
  reply_begin();
  printf(",\"frames\":%llu", (unsigned long long)g_stats.frames_run);
  printf(",\"dropped\":%llu", (unsigned long long)g_stats.dropped_frames);
  printf(",\"control_applied\":%llu", (unsigned long long)g_stats.control_applied);
  printf(",\"control_pending\":%llu", (unsigned long long)g_stats.control_pending);
  printf(",\"audio_underruns\":%llu", (unsigned long long)g_stats.audio_underruns);
  printf(",\"frame_last_ms\":%.4f", g_stats.frame_last_ms);
  printf(",\"frame_mean_ms\":%.4f", g_stats.frame_mean_ms);
  printf(",\"frame_p50_ms\":%.4f", g_stats.frame_p50_ms);
  printf(",\"frame_p95_ms\":%.4f", g_stats.frame_p95_ms);
  printf(",\"frame_p99_ms\":%.4f", g_stats.frame_p99_ms);
  printf(",\"frame_max_ms\":%.4f", g_stats.frame_max_ms);
  printf(",\"histogram_len\":%zu", g_stats.histogram_len);
  printf(",\"paused\":%s", g_paused ? "true" : "false");
  printf(",\"ff\":%d", g_ff);
  reply_end();
}

/* Trailing whitespace, the line's newline included, never belongs to a value. */
static void trim_trailing(char *s) {
  size_t n = strlen(s);
  while (n && (s[n - 1] == '\n' || s[n - 1] == '\r' || s[n - 1] == ' ' ||
               s[n - 1] == '\t'))
    s[--n] = '\0';
}

/* Every command writes exactly one reply line on stdout. */
static void handle_command(char *line) {
  /* Two copies: tokenizing writes NUL over the separators, so the untouched
   * one is what `rest_after` reads for values that may contain spaces. */
  char work[CMD_TEXT];
  char scan[CMD_TEXT];
  snprintf(work, sizeof(work), "%s", line);
  snprintf(scan, sizeof(scan), "%s", line);
  trim_trailing(work);
  char *tokens[MAX_TOKENS];
  int n = tokenize(scan, tokens, MAX_TOKENS);
  if (n == 0) return;   /* a blank line is not a command */

  const char *cmd = tokens[0];

  if (strcmp(cmd, "quit") == 0) {
    reply_begin();
    reply_end();
    g_quit = true;
    return;
  }

  if (strcmp(cmd, "press") == 0 || strcmp(cmd, "hold") == 0) {
    unsigned id = 0;
    if (n < 2 || !button_from_name(tokens[1], &id)) {
      reply_error("unknown button '%s'", n < 2 ? "" : tokens[1]);
      return;
    }
    uint64_t frames = 6;
    if (n >= 3 && !parse_u64(tokens[2], &frames)) {
      reply_error("frames must be a number");
      return;
    }
    if (frames == 0) frames = 1;
    /* Optional fourth word: the player the button is for, 1 to 4. A four-pad
     * session needs it; without it the command drives player one, as before. */
    uint64_t port_num = 1;
    if (n >= 4 && (!parse_u64(tokens[3], &port_num) || port_num < 1 || port_num > 4)) {
      reply_error("port must be 1 to 4");
      return;
    }
    const unsigned port = (unsigned)(port_num - 1);
    uint64_t base = 0, reached = 0;
    refresh_stats();
    base = g_stats_valid ? g_stats.frames_run : 0;
    press_port(port, id, true);
    bool ok = wait_frames(base + frames, 5000, &reached);
    /* `press` is a tap; `hold` leaves the button down until `release`. */
    if (strcmp(cmd, "press") == 0) press_port(port, id, false);
    if (!ok && !g_quit) {
      reply_error("the loop did not advance %llu frames in time",
                  (unsigned long long)frames);
      return;
    }
    reply_begin();
    printf(",\"button\":");
    json_string(stdout, g_button_names[id < 16 ? id : 0].name);
    printf(",\"frames\":%llu,\"held\":%s,\"port\":%u",
           (unsigned long long)frames,
           strcmp(cmd, "hold") == 0 ? "true" : "false", port + 1);
    reply_end();
    return;
  }

  if (strcmp(cmd, "release") == 0) {
    unsigned id = 0;
    if (n < 2 || !button_from_name(tokens[1], &id)) {
      reply_error("unknown button '%s'", n < 2 ? "" : tokens[1]);
      return;
    }
    /* An optional port, matching press/hold: a button released on the wrong
     * player would stay held forever. */
    uint64_t port_num = 1;
    if (n >= 3 && (!parse_u64(tokens[2], &port_num) || port_num < 1 || port_num > 4)) {
      reply_error("port must be 1 to 4");
      return;
    }
    press_port((unsigned)(port_num - 1), id, false);
    reply_begin();
    printf(",\"button\":");
    json_string(stdout, g_button_names[id < 16 ? id : 0].name);
    reply_end();
    return;
  }

  if (strcmp(cmd, "axis") == 0) {
    const char *stick_name = n >= 2 ? tokens[1] : "";
    unsigned stick = 0;
    if (strcmp(stick_name, "left") == 0) stick = 0;
    else if (strcmp(stick_name, "right") == 0) stick = 1;
    else {
      reply_error("stick must be left or right");
      return;
    }
    int32_t x = 0, y = 0;
    if (n < 4 || !parse_i32(tokens[2], &x) || !parse_i32(tokens[3], &y)) {
      reply_error("axis takes two numbers, -32768..32767");
      return;
    }
    if (x > 32767) x = 32767;
    if (x < -32768) x = -32768;
    if (y > 32767) y = 32767;
    if (y < -32768) y = -32768;
    if (g_loop) {
      ezcore_loop_set_analog(g_loop, 0, stick, 0, (int16_t)x);
      ezcore_loop_set_analog(g_loop, 0, stick, 1, (int16_t)y);
    }
    reply_begin();
    printf(",\"stick\":\"%s\",\"x\":%d,\"y\":%d", stick ? "right" : "left", (int)x,
           (int)y);
    reply_end();
    return;
  }

  if (strcmp(cmd, "run") == 0) {
    uint64_t frames = 0;
    if (n < 2 || !parse_u64(tokens[1], &frames) || frames == 0) {
      reply_error("run needs a frame count");
      return;
    }
    uint64_t base = 0, reached = 0;
    refresh_stats();
    base = g_stats_valid ? g_stats.frames_run : 0;
    bool ok = wait_frames(base + frames, 20000, &reached);
    if (!ok && !g_quit) {
      reply_error("the loop did not advance %llu frames in time (paused?)",
                  (unsigned long long)frames);
      return;
    }
    reply_begin();
    printf(",\"frames\":%llu,\"total\":%llu", (unsigned long long)frames,
           (unsigned long long)reached);
    reply_end();
    return;
  }

  if (strcmp(cmd, "capture") == 0) {
    if (n < 2 || !valid_shot_name(tokens[1])) {
      reply_error("capture needs a name");
      return;
    }
    if (!g_renderer) {
      reply_error("capture needs a window (not --headless)");
      return;
    }
    char path[600];
    size_t len = strlen(tokens[1]);
    snprintf(path, sizeof(path), "%s/%s%s", g_cli.out_dir, tokens[1],
             len >= 4 && strcmp(tokens[1] + len - 4, ".png") == 0 ? "" : ".png");
    g_capture_path = path;
    present_frame();
    g_capture_path = NULL;
    if (!g_capture_ok) {
      reply_error("could not capture the window: %s", SDL_GetError());
      return;
    }
    app_log(1, "ezview: captured the window to %s", path);
    reply_begin();
    printf(",\"path\":");
    json_string(stdout, path);
    reply_end();
    return;
  }

  if (strcmp(cmd, "screenshot") == 0) {
    if (n < 2) {
      reply_error("screenshot needs a name");
      return;
    }
    char path[600], err[ERROR_TEXT] = {0};
    unsigned w = 0, h = 0;
    if (!take_screenshot(tokens[1], path, sizeof(path), &w, &h, err,
                         sizeof(err))) {
      reply_error("%s", err);
      record_error("%s", err);
      g_exit_code = 7;
      return;
    }
    reply_begin();
    printf(",\"path\":");
    json_string(stdout, path);
    printf(",\"width\":%u,\"height\":%u", w, h);
    reply_end();
    return;
  }

  if (strcmp(cmd, "save") == 0 || strcmp(cmd, "load") == 0) {
    uint64_t slot64 = 0;
    if (n < 2 || !parse_u64(tokens[1], &slot64) || slot64 > 9) {
      reply_error("slot must be 0..9");
      return;
    }
    int slot = (int)slot64;
    char err[ERROR_TEXT] = {0};
    size_t bytes = 0;
    bool saved = strcmp(cmd, "save") == 0;
    bool ok = saved ? save_slot(slot, &bytes, err, sizeof(err))
                    : load_slot(slot, &bytes, err, sizeof(err));
    if (!ok) {
      reply_error("%s", err);
      record_error("%s", err);
      return;
    }
    char path[512];
    slot_path(slot, path, sizeof(path));
    reply_begin();
    printf(",\"slot\":%d,\"bytes\":%zu,\"path\":", slot, bytes);
    json_string(stdout, path);
    reply_end();
    return;
  }

  if (strcmp(cmd, "reset") == 0) {
    bool applied = false;
    uint64_t token = ezcore_loop_control_reset(g_loop);
    bool ok = token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) && applied;
    if (!ok) {
      reply_error("the core refused the reset");
      return;
    }
    reply_begin();
    reply_end();
    return;
  }

  if (strcmp(cmd, "pause") == 0) {
    const char *arg = n >= 2 ? tokens[1] : "";
    bool want;
    if (strcmp(arg, "on") == 0) want = true;
    else if (strcmp(arg, "off") == 0) want = false;
    else {
      reply_error("pause takes on or off");
      return;
    }
    bool applied = false;
    uint64_t token = ezcore_loop_control_pause(g_loop, want);
    bool ok = token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) &&
              applied;
    if (!ok) {
      reply_error("the loop did not apply the pause control");
      return;
    }
    g_paused = want;
    g_overlay_dirty = true;
    reply_begin();
    printf(",\"paused\":%s", want ? "true" : "false");
    reply_end();
    return;
  }

  if (strcmp(cmd, "ff") == 0) {
    uint64_t factor = 0;
    if (n < 2 || !parse_u64(tokens[1], &factor) || factor < 1 || factor > 8) {
      reply_error("ff takes a factor 1..8");
      return;
    }
    bool applied = false;
    uint64_t token = ezcore_loop_control_fast_forward(g_loop, (uint32_t)factor);
    bool ok = token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) &&
              applied;
    if (!ok) {
      reply_error("the loop did not apply the fast-forward control");
      return;
    }
    g_ff = (int)factor;
    g_overlay_dirty = true;
    reply_begin();
    printf(",\"ff\":%d", g_ff);
    reply_end();
    return;
  }

  if (strcmp(cmd, "port") == 0) {
    /* port <1..4> <device id>: the input device a controller port is, one of
     * the ids the core publishes for it (RETRO_DEVICE_* or a subclass). */
    uint64_t port_num = 0, device = 0;
    if (n < 3 || !parse_u64(tokens[1], &port_num) || port_num < 1 ||
        port_num > 4 || !parse_u64(tokens[2], &device)) {
      reply_error("port takes a port 1 to 4 and a device id");
      return;
    }
    bool applied = false;
    uint64_t token =
        ezcore_loop_control_port_device(g_loop, (unsigned)(port_num - 1),
                                        (unsigned)device);
    bool ok = token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) &&
              applied;
    if (!ok) {
      reply_error("the core did not take the device for port %llu",
                  (unsigned long long)port_num);
      return;
    }
    reply_begin();
    printf(",\"port\":%llu,\"device\":%llu", (unsigned long long)port_num,
           (unsigned long long)device);
    reply_end();
    return;
  }

  if (strcmp(cmd, "option") == 0) {
    if (n < 3) {
      reply_error("option needs a key and a value");
      return;
    }
    char key[160];
    snprintf(key, sizeof(key), "%s", tokens[1]);
    char *value = rest_after(work, 2);
    while (*value == ' ' || *value == '\t') value++;
    bool applied = false;
    uint64_t token = ezcore_loop_control_option(g_loop, key, value);
    bool ok = token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) &&
              applied;
    if (!ok) {
      reply_error("the core has no option '%s'", key);
      return;
    }
    reply_begin();
    printf(",\"key\":");
    json_string(stdout, key);
    printf(",\"value\":");
    json_string(stdout, value);
    reply_end();
    return;
  }

  if (strcmp(cmd, "cheat") == 0) {
    uint64_t index = 0;
    if (n < 3 || !parse_u64(tokens[1], &index)) {
      reply_error("cheat takes an index and a code");
      return;
    }
    char *code = rest_after(work, 2);
    while (*code == ' ' || *code == '\t') code++;
    if (!code[0]) {
      reply_error("cheat needs a code");
      return;
    }
    bool applied = false;
    uint64_t token =
        ezcore_loop_control_cheat_set(g_loop, (unsigned)index, true, code);
    bool ok = token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) &&
              applied;
    if (!ok) {
      reply_error("the core has no cheat interface");
      return;
    }
    reply_begin();
    printf(",\"index\":%llu,\"code\":", (unsigned long long)index);
    json_string(stdout, code);
    reply_end();
    return;
  }

  if (strcmp(cmd, "stats") == 0) {
    handle_stats_command();
    return;
  }

  if (strcmp(cmd, "log") == 0) {
    uint64_t want = 12;
    if (n >= 2 && !parse_u64(tokens[1], &want)) {
      reply_error("log takes a line count");
      return;
    }
    if (want > LOG_RING) want = LOG_RING;
    char lines[LOG_RING][LOG_TEXT];
    unsigned have = 0;
    SDL_LockMutex(g_log_lock);
    unsigned total = g_log_count < LOG_RING ? g_log_count : LOG_RING;
    if (want < total) total = (unsigned)want;
    have = total;
    for (unsigned i = 0; i < have; i++) {
      const log_entry *e = &g_log_ring[(g_log_count - have + i) % LOG_RING];
      snprintf(lines[i], sizeof(lines[i]), "%s", e->text);
    }
    SDL_UnlockMutex(g_log_lock);
    reply_begin();
    printf(",\"lines\":[");
    for (unsigned i = 0; i < have; i++) {
      printf("%s", i ? "," : "");
      json_string(stdout, lines[i]);
    }
    printf("]");
    reply_end();
    return;
  }

  reply_error("unknown command '%s'", cmd);
}

static void drain_commands(void) {
  for (;;) {
    char line[CMD_TEXT];
    SDL_LockMutex(g_cmd_lock);
    bool have = g_cmd_tail != g_cmd_head;
    if (have) {
      snprintf(line, sizeof(line), "%s", g_cmd_queue[g_cmd_tail]);
      g_cmd_tail = (g_cmd_tail + 1) % CMD_QUEUE;
    }
    bool eof = g_cmd_eof;
    SDL_UnlockMutex(g_cmd_lock);
    if (!have) {
      if (eof && !g_quit) {
        /* The writer went away: finish the run instead of hanging on a pipe
         * nobody holds any more. */
        app_log(1, "ezview: stdin closed, quitting");
        g_quit = true;
      }
      return;
    }
    handle_command(line);
  }
}

/* ------------------------------------------------------------------ */
/* Window events and the function-key shortcuts. */
static void apply_ff(int factor) {
  bool applied = false;
  uint64_t token = ezcore_loop_control_fast_forward(g_loop, (uint32_t)factor);
  if (token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) && applied) {
    g_ff = factor;
    g_overlay_dirty = true;
  }
}

static void auto_screenshot(void) {
  static unsigned counter;
  char name[64];
  snprintf(name, sizeof(name), "shot-%u", counter++);
  char path[600], err[ERROR_TEXT] = {0};
  if (!take_screenshot(name, path, sizeof(path), NULL, NULL, err, sizeof(err))) {
    record_error("%s", err);
    g_exit_code = 7;
  }
}

static void handle_shortcut(SDL_Keycode key, bool down) {
  switch (key) {
    case SDLK_ESCAPE:
      if (down) g_quit = true;
      break;
    case SDLK_F1:
      if (down) {
        g_overlay_on = !g_overlay_on;
        g_overlay_dirty = true;
      }
      break;
    case SDLK_F2:
      if (down && g_cli.log_pane > 0) {
        g_pane_on = !g_pane_on;
        g_overlay_dirty = true;
      }
      break;
    case SDLK_F5:
      if (down) {
        char err[ERROR_TEXT] = {0};
        if (!save_slot(1, NULL, err, sizeof(err))) record_error("%s", err);
      }
      break;
    case SDLK_F8:
      if (down) {
        char err[ERROR_TEXT] = {0};
        if (!load_slot(1, NULL, err, sizeof(err))) record_error("%s", err);
      }
      break;
    case SDLK_F12:
      if (down) auto_screenshot();
      break;
    case SDLK_P:
      if (down) {
        bool want = !g_paused;
        bool applied = false;
        uint64_t token = ezcore_loop_control_pause(g_loop, want);
        if (token && ezcore_loop_control_wait(g_loop, token, 3000, &applied) &&
            applied) {
          g_paused = want;
          g_overlay_dirty = true;
        }
      }
      break;
    case SDLK_TAB:
      /* Held for x4, released back to normal speed. */
      if (down && g_ff == 1) apply_ff(4);
      else if (!down && g_ff != 1) apply_ff(1);
      break;
    default:
      break;
  }
}

static void pump_events(void) {
  if (!g_window) return;
  SDL_Event ev;
  while (SDL_PollEvent(&ev)) {
    switch (ev.type) {
      case SDL_EVENT_QUIT:
        g_quit = true;
        break;
      case SDL_EVENT_KEY_DOWN:
        if (!ev.key.repeat) handle_shortcut(ev.key.key, true);
        break;
      case SDL_EVENT_KEY_UP:
        handle_shortcut(ev.key.key, false);
        break;
      case SDL_EVENT_WINDOW_EXPOSED:
      case SDL_EVENT_WINDOW_SHOWN:
      case SDL_EVENT_WINDOW_RESIZED:
        g_overlay_dirty = true;
        break;
      case SDL_EVENT_GAMEPAD_ADDED:
        if (!g_gamepad) g_gamepad = SDL_OpenGamepad(ev.gdevice.which);
        break;
      case SDL_EVENT_GAMEPAD_REMOVED:
        if (g_gamepad && SDL_GetGamepadID(g_gamepad) == ev.gdevice.which) {
          SDL_CloseGamepad(g_gamepad);
          g_gamepad = NULL;
          g_gamepad_mask = 0;   /* drop bits a removed pad left behind */
          sync_button_mask();
        }
        break;
      default:
        break;
    }
  }
  update_keyboard();
  update_gamepad();
}

/* ------------------------------------------------------------------ */
/* CLI. */
static void usage(void) {
  fprintf(stderr,
          "usage: ezview --core <libretro library> --content <file> [options]\n"
          "  --system-dir D   system directory handed to cores (default <out>/system)\n"
          "  --save-dir D     battery-save directory (default <out>/save)\n"
          "  --out D          output directory (default ./ezview-out)\n"
          "  --scale N        initial window scale (default 3)\n"
          "  --control stdio  accept line commands on stdin, reply on stdout\n"
          "  --headless       no window and no audio device (CI/agent mode)\n"
          "  --frames N       quit after N frames\n"
          "  --option k=v     set a core option before load_game (repeatable)\n"
          "  --ff N           start at fast-forward factor N\n"
          "  --mute           start muted (the device still paces the loop)\n"
          "  --log-pane N     show the newest N log lines below the picture\n"
          "                   (default 16 in a window, 0 hides the pane; F2 toggles)\n"
          "  --label TEXT     text for the pane's status line\n");
}

/* ------------------------------------------------------------------ */
static int run(void) {
  char err[1024] = {0};
  size_t content_size = 0;
  void *content = read_content(g_cli.content_path, &content_size, err, sizeof(err));
  if (!content) {
    record_error("%s", err);
    g_exit_code = 2;
    goto teardown;
  }

  unsigned char digest[20];
  sha1_bytes((const unsigned char *)content, content_size, digest);
  snprintf(g_content_sha1, sizeof(g_content_sha1),
           "%02x%02x%02x%02x%02x%02x", digest[0], digest[1], digest[2], digest[3],
           digest[4], digest[5]);
  path_basename(g_cli.content_path, g_content_base, sizeof(g_content_base));

  ezcore_set_dirs(g_cli.system_dir, g_cli.save_dir);
  app_log(1, "ezview: loading %s", g_cli.core_path);
  g_session = ezcore_load(g_cli.core_path, err, sizeof(err));
  if (!g_session) {
    record_error("ezcore_load: %s", err);
    free(content);
    g_exit_code = 1;
    goto teardown;
  }
  if (!ezcore_init(g_session)) {
    record_error("ezcore_init failed");
    free(content);
    g_exit_code = 1;
    goto teardown;
  }

  /* Options first: cores that read them inside load_game only see values set
   * before it. A core that registers options during load_game is retried
   * after, so both patterns work. */
  int options_applied = 0;
  for (int i = 0; i < g_cli.noptions; i++) {
    if (ezcore_set_core_option(g_session, g_cli.options[i].name,
                              g_cli.options[i].value))
      options_applied++;
  }

  if (!ezcore_load_game(g_session, g_cli.content_path, content, content_size)) {
    record_error("ezcore_load_game failed for '%s'", g_cli.content_path);
    free(content);
    g_exit_code = 2;
    goto teardown;
  }
  free(content);
  for (int i = 0; i < g_cli.noptions; i++) {
    if (ezcore_set_core_option(g_session, g_cli.options[i].name,
                              g_cli.options[i].value))
      options_applied++;
  }
  app_log(1, "ezview: %s %s loaded '%s' (%d option%s applied)",
          ezcore_core_name(g_session), ezcore_core_version(g_session),
          g_content_base, options_applied, options_applied == 1 ? "" : "s");
  snprintf(g_core_name, sizeof(g_core_name), "%s", ezcore_core_name(g_session));
  snprintf(g_core_version, sizeof(g_core_version), "%s",
           ezcore_core_version(g_session));

  /* The loop owns the sound: it opens the process-wide device itself (and
   * closes it when the loop stops), so the core's audio callback has a
   * consumer and the thread gets its pacing clock. Headless runs ask for no
   * device and the loop falls back to a monotonic clock. A caller that already
   * opened a device keeps it; the loop then reuses it. */
  ezcore_loop_config lcfg;
  memset(&lcfg, 0, sizeof(lcfg));
  unsigned w = 0, h = 0;
  double fps = 0.0;
  ezcore_system_geometry(g_session, &w, &h, &fps);
  lcfg.target_fps = fps > 0.0 ? (uint32_t)(fps + 0.5) : 60u;
  lcfg.audio_backend = g_cli.headless ? EZCORE_AUDIO_BACKEND_NONE
                                      : EZCORE_AUDIO_BACKEND_AUTO;
  g_loop = ezcore_loop_start(g_session, &lcfg, err, sizeof(err));
  if (!g_loop) {
    record_error("ezcore_loop_start: %s", err);
    g_exit_code = 1;
    goto teardown;
  }
  ezcore_loop_set_audio(g_loop, 1.0f, g_cli.mute);
  g_loop_start_ms = now_ms();
  app_log(1, "ezview: loop started at %u Hz", lcfg.target_fps);

  if (g_cli.ff > 1) apply_ff(g_cli.ff);

  /* Wait for the first frame so the window opens at the core's real geometry
   * rather than at a guess that would be wrong for one boot. */
  uint64_t first = 0;
  wait_frames(1, 5000, &first);
  ezcore_system_geometry(g_session, &w, &h, &fps);
  if (!w || !h) {
    w = 320;
    h = 240;
  }

  if (!g_cli.headless) {
    Uint32 flags = SDL_INIT_VIDEO | SDL_INIT_GAMEPAD;
    if (!SDL_Init(flags)) {
      record_error("SDL_Init: %s", SDL_GetError());
      g_exit_code = 1;
      goto teardown;
    }
    char title[256];
    snprintf(title, sizeof(title), "ezview - %s - %s",
             g_core_name[0] ? g_core_name : "core", g_content_base);
    g_pane_on = g_cli.log_pane > 0;
    int pane_px = pane_height();
    int win_w = (int)w * g_cli.scale;
    if (g_pane_on && win_w < 8 * 100 + 16) win_w = 8 * 100 + 16;   /* room for log text */
    g_window = SDL_CreateWindow(title, win_w, (int)h * g_cli.scale + pane_px,
                                SDL_WINDOW_RESIZABLE);
    if (!g_window) {
      record_error("SDL_CreateWindow: %s", SDL_GetError());
      g_exit_code = 1;
      goto teardown;
    }
    g_renderer = SDL_CreateRenderer(g_window, NULL);
    if (!g_renderer) {
      record_error("SDL_CreateRenderer: %s", SDL_GetError());
      g_exit_code = 1;
      goto teardown;
    }
    SDL_SetRenderVSync(g_renderer, 0);
    ensure_texture(w, h);
    open_first_gamepad();
    app_log(1, "ezview: window %ux%u at scale %d", w, h, g_cli.scale);
  }

  app_log(1, "ezview: ready (out=%s, control=%s)", g_cli.out_dir,
          g_cli.control_stdio ? "stdio" : "keys");

  /* Main loop: commands, events, presentation. The loop thread paces itself;
   * this loop only reacts to what it publishes. */
  while (!g_quit) {
    if (g_cli.control_stdio) drain_commands();
    pump_events();
    refresh_stats();
    uint64_t frames = g_stats_valid ? g_stats.frames_run : 0;
    if (g_window && (frames != g_last_presented || g_overlay_dirty)) {
      present_frame();
      g_last_presented = frames;
    }
    if (g_cli.frame_limit && frames >= g_cli.frame_limit) g_quit = true;
    nap_ms(1);
  }

  /* Shutdown order matters: the loop thread is the only caller into the core,
   * so it stops first; the audio device closes before the session unloads; the
   * session goes last. Every failure path above jumps to `teardown`. */
  goto teardown;

teardown:
  if (g_loop) {
    refresh_stats();
    ezcore_loop_stop(g_loop);
    g_loop = NULL;
  }
  if (g_session) {
    ezcore_unload(g_session);
    g_session = NULL;
  }
  return g_exit_code;
}

int main(int argc, char **argv) {
  g_clock_origin = now_ms();
  memset(&g_cli, 0, sizeof(g_cli));
  g_cli.out_dir = "./ezview-out";
  g_cli.scale = 3;
  g_cli.ff = 1;
  g_cli.log_pane = PANE_LOG_LINES;

  for (int i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "--core") && i + 1 < argc) g_cli.core_path = argv[++i];
    else if (!strcmp(argv[i], "--content") && i + 1 < argc)
      g_cli.content_path = argv[++i];
    else if (!strcmp(argv[i], "--system-dir") && i + 1 < argc)
      g_cli.system_dir = argv[++i];
    else if (!strcmp(argv[i], "--save-dir") && i + 1 < argc)
      g_cli.save_dir = argv[++i];
    else if (!strcmp(argv[i], "--out") && i + 1 < argc) g_cli.out_dir = argv[++i];
    else if (!strcmp(argv[i], "--scale") && i + 1 < argc) {
      uint64_t v = 0;
      if (!parse_u64(argv[++i], &v) || v < 1 || v > 16) {
        fprintf(stderr, "ezview: --scale must be 1..16\n");
        return 10;
      }
      g_cli.scale = (int)v;
    } else if (!strcmp(argv[i], "--control") && i + 1 < argc) {
      if (strcmp(argv[++i], "stdio") != 0) {
        fprintf(stderr, "ezview: only --control stdio is supported\n");
        return 10;
      }
      g_cli.control_stdio = true;
    } else if (!strcmp(argv[i], "--headless")) {
      g_cli.headless = true;
    } else if (!strcmp(argv[i], "--frames") && i + 1 < argc) {
      uint64_t v = 0;
      if (!parse_u64(argv[++i], &v) || v == 0) {
        fprintf(stderr, "ezview: --frames must be a positive number\n");
        return 10;
      }
      g_cli.frame_limit = v;
    } else if (!strcmp(argv[i], "--ff") && i + 1 < argc) {
      uint64_t v = 0;
      if (!parse_u64(argv[++i], &v) || v < 1 || v > 8) {
        fprintf(stderr, "ezview: --ff must be 1..8\n");
        return 10;
      }
      g_cli.ff = (int)v;
    } else if (!strcmp(argv[i], "--log-pane") && i + 1 < argc) {
      uint64_t v = 0;
      if (!parse_u64(argv[++i], &v) || v > PANE_LOG_LINES * 4) {
        fprintf(stderr, "ezview: --log-pane must be 0..%d\n", PANE_LOG_LINES * 4);
        return 10;
      }
      g_cli.log_pane = (int)v;
    } else if (!strcmp(argv[i], "--label") && i + 1 < argc) {
      g_cli.label = argv[++i];
    } else if (!strcmp(argv[i], "--mute")) {
      g_cli.mute = true;
    } else if (!strcmp(argv[i], "--option") && i + 1 < argc) {
      char *arg = argv[++i];
      char *eq = strchr(arg, '=');
      if (!eq || eq == arg || !eq[1] || g_cli.noptions >= MAX_OPTIONS) {
        fprintf(stderr, "ezview: --option needs key=value\n");
        return 10;
      }
      size_t klen = (size_t)(eq - arg);
      if (klen >= sizeof(g_cli.options[0].name)) klen = sizeof(g_cli.options[0].name) - 1;
      memcpy(g_cli.options[g_cli.noptions].name, arg, klen);
      g_cli.options[g_cli.noptions].name[klen] = '\0';
      snprintf(g_cli.options[g_cli.noptions].value,
               sizeof(g_cli.options[0].value), "%s", eq + 1);
      g_cli.noptions++;
    } else if (!strcmp(argv[i], "--help") || !strcmp(argv[i], "-h")) {
      usage();
      return 0;
    } else {
      fprintf(stderr, "ezview: unknown argument '%s'\n", argv[i]);
      usage();
      return 10;
    }
  }

  if (!g_cli.core_path || !g_cli.content_path) {
    fprintf(stderr, "ezview: --core and --content are required\n");
    usage();
    return 10;
  }

  if (!SDL_CreateDirectory(g_cli.out_dir)) {
    /* Nothing works without an output directory: screenshots, states and the
     * run log all live there. */
    fprintf(stderr, "ezview: cannot create '%s': %s\n", g_cli.out_dir,
            SDL_GetError());
    return 10;
  }

  char save_dir_default[600];
  char system_dir_default[600];
  if (!g_cli.save_dir) {
    snprintf(save_dir_default, sizeof(save_dir_default), "%s/save", g_cli.out_dir);
    if (!SDL_CreateDirectory(save_dir_default)) {
      fprintf(stderr, "ezview: cannot create '%s': %s\n", save_dir_default,
              SDL_GetError());
      return 10;
    }
    g_cli.save_dir = save_dir_default;
  }
  if (!g_cli.system_dir) {
    /* Not ".": a core that writes its own data would put it in whatever
     * folder ezview was started from, which for a scripted sweep is the
     * repository. A per-run folder keeps every file the core makes together
     * with the run's screenshots and log. */
    snprintf(system_dir_default, sizeof(system_dir_default), "%s/system",
             g_cli.out_dir);
    if (!SDL_CreateDirectory(system_dir_default)) {
      fprintf(stderr, "ezview: cannot create '%s': %s\n", system_dir_default,
              SDL_GetError());
      return 10;
    }
    g_cli.system_dir = system_dir_default;
  }

  char log_path[600];
  snprintf(log_path, sizeof(log_path), "%s/log.txt", g_cli.out_dir);
  g_log_file = fopen(log_path, "wb");
  g_log_lock = SDL_CreateMutex();
  g_cmd_lock = SDL_CreateMutex();
  if (!g_log_lock || !g_cmd_lock) {
    fprintf(stderr, "ezview: cannot create a mutex: %s\n", SDL_GetError());
    return 10;
  }
  if (!g_log_file)
    fprintf(stderr, "ezview: cannot write '%s'\n", log_path);

  setvbuf(stdout, NULL, _IOLBF, 0);
  ezcore_set_log_callback(runtime_log_cb, NULL);

  if (g_cli.control_stdio)
    g_cmd_thread = SDL_CreateThread(stdin_thread, "ezview-stdin", NULL);

  app_log(1, "ezview: start");
  int code = run();

  /* An agent that sends `quit` over a pipe it keeps open leaves the reader
   * blocked in fgets; waiting for it would hang the player after its work is
   * done. Detach in that case so the process can exit. The mutexes then stay
   * alive for the orphan (the process is about to end anyway). */
  bool cmd_thread_abandoned = false;
  if (g_cmd_thread) {
    bool eof;
    SDL_LockMutex(g_cmd_lock);
    eof = g_cmd_eof;
    SDL_UnlockMutex(g_cmd_lock);
    if (eof) {
      SDL_WaitThread(g_cmd_thread, NULL);
    } else {
      SDL_DetachThread(g_cmd_thread);
      cmd_thread_abandoned = true;
    }
    g_cmd_thread = NULL;
  }
  /* The loop is stopped by now, so no other thread can be logging. */
  write_run_json(code);

  ezcore_set_log_callback(NULL, NULL);
  if (g_gamepad) SDL_CloseGamepad(g_gamepad);
  if (g_texture) SDL_DestroyTexture(g_texture);
  if (g_renderer) SDL_DestroyRenderer(g_renderer);
  if (g_window) SDL_DestroyWindow(g_window);
  SDL_Quit();
  if (g_log_file) fclose(g_log_file);
  g_log_file = NULL;
  if (!cmd_thread_abandoned) {
    if (g_log_lock) SDL_DestroyMutex(g_log_lock);
    if (g_cmd_lock) SDL_DestroyMutex(g_cmd_lock);
  }
  return code;
}
