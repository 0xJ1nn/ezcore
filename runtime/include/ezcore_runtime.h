// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#ifndef EZCORE_RUNTIME_H
#define EZCORE_RUNTIME_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define EZCORE_ABI_VERSION 1

/* Opaque session bound to one loaded libretro core. */
typedef struct ezcore_session ezcore_session;

/* ABI every core plugin must satisfy (== libretro API version 1). */
int ezcore_abi_version(void);

/* Host-owned content directories. Call before ezcore_load when cores need
 * system/save paths (mupen64plus crashes without them). */
void ezcore_set_dirs(const char *system_dir, const char *save_dir);

/* The folder a core gets for one game: <save_dir>/<content stem>, which is
 * what RET_ENVIRONMENT_GET_SAVE_DIRECTORY answers once a game is loaded. It is
 * the frontend's own rule, so a caller that needs to place a file where the
 * core will look asks here instead of repeating the rule. [content_path] is
 * the path the game is loaded from. Returns false (and writes nothing) when no
 * save directory is configured or the path does not fit. Safe to call before
 * ezcore_load_game: it derives the path and creates nothing. */
bool ezcore_game_save_dir_for(const char *content_path, char *out,
                              size_t out_len);

/* Saves to carry over from a place an older version wrote them to, declared
 * by the app from its core catalog. Each entry is the file [file] in the
 * folder [dir] (relative to the system directory), copied to [to] in the
 * game's own save folder (the folder ezcore_game_save_dir returns) when that
 * game has no copy yet. [to] may hold %s, replaced by the content's file name
 * without its extension. The copy runs before the core is given the game and
 * only into a folder that is empty, so a save the runtime restored from the
 * game's battery archive always wins. The old file is copied, never moved or
 * changed. Call before ezcore_load (it belongs to the session's setup, like
 * ezcore_set_dirs); entries are copied up to
 * EZCORE_SAVE_CARRY_OVER_MAX, and longer ones are ignored. */
#define EZCORE_SAVE_CARRY_OVER_MAX 4
bool ezcore_set_save_carry_over(const char *const (*entries)[3], unsigned count);

/* The rate this host's audio device runs at, reported to cores that ask for
 * the frontend's target sample rate (RETRO_ENVIRONMENT_GET_TARGET_SAMPLE_RATE).
 * A core that is not answered resamples nothing and hands over its own
 * hardware rate instead, which is usually wrong and sometimes unusable.
 *
 * Defaults to 48000 Hz. Set it before ezcore_load_game, because libretro asks
 * while loading content (and again on reset). Returns false and leaves the
 * current rate unchanged when `rate` is outside 8000..192000, the range every
 * release target's audio device accepts. */
bool ezcore_set_target_sample_rate(unsigned rate);
unsigned ezcore_target_sample_rate(void);

/* The player's identity, answered to a core through GET_LANGUAGE and
 * GET_USERNAME. [language] is libretro's RETRO_LANGUAGE_* id (0 is English);
 * [name] is the player's name, at most 63 bytes, empty to give none. Set them
 * before the core loads, because a core asks while loading content. */
void ezcore_set_language(unsigned language);
void ezcore_set_username(const char *name);

/* Lifecycle */
ezcore_session *ezcore_load(const char *core_path, char *err, size_t err_len);
void ezcore_unload(ezcore_session *s);
bool ezcore_init(ezcore_session *s);
bool ezcore_load_game(ezcore_session *s, const char *rom_path,
                   const void *data, size_t size);
/* Load content from a file without reading it into the heap: the runtime
 * maps the file copy-on-write (from `content_offset`, 0 for the whole file)
 * and hands the core a view of the mapping. A core that reports
 * need_fullpath gets the path and no data, as with ezcore_load_game. The
 * mapping lives until ezcore_unload. Returns false when the file cannot be
 * mapped or the core refuses the content. */
bool ezcore_load_game_from_file(ezcore_session *s, const char *rom_path,
                                size_t content_offset);
void ezcore_run_frame(ezcore_session *s);
/* Soft-reset the currently loaded game. Safe only after load_game. */
void ezcore_reset(ezcore_session *s);

/* Host log observation. Every line the runtime and the loaded core emit -- the
 * libretro log interface, SET_MESSAGE, and the runtime's own diagnostics --
 * is offered to this callback when one is installed. `level` is the libretro
 * `retro_log_level`: 0 debug, 1 info, 2 warn, 3 error. The message is a
 * NUL-terminated line, owned by the runtime and valid only for the duration of
 * the call. The callback may run on any thread, including the run loop's, so it
 * must be safe to call concurrently and must not call back into the session.
 *
 * Passing NULL restores the previous behaviour: the lines still reach stderr,
 * exactly as before this function existed. A caller that only wants the
 * callback still gets stderr output, so nothing goes quiet by surprise. */
void ezcore_set_log_callback(void (*cb)(int level, const char *msg, void *user),
                             void *user);

/* Introspection (geometry requires a successfully loaded game — several
 * cores crash on pre-load AV queries; the runtime returns zeros before). */
const char *ezcore_core_name(ezcore_session *s);
const char *ezcore_core_version(ezcore_session *s);
/* Current base size and frame rate. Follows a core's mid-session changes
 * (SET_GEOMETRY, SET_SYSTEM_AV_INFO): it starts from what the core reported
 * through retro_get_system_av_info at load and is replaced whenever the core
 * announces a new one. After a reset the core's own report is read again. */
void ezcore_system_geometry(ezcore_session *s, unsigned *w, unsigned *h,
                         double *fps);
/* The display aspect ratio the core last announced (width / height for the
 * base geometry when it announced none). Zero when no game is loaded. */
void ezcore_aspect_ratio(ezcore_session *s, double *ratio);
/* The frame rate the core is running at right now, following its mid-session
 * changes; 0 when no game is loaded. The run loop paces on it. */
double ezcore_current_fps(ezcore_session *s);
/* Rotation requested by the core through SET_ROTATION, in quarter turns
 * counter-clockwise: 0 upright, 1 left, 2 upside down, 3 right. A frontend
 * applies it to the displayed picture; the frame buffer keeps its own size. */
unsigned ezcore_rotation(ezcore_session *s);
/* Sample rate from AV timing. Valid after load_game. */
double ezcore_sample_rate(ezcore_session *s);

/* The speed the frontend is running a session at, as the core is told it
 * through GET_THROTTLE_STATE. Values match libretro's RETRO_THROTTLE_*.
 * EZCORE_THROTTLE_NONE is normal speed. */
typedef enum {
  EZCORE_THROTTLE_NONE = 0,          /* normal speed */
  EZCORE_THROTTLE_FRAME_STEPPING = 1,/* paused or stepping single frames */
  EZCORE_THROTTLE_FAST_FORWARD = 2,  /* fast-forward */
  EZCORE_THROTTLE_SLOW_MOTION = 3,   /* slow motion */
  EZCORE_THROTTLE_UNBLOCKED = 6      /* no throttling at all */
} ezcore_throttle_mode;

/* What a core learns from GET_THROTTLE_STATE: the mode above and the rate the
 * frontend aims to call retro_run at, in frames per second (0 when unthrottled
 * or unknown). */
typedef struct {
  unsigned mode;
  float rate;
} ezcore_throttle_state;

/* Sets the speed the frontend runs this session at. The run loop's own
 * fast-forward and slow-motion controls drive this; a caller that runs frames
 * itself (ezplay, a preview) sets it here. rate is frames per second and is
 * ignored for FAST_FORWARD and SLOW_MOTION, where the loop derives it from the
 * core's own frame rate and the speed factor. */
void ezcore_set_throttle(ezcore_session *s, ezcore_throttle_mode mode,
                         float rate);
/* True once the core asked the frontend to shut the session down
 * (RETRO_ENVIRONMENT_SHUTDOWN). The host closes the game screen; the run loop
 * stops running frames for the session, and ezcore_run_frame becomes a no-op.
 * Cleared only by loading a game again. */
bool ezcore_shutdown_requested(ezcore_session *s);
/* What the core last learned from GET_FASTFORWARDING and GET_THROTTLE_STATE.
 * Both return false with zeroed fields when nothing has asked yet. */
bool ezcore_last_fastforwarding_answer(ezcore_session *s, bool *out);
bool ezcore_last_throttle_answer(ezcore_session *s, ezcore_throttle_state *out);

/* What the core last learned from the two questions the frontend owns. */
typedef struct {
  bool overscan_asked;        /* the core called GET_OVERSCAN */
  bool overscan;             /* the answer: draw the full picture */
  bool refresh_asked;        /* the core called GET_TARGET_REFRESH_RATE */
  float target_refresh_rate; /* the answer, in Hz */
} ezcore_av_query_answers;

/* Copies the recorded answers. Returns false with the struct zeroed when no
 * game is loaded or no core has asked yet. */
bool ezcore_last_av_answers(ezcore_session *s, ezcore_av_query_answers *out);

/* Input: set/clear individual button state. button_id is RETRO_DEVICE_ID_JOYPAD_*.
 * port is the player index (0..3). */
void ezcore_set_button(ezcore_session *s, unsigned port, unsigned button_id,
                    bool pressed);
void ezcore_clear_buttons(ezcore_session *s, unsigned port);

/* Analog stick: stick 0 = left, 1 = right (RETRO_DEVICE_INDEX_ANALOG_*);
 * axis 0 = x, 1 = y; value -32768..32767. Analog-button reads (pressure
 * triggers) follow the digital button state: pressed reads 0x7fff. */
void ezcore_set_analog(ezcore_session *s, unsigned port, unsigned stick,
                       unsigned axis, int16_t value);

/* Mouse (port 0). Motion accumulates until the next ezcore_run_frame, which
 * hands the core one delta for the whole frame. id is RETRO_DEVICE_ID_MOUSE_*
 * (LEFT, RIGHT, MIDDLE, WHEELUP, ...). */
void ezcore_mouse_move(ezcore_session *s, int dx, int dy);
void ezcore_set_mouse_button(ezcore_session *s, unsigned id, bool pressed);

/* Keyboard (port 0). keycode is a RETROK_* value; character is the UTF-32
 * character typed, or 0; modifiers are RETROKMOD_* bits. Updates the polled
 * key state and, when the core registered one, calls its keyboard callback. */
void ezcore_set_key(ezcore_session *s, unsigned keycode, bool pressed,
                    uint32_t character, uint16_t modifiers);

/* Pointer / touchscreen (port 0). x and y span the core's whole output,
 * -32767 (left/top) .. 32767 (right/bottom). */
void ezcore_set_pointer(ezcore_session *s, int16_t x, int16_t y, bool pressed);

/* Cheats — optional core entry points. If unsupported, reset is a no-op and
 * set returns false. A true set result means dispatch was attempted; the
 * libretro hook is void and cannot report code validation. */
void ezcore_cheat_reset(ezcore_session *s);
bool ezcore_cheat_set(ezcore_session *s, unsigned index, bool enabled,
                   const char *code);

/* Video: latest frame pixels (XRGB8888).
 * Copies the frame into `out` as RGBA bytes. out must be >= w*h*4 bytes.
 * Returns bytes copied (w*h*4) or 0 if no frame yet. */
size_t ezcore_frame_pixels_copy(ezcore_session *s, uint8_t *out,
                             size_t out_size);

/* Frame dimensions. 0 when no frame yet. */
void ezcore_frame_size(ezcore_session *s, unsigned *w, unsigned *h);

/* Returns const pointer to latest frame (XRGB8888). Do NOT free. Fast read access. */
const uint32_t *ezcore_frame_pixels(ezcore_session *s, unsigned *w, unsigned *h);

/* --- Video texture bridge (Android) ---
 * A Flutter SurfaceProducer owns an android.view.Surface. Its ANativeWindow is
 * attached to a session here, and each completed frame is blitted into the
 * window (CPU-core path). HW-render cores hand an EGL surface to the bridge in
 * later work; this path is the RGBA blit both use for presentation. Attach
 * takes a reference to the handle and detach releases it, so the caller's
 * reference remains the caller's to release. The same calls work with a fake
 * window handle on a host for state tests, but only an Android build can
 * present into a real ANativeWindow. */
typedef struct {
  uint64_t presents;       /* frames copied into the window */
  uint64_t failed_presents;/* present calls with no frame or no window */
  uint64_t geometry_changes;/* times present resized the window to a new frame size */
  unsigned width;          /* current window geometry */
  unsigned height;
  bool attached;
} ezcore_video_statistics;

bool ezcore_video_attach(ezcore_session *s, void *window, unsigned width,
                         unsigned height);
void ezcore_video_detach(ezcore_session *s);
bool ezcore_video_present(ezcore_session *s);
bool ezcore_video_stats(ezcore_session *s, ezcore_video_statistics *out);

/* Copies XRGB8888 [src] into 32-bit [dst] rows of [dst_stride] bytes. When
 * [bgra] is true the byte order is B,G,R,A; otherwise R,G,B,A. Alpha is 255.
 * Platform-neutral so the copy can be verified without an Android device. */
bool ezcore_video_blit_rows(uint8_t *dst, size_t dst_stride,
                            const uint32_t *src, unsigned width,
                            unsigned height, bool bgra);

/* --- Native audio device ---
 * One process-wide playback device, fed by the current session's libretro
 * audio callbacks. It owns the lock-free frame ring, the resampler and the
 * dynamic rate control; the platform backend and device clock come from
 * miniaudio, so the same code runs on all five release targets. Open it once
 * the core's sample rate is known and close it before the session unloads. */
typedef struct ezcore_audio ezcore_audio;

typedef enum {
  EZCORE_AUDIO_BACKEND_AUTO = 0, /* platform default (AAudio, Core Audio, WASAPI, ...) */
  EZCORE_AUDIO_BACKEND_NULL = 1, /* deterministic device for tests */
  EZCORE_AUDIO_BACKEND_NONE = 2  /* run loop only: do not open a device */
} ezcore_audio_backend;

typedef struct {
  uint32_t input_sample_rate;  /* core rate from retro_get_system_av_info */
  uint32_t output_sample_rate; /* device rate, normally 48000 */
  uint32_t channels;           /* libretro is stereo: 2 */
  uint32_t ring_frames;        /* ring capacity in frames; nearest power of two */
  float volume;                /* 0..1 linear gain */
  bool muted;
  ezcore_audio_backend backend;
} ezcore_audio_config;

typedef struct {
  uint64_t frames_written;  /* frames accepted from the core into the ring */
  uint64_t frames_played;   /* frames delivered to the device */
  uint64_t underruns;       /* callbacks that ran out of core audio */
  uint64_t overruns;        /* frames dropped because the ring was full */
  size_t buffered_frames;   /* frames in the ring at the time of the call */
  double fill_fraction;     /* 0..1 of ring capacity */
  double rate_ratio;        /* current resample ratio (input/output) */
  float volume;
  bool muted;
  bool device_running;
  uint32_t output_sample_rate; /* device rate; used to pace the run loop */
} ezcore_audio_statistics;

ezcore_audio *ezcore_audio_open(const ezcore_audio_config *config, char *err,
                                size_t err_len);
void ezcore_audio_close(ezcore_audio *audio);
void ezcore_audio_set_volume(ezcore_audio *audio, float volume);
void ezcore_audio_set_muted(ezcore_audio *audio, bool muted);
bool ezcore_audio_stats(ezcore_audio *audio, ezcore_audio_statistics *out);

/* --- Native run loop ---
 * The runtime owns one thread per session. It calls retro_run paced by the
 * audio device clock (or a monotonic clock when no device is open), publishes
 * frames into a three-slot buffer where the newest complete frame wins, and
 * applies input and control changes written from any thread without waiting
 * for a frame. Used both in-process and by the supervised host process. */
typedef struct ezcore_loop ezcore_loop;

typedef struct {
  uint32_t target_fps;       /* pacing rate; 0 uses the core's geometry fps */
  uint32_t histogram_buckets;/* frame-time histogram size; 0 selects 16 */
  double histogram_max_ms;   /* widest bucket; 0 selects 40 ms */
  /* Device the loop opens for itself when no other caller already opened one.
   * EZCORE_AUDIO_BACKEND_AUTO (the zero default) opens the platform device and
   * paces the thread on its clock; EZCORE_AUDIO_BACKEND_NULL opens the silent
   * test device; EZCORE_AUDIO_BACKEND_NONE leaves pacing on the wall clock.
   * A device another caller opened before the loop started is reused as-is and
   * never closed by the loop. */
  ezcore_audio_backend audio_backend;
} ezcore_loop_config;

typedef struct {
  uint64_t frames_run;         /* frames completed by the loop thread */
  uint64_t dropped_frames;     /* frames replaced before a reader pinned them;
                                  fast-forward skips are not counted */
  uint64_t control_applied;    /* controls applied so far */
  uint64_t control_pending;    /* controls waiting at the time of the snapshot */
  uint64_t audio_underruns;    /* device underruns sampled from the audio device */
  double frame_last_ms;        /* duration of the last frame's work */
  double frame_mean_ms;
  double frame_p50_ms;
  double frame_p95_ms;
  double frame_p99_ms;
  double frame_max_ms;
  size_t histogram_len;        /* number of buckets in histogram */
  const uint32_t *histogram;   /* bucket i counts frames under (i+1)*max/len ms */
  size_t state_size;           /* bytes the core serialises to; 0 when none */
  uint32_t audio_open;         /* 1 when the loop drives an audio device */
  uint32_t rotation;           /* the core's SET_ROTATION value, quarter turns */
  double fps;                  /* the rate the loop is pacing at now */
  uint32_t shutdown_requested; /* the core asked the frontend to end the session */
} ezcore_loop_statistics;

/* Starts the run thread for a loaded session. Fails when the session is NULL
 * or a second loop is already running for it. Stops joins the thread. */
ezcore_loop *ezcore_loop_start(ezcore_session *s, const ezcore_loop_config *config,
                               char *err, size_t err_len);
void ezcore_loop_stop(ezcore_loop *loop);

/* Like ezcore_loop_stop, but gives up when the core does not finish its frame
 * within timeout_ms and returns false. The loop, the session and the core are
 * then still in use by the stuck thread: the caller must leave them alone and
 * must not load the same core again in this process. Audio is muted. */
bool ezcore_loop_stop_within(ezcore_loop *loop, uint32_t timeout_ms);

/* Pins the newest complete frame for reading: returns XRGB8888 pixels and
 * their dimensions, or NULL when no frame has been published yet. Reading
 * again before the next frame gives the same one. The slot
 * cannot be overwritten until ezcore_loop_frame_release. Never free or keep
 * the pointer past the release. */
const uint32_t *ezcore_loop_frame(ezcore_loop *loop, unsigned *w, unsigned *h);
void ezcore_loop_frame_release(ezcore_loop *loop);

/* Input written from Dart through FFI. The loop copies these atomics into the
 * session immediately before each retro_run, so no frame round trip is needed. */
void ezcore_loop_set_button(ezcore_loop *loop, unsigned port, unsigned button,
                            bool pressed);
void ezcore_loop_clear_buttons(ezcore_loop *loop, unsigned port);
void ezcore_loop_set_analog(ezcore_loop *loop, unsigned port, unsigned stick,
                            unsigned axis, int16_t value);

/* Audio settings for the device the loop drives, 0..1 linear volume plus a mute
 * flag. Applied immediately to the open device and again before every frame, so
 * a fast-forward mute never outlives normal speed. Safe to call from any thread;
 * a loop with no device ignores it. */
void ezcore_loop_set_audio(ezcore_loop *loop, float volume, bool muted);

/* Control queue. Each call returns a token (0 means the queue was full) and
 * is applied on the loop thread between two frames. Wait with a timeout in
 * milliseconds; *result receives whether the core accepted the control. */
uint64_t ezcore_loop_control_pause(ezcore_loop *loop, bool paused);
uint64_t ezcore_loop_control_fast_forward(ezcore_loop *loop, uint32_t factor);
/* Slow motion: one frame every [divisor] frame periods, 1 = normal speed
 * (8 at most). Setting one of fast-forward / slow motion to a speed above
 * normal returns the other to normal, and the core is told the resulting
 * rate through GET_THROTTLE_STATE. */
uint64_t ezcore_loop_control_slow_motion(ezcore_loop *loop, uint32_t divisor);
uint64_t ezcore_loop_control_save(ezcore_loop *loop, void *out, size_t size);
uint64_t ezcore_loop_control_load(ezcore_loop *loop, const void *data, size_t size);
uint64_t ezcore_loop_control_reset(ezcore_loop *loop);
uint64_t ezcore_loop_control_cheat_reset(ezcore_loop *loop);
uint64_t ezcore_loop_control_cheat_set(ezcore_loop *loop, unsigned index,
                                        bool enabled, const char *code);
uint64_t ezcore_loop_control_option(ezcore_loop *loop, const char *key,
                                     const char *value);
/* Selects the device of one controller port on the loop thread, between two
 * frames, and reports whether the core took it: the runtime API
 * ezcore_set_controller_port_device, reached from the control channel the
 * app already uses (ezview's `port <n> <device>`). */
uint64_t ezcore_loop_control_port_device(ezcore_loop *loop, unsigned port,
                                          unsigned device);

/* Runs the core's option-visibility callback on the loop thread, between two
 * frames, and reports what it returned. A core registered that callback
 * because its options hide and show by context; running it anywhere but the
 * thread that runs frames would enter the core concurrently with a frame. */
uint64_t ezcore_loop_control_option_display(ezcore_loop *loop);

/* The loop driving [s], or NULL when the session runs without one. A host
 * call that enters the core must not do so concurrently with a loop's
 * frames; these two say whether the caller is already on the loop's thread. */
ezcore_loop *ezcore_session_loop(ezcore_session *s);
bool ezcore_loop_thread_is_current(ezcore_loop *loop);
bool ezcore_loop_control_wait(ezcore_loop *loop, uint64_t token,
                              uint32_t timeout_ms, bool *result);
bool ezcore_loop_stats(ezcore_loop *loop, ezcore_loop_statistics *out);

/* Audio: frames appended by the audio batch callback; drained by player. */
size_t ezcore_audio_drain(ezcore_session *s, int16_t *out, size_t frames);
size_t ezcore_audio_drain_copy(ezcore_session *s, int16_t *out,
                            size_t max_frames);
/* Current number of audio frames queued in the ring buffer. */
size_t ezcore_audio_pending(ezcore_session *s);

/* Save states (runtime-owned; local vault today, sync providers tomorrow).
 * All three require a loaded game and degrade to 0/false when the core
 * omits the entry points. */
size_t ezcore_serialize_size(ezcore_session *s);
bool ezcore_serialize(ezcore_session *s, void *out, size_t size);
bool ezcore_unserialize(ezcore_session *s, const void *data, size_t size);

/* Writes the battery save of a running game to disk if it changed since the
 * last call; the runtime's own loop does so on every pause and save state.
 * Only between two frames, on the thread that runs the core. Cores that save
 * by file are left alone: their files are complete once the game is closed. */
void ezcore_battery_flush(ezcore_session *s);

/* The per-game save directory the core was given through
 * RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY, inside the location passed to
 * ezcore_set_dirs. Cores that save by file (the SNES core writes <game>.srm)
 * put their files there, so a frontend backs up this folder, not one file
 * name it guessed. Returns NULL when no game is loaded or no save location
 * was configured -- the core was then answered with the working directory.
 * The string belongs to the session and lives until ezcore_unload. */
const char *ezcore_game_save_dir(ezcore_session *s);

/* Serialization quirks the core declared through
 * RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS and this host kept. Bit values
 * are libretro's RETRO_SERIALIZATION_QUIRK_*: INCOMPLETE (the state works for
 * save/load but not frame-exact netplay), MUST_INITIALIZE (the first size may
 * be 0), CORE_VARIABLE_SIZE and FRONT_VARIABLE_SIZE (the size may change
 * within a session).
 *
 * SINGLE_SESSION, ENDIAN_DEPENDENT and PLATFORM_DEPENDENT are never reported:
 * this host writes states to disk for a later session, possibly on another
 * machine, so a state carrying those quirks cannot be exported. The app must
 * refuse to save one rather than store bytes that would load as corruption.
 * Returns 0 for a session with no game, or a core that declared nothing. */
uint64_t ezcore_serialization_flags(ezcore_session *s);

/* --- Core Options & Capability Surface ---
 * The runtime stores deep copies of everything the core hands to
 * env_cb via the libretro environment calls below.  Strings originate
 * from the core (core-owned lifetimes) and are duplicated into
 * runtime-owned heap memory so they remain valid for the lifetime of
 * the session.  All out-pointers point into runtime-owned memory valid
 * until ezcore_unload or the next SET_CORE_OPTIONS* call. */

/* Number of core options registered by the loaded core (via
 * RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2 or SET_CORE_OPTIONS_INTL).
 * Returns 0 when none have been registered or the session is invalid. */
unsigned ezcore_get_core_option_count(ezcore_session *s);

/* Retrieve a core option by zero-based index.
 * On success, fills any non-NULL out-params with runtime-owned strings
 * (key, default_value, current value).  Returns false if the index is
 * out of range or the session is invalid. */
bool ezcore_get_core_option(ezcore_session *s, unsigned index,
                            const char **key, const char **default_value,
                            const char **value);

/* Whether the core currently wants option [index] shown. Cores hide and
 * show options by context (a renderer choice that only matters for one
 * backend), through SET_CORE_OPTIONS_DISPLAY or the callback they register
 * with SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK. An out-of-range index or a
 * NULL session is answered true: an option that does not exist is not a
 * hidden one, and the caller already learns it is missing from
 * ezcore_get_core_option. */
bool ezcore_get_core_option_visible(ezcore_session *s, unsigned index);

/* Runs the core's visibility callback, if it registered one, so it can
 * re-hide or re-show options after a value changed. Call it after
 * ezcore_set_core_option (and once after loading a game) and then re-read
 * ezcore_get_core_option_visible. Returns true when the core reports that
 * some option's visibility changed. */
bool ezcore_update_core_option_display(ezcore_session *s);

/* Set the current value of a core option by key.  The value is deep-copied
 * into runtime memory; the caller's string may be freed or reused afterwards.
 * Returns true when the key matched an existing option, false otherwise.
 * The core reads the value through RETRO_ENVIRONMENT_GET_VARIABLE; a value
 * that differs from the current one is reported to it once through
 * RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE.  Many cores read options only inside
 * retro_load_game, so set them after ezcore_load and before
 * ezcore_load_game for them to apply from the first frame. */
bool ezcore_set_core_option(ezcore_session *s, const char *key,
                            const char *value);

/* Number of input descriptors registered via
 * RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS.  Returns 0 when none or
 * the session is invalid. */
unsigned ezcore_get_input_descriptor_count(ezcore_session *s);

/* Retrieve an input descriptor by zero-based index.  On success fills any
 * non-NULL out-params.  Returns false if the index is out of range. */
bool ezcore_get_input_descriptor(ezcore_session *s, unsigned index,
                                 unsigned *port, unsigned *device,
                                 unsigned *desc_index, unsigned *id,
                                 const char **description);

/* Number of controller ports with info registered via
 * RETRO_ENVIRONMENT_SET_CONTROLLER_INFO.  Returns 0 when none or
 * the session is invalid. */
unsigned ezcore_get_controller_port_count(ezcore_session *s);

/* Number of device types the core registered for one port via
 * RETRO_ENVIRONMENT_SET_CONTROLLER_INFO.  Returns 0 when the port is out of
 * range, the core registered none, or the session is invalid. */
unsigned ezcore_get_controller_port_type_count(ezcore_session *s, unsigned port);

/* Retrieve one device type of one port.  On success fills any non-NULL
 * out-params; \c description is runtime-owned and valid for the session
 * lifetime.  Returns false if the port or the type index is out of range. */
bool ezcore_get_controller_port_type(ezcore_session *s, unsigned port,
                                     unsigned type_index, unsigned *id,
                                     const char **description);

/* Selects the device a port is treated as, exactly as libretro's
 * retro_set_controller_device does: [device] is a type id the core listed for
 * [port] through SET_CONTROLLER_INFO (RETRO_DEVICE_JOYPAD, a RETRO_DEVICE_*
 * class or a RETRO_DEVICE_SUBCLASS of one). The runtime forwards it to the
 * core's retro_set_controller_port_device when the core exports it, so a
 * light gun, paddle, mouse or analog pad the core publishes can actually be
 * chosen. Ports 0..3 are kept; the call returns false for another port, for a
 * NULL session and for a core without the entry point. Call it after
 * ezcore_load_game: a core sets its defaults while loading and would
 * overwrite an earlier choice. */
bool ezcore_set_controller_port_device(ezcore_session *s, unsigned port,
                                       unsigned device);

/* The device last selected for [port], or RETRO_DEVICE_NONE (0) when none was
 * selected yet, or for an out-of-range port or a NULL session. After a game
 * loads, a port with no selection runs as RETRO_DEVICE_JOYPAD. */
unsigned ezcore_get_controller_port_device(ezcore_session *s, unsigned port);

/* Number of memory-map descriptors registered via
 * RETRO_ENVIRONMENT_SET_MEMORY_MAPS.  Returns 0 when none or
 * the session is invalid. */
unsigned ezcore_get_memory_descriptor_count(ezcore_session *s);

/* Retrieve a memory-map descriptor by zero-based index.  On success fills
 * any non-NULL out-params.  The \c ptr field points into core-owned memory
 * (NOT copied by the runtime); all other fields are runtime-owned copies.
 * Returns false if the index is out of range. */
bool ezcore_get_memory_descriptor(ezcore_session *s, unsigned index,
                                  uint64_t *flags, void **ptr,
                                  size_t *offset, size_t *start,
                                  size_t *select, size_t *disconnect,
                                  size_t *len, const char **addrspace);

/* Legacy libretro SRAM access. Cores that register no memory-map descriptors
 * (or leave SAVE_RAM unflagged) still expose battery RAM here. Returns false
 * when the core lacks the optional entry points or the region is empty. */
bool ezcore_get_legacy_memory(ezcore_session *s, unsigned id,
                              void **ptr, size_t *size);

#ifdef __cplusplus
}
#endif

#endif /* EZCORE_RUNTIME_H */
