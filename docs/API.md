# ezCore C ABI Specification

> **Version:** 1.0
> **Date:** 2026-09-16
> **Header:** `runtime/include/ezcore_runtime.h`
> **Language:** C11 (pure C ABI)

---

## Overview

The ezCore runtime exports a pure C ABI that Flutter/Dart binds to via `dart:ffi`. The ABI is versioned (`EZCORE_ABI_VERSION`) and stable — once a function is exported, its signature never changes.

The runtime is written in C11 and its ABI is plain C. Dart never sees any
other language's types — the FFI bindings and the header are the whole
contract.

---

## ABI Version

```c
#define EZCORE_ABI_VERSION 1
```

When the ABI changes incompatibly, this number is bumped. The Flutter layer checks this at load time and refuses to run with an incompatible runtime.

---

## Types

### Opaque Session

```c
typedef struct ezcore_session ezcore_session;
```

An opaque handle to a loaded libretro core session. Created by `ezcore_load`, destroyed by `ezcore_unload`. All other functions take a session pointer.

### Pixel Format

The runtime always presents frames as XRGB8888 to the frontend. Cores that
request another format (`RETRO_PIXEL_FORMAT_0RGB1555`, `RETRO_PIXEL_FORMAT_RGB565`)
are converted internally (`runtime/src/runtime.c:128-140`). No pixel-format
constants are exported — the presentation format is fixed by the ABI, not
selectable. (Pixel-format selection is a P1b idea, tracked in the roadmap.)

### Error Buffer

```c
char err[256];
```

All functions that can fail take an error buffer. On failure, the buffer is filled with a human-readable error message. On success, the buffer is unchanged.

### Native Audio

```c
typedef struct ezcore_audio ezcore_audio;
```

An opaque handle to the process-wide playback device. Created by
`ezcore_audio_open`, destroyed by `ezcore_audio_close`.

`ezcore_audio_config` carries the core and device sample rates, channel count,
ring capacity, initial gain and mute state, and the backend choice.
`ezcore_audio_statistics` carries the frame counters, ring fill, resample ratio
and device state. `ezcore_audio_backend` is either `EZCORE_AUDIO_BACKEND_AUTO` for
the platform device or `EZCORE_AUDIO_BACKEND_NULL` for the test device; the run
loop also accepts `EZCORE_AUDIO_BACKEND_NONE` to run without opening one.

### Native Run Loop

```c
typedef struct ezcore_loop ezcore_loop;
```

An opaque handle to the runtime-owned run thread for one session. Created by
`ezcore_loop_start`, joined and destroyed by `ezcore_loop_stop`. The thread calls
`retro_run` paced by the audio device clock, or by a monotonic clock when no
device is open. Frames are published into a three-slot buffer where the newest
complete frame wins; a reader pins one slot until it releases it.

`ezcore_loop_config` selects the pacing rate and the frame-time histogram.
`ezcore_loop_statistics` carries frame counts, dropped frames, control counts,
device underruns, frame-time percentiles and the histogram, plus the core's
current `rotation` and the `fps` the loop is pacing at now -- the only source
of both when the picture is the runtime's own texture.

When a window is attached with `ezcore_video_attach`, the loop presents each
completed frame into it on the run thread (at most once per normal frame period
while fast-forwarding) and resizes the window when the core changes its picture
size. With no window attached it only publishes frames.

While a loop runs for a session, the desktop texture bridge publishes from the
loop's finished frame slots instead of reading the session's own buffer, and a
publish with no newer finished frame since the last one neither copies nor
marks the texture again. `dropped_frames` in `ezcore_loop_statistics` counts
frames the loop replaced before any reader pinned them, so the display never
got them; frames skipped on purpose while fast-forwarding are not counted, and
the counters are cumulative, so two snapshots give the loss between two
moments.

---

## Functions

### Lifecycle

#### `ezcore_abi_version`

```c
int ezcore_abi_version(void);
```

Returns `EZCORE_ABI_VERSION`. The Flutter layer calls this first to verify compatibility.

**Returns:** ABI version number (currently `1`).

---

#### `ezcore_set_dirs`

```c
void ezcore_set_dirs(const char *system_dir, const char *save_dir);
```

Sets host-owned content directories. Must be called before `ezcore_load` when cores need system/save paths (mupen64plus crashes without them).

**Parameters:**
- `system_dir` — path to system directory (BIOS, firmware, etc.)
- `save_dir` — path to save directory (save states, SRAM, etc.). Each game gets its own folder inside it, and the runtime uses it for battery saves too: see `ezcore_load_game` and `ezcore_game_save_dir`.

**Thread safety:** Not thread-safe. Call once at startup before any sessions are created.

---

#### `ezcore_set_save_carry_over`

```c
bool ezcore_set_save_carry_over(const char *const (*entries)[3], unsigned count);
```

Declares shared saves an older version kept in the system folder, so a game
that has none of its own starts from them. Each entry is `{dir, file, to}`:
the file `file` in the folder `dir` (relative to the system directory) is
copied to `to` in the game's own save folder (the folder
`ezcore_game_save_dir` returns) when that game has no copy yet. `to` may hold
`%s`, replaced by the content's file name without its extension.

The copy runs inside `ezcore_load_game`, after the game's battery archive is
restored and only into a folder that is empty, so a save the runtime restored
always wins over the shared one. The old file is copied, never moved or
changed, and an existing file is never overwritten. Every game may receive
the same copy: the shared file holds all games' saves and the core picks its
own out of it.

**Parameters:**
- `entries` — up to `EZCORE_SAVE_CARRY_OVER_MAX` entries, or NULL to clear
- `count` — number of entries

**Returns:** true when accepted; false when an entry is empty, too long, or
`count` is over the maximum (nothing is declared then).

**Thread safety:** Not thread-safe. Call before `ezcore_load`, like
`ezcore_set_dirs`.

---

#### `ezcore_game_save_dir_for`

```c
bool ezcore_game_save_dir_for(const char *content_path, char *out,
                              size_t out_len);
```

The folder a core gets for one game: `<save_dir>/<content stem>`, which is
what `RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY` answers once a game is loaded. It
is the runtime's own rule, so a caller that needs to place a file where the
core will look asks here instead of repeating the rule. Safe to call before
`ezcore_load_game`: it derives the path and creates nothing.

**Parameters:**
- `content_path` — the path the game is loaded from
- `out`, `out_len` — buffer for the path, NUL-terminated

**Returns:** true when a folder was named; false (nothing written) when no
save directory is configured or the path does not fit.

---

#### `ezcore_set_target_sample_rate`

```c
bool ezcore_set_target_sample_rate(unsigned rate);
```

Sets the rate this host's audio device runs at. The runtime reports it to any core that asks for the frontend's target sample rate
(`RETRO_ENVIRONMENT_GET_TARGET_SAMPLE_RATE`); the core then resamples to it instead of handing over its own hardware rate.

Answering that query is required, not cosmetic. A core that is refused falls back to its own clock — one real core reports
2097152 Hz, which no platform sink will open and which is roughly thirty-five thousand stereo frames per emulated frame
against a ring that holds 8192.

**Parameters:**
- `rate` — the device rate in Hz, `8000`..`192000`

**Returns:** `true` when the rate was accepted and stored, `false` when it is outside that range (the current rate is left
unchanged — the value is rejected, never clamped, because a caller passing `0` has a bug worth seeing).

**Thread safety:** Not thread-safe. Call before `ezcore_load_game`, since libretro asks while loading content.

---
#### `ezcore_set_language`

```c
void ezcore_set_language(unsigned language);
```

Sets the language a game's text should be in, as libretro's `RETRO_LANGUAGE_*` id (0 is English). The runtime answers
`RETRO_ENVIRONMENT_GET_LANGUAGE` with it; a game with no text in that language falls back to its own default.

**Thread safety:** Not thread-safe. Call before `ezcore_load_game`, since a core asks while loading content.

---

#### `ezcore_set_username`

```c
void ezcore_set_username(const char *name);
```

Sets the player's name, at most 63 bytes, answered to `RETRO_ENVIRONMENT_GET_USERNAME` for games that greet the player
or ask for a name. An empty string is a valid answer: the core then uses its own default. `NULL` is treated as empty.

**Thread safety:** Not thread-safe. Call before `ezcore_load_game`.

---

#### `ezcore_set_log_callback`

```c
void ezcore_set_log_callback(void (*cb)(int level, const char *msg, void *user),
                             void *user);
```

Installs one observer for every line the runtime and the loaded core emit: the libretro log interface, `RETRO_ENVIRONMENT_SET_MESSAGE`, and the runtime's own diagnostics (a refused hardware-render context, a battery save of the wrong size). Frontends that render a log pane, or a harness that writes a log file, read them here instead of parsing stderr — which a windowed process on Windows does not have at all.

`level` is the libretro `retro_log_level`: `0` debug, `1` info, `2` warn, `3` error. `msg` is a NUL-terminated line owned by the runtime and valid only during the call; copy it if you keep it. `user` is passed through unchanged.

The hook always observes, never replaces: the same lines still reach stderr whatever is installed. Passing `NULL` restores the previous behaviour exactly.

**Parameters:**
- `cb` — callback, or `NULL` to remove it
- `user` — opaque pointer handed to every call

**Thread safety:** Not thread-safe to install. The callback itself may run on any thread, including the run loop's, so it must tolerate concurrent calls and must not call back into the session (logging from inside a log callback recurses).

---

#### `ezcore_target_sample_rate`

```c
unsigned ezcore_target_sample_rate(void);
```

Returns the rate currently reported to cores that ask for the frontend target sample rate. Defaults to `48000`.

**Thread safety:** Not thread-safe.

---

#### `ezcore_load`

```c
ezcore_session *ezcore_load(const char *core_path, char *err, size_t err_len);
```

Loads a libretro core from disk. The core is dlopen'd with `RTLD_NOW | RTLD_LOCAL`. All required libretro symbols are resolved. The core's `retro_api_version` must return 1.

**Parameters:**
- `core_path` — path to the core shared library (`.so`/`.dylib`/`.dll`)
- `err` — error buffer (filled on failure)
- `err_len` — size of error buffer

**Returns:** Session pointer on success, `NULL` on failure.

**Errors:**
- `dlopen failed: <dlerror>` — core couldn't be loaded
- `core missing symbol: <sym>` — required libretro symbol not found
- `unsupported libretro API version` — core doesn't implement API v1

---

#### `ezcore_unload`

```c
void ezcore_unload(ezcore_session *s);
```

Unloads a core session. Calls `retro_deinit`, dlcloses the handle, and frees all associated resources (frame buffer, audio ring).

Battery-backed save RAM is copied out before `retro_unload_game` and written to
the session's `.srm` file (see `ezcore_load_game`); a core frees its save buffer
during teardown, so the copy has to happen first.

**Parameters:**
- `s` — session pointer (from `ezcore_load`)

**Thread safety:** Not thread-safe. Ensure no other thread is using the session.

---

#### `ezcore_init`

```c
bool ezcore_init(ezcore_session *s);
```

Initializes the core. Calls `retro_init`. Most cores don't need this explicitly (it's called during `retro_load_game`), but some cores require it for environment setup.

**Parameters:**
- `s` — session pointer

**Returns:** `true` on success, `false` on failure.

---

#### `ezcore_reset`

```c
void ezcore_reset(ezcore_session *s);
```

Soft-resets the currently loaded game (calls the core's `retro_reset`). A
no-op when no game is loaded or the core does not export `retro_reset`.

**Parameters:**
- `s` — session pointer

**Thread safety:** Not thread-safe. Call from the emulation thread; safe only
after `ezcore_load_game`.

---

### Game Loading

#### `ezcore_load_game`

```c
bool ezcore_load_game(ezcore_session *s, const char *rom_path,
                      const void *data, size_t size);
```

Loads a game into the core. The ROM data is passed as a memory buffer (not read from disk by the runtime). The core's `retro_load_game` is called with a `retro_game_info` struct.

**Parameters:**
- `s` — session pointer
- `rom_path` — path to the ROM file (for cores that need it)
- `data` — ROM data buffer (loaded by the Flutter layer)
- `size` — size of ROM data in bytes

**Returns:** `true` on success, `false` on failure.

**Battery saves:** on success the runtime derives `<save_dir>/<content basename>.srm`
and, if that file exists and its length matches the core's save RAM exactly,
copies it in before the first frame. `ezcore_unload` writes the region back, so
a battery save survives the session without the host asking. A file of the
wrong length is ignored rather than spliced into the core's memory; sessions
started without a save directory persist nothing.

A core that saves by file rather than through save RAM (the SNES core writes
its own `.srm` into the save directory) is covered too: every file it leaves in
its per-game folder is packed into that same battery file on unload, and
unpacked back before the core is loaded next time. See `ezcore_game_save_dir`.

**Note:** Several cores (e.g., mGBA) dereference the game info here and segfault if called before `retro_init`. The runtime handles this by calling `retro_init` first if not already done.

---

#### `ezcore_load_game_from_file`

```c
bool ezcore_load_game_from_file(ezcore_session *s, const char *rom_path,
                                size_t content_offset);
```

Loads a game from a file without reading it into the heap. The runtime maps the file read-only, starting at `content_offset` (0 for the whole file), and hands the core a view of the mapping, so memory costs the pages the core touches rather than the file size. A core that reports `need_fullpath` gets the path and no data, exactly as with `ezcore_load_game`. The mapping lives until `ezcore_unload`.

**Parameters:**
- `s` — session pointer
- `rom_path` — path to the content file
- `content_offset` — where the content starts inside the file (a disc's data track, a container header); 0 is the whole file

**Returns:** `true` on success, `false` when the file cannot be opened or mapped, or the core refuses the content.

**Thread safety:** Not thread-safe. Call from the emulation thread, after `ezcore_init`.

---

### Execution

#### `ezcore_run_frame`

```c
void ezcore_run_frame(ezcore_session *s);
```

Runs one frame of emulation. Calls `retro_run`. The video refresh callback updates the frame buffer, and the audio callback appends to the audio ring.

A core can ask the frontend to end the session: `RETRO_ENVIRONMENT_SHUTDOWN`, which ScummVM sends when its main loop returns. The runtime answers it, and from then on this call does nothing for that session -- the core is never entered again -- until a game is loaded into it anew. Read `ezcore_shutdown_requested` to close the game screen.

**Parameters:**
- `s` — session pointer

**Thread safety:** Not thread-safe. Call from a single emulation thread.

#### `ezcore_shutdown_requested`

```c
bool ezcore_shutdown_requested(ezcore_session *s);
```

Whether the core asked the frontend to shut the session down (`RETRO_ENVIRONMENT_SHUTDOWN`). True once the request was made, false again after a game loads. The host closes the game screen when it turns true; `ezcore_run_frame` already stops running the core, and the native run loop stops counting frames for it.

**Parameters:**
- `s` — session pointer

**Returns:** `true` after the core's request, `false` before it (and for a NULL session).

**Thread safety:** Safe from any thread; the flag is written on the emulation thread and read by the host.

---

### Introspection

#### `ezcore_core_name`

```c
const char *ezcore_core_name(ezcore_session *s);
```

Returns the core's library name (e.g., "Mesen", "Snes9x").

**Parameters:**
- `s` — session pointer

**Returns:** Core name string, or `"?"` if not available.

---

#### `ezcore_core_version`

```c
const char *ezcore_core_version(ezcore_session *s);
```

Returns the core's library version (e.g., "0.9.9").

**Parameters:**
- `s` — session pointer

**Returns:** Core version string, or `"?"` if not available.

---

#### `ezcore_system_geometry`

```c
void ezcore_system_geometry(ezcore_session *s, unsigned *w, unsigned *h,
                            double *fps);
```

Queries the system AV info for the currently loaded game. Returns base width, base height, and target FPS.

**Parameters:**
- `s` — session pointer
- `w` — output: base width in pixels (0 if no game loaded)
- `h` — output: base height in pixels (0 if no game loaded)
- `fps` — output: target frames per second (0 if no game loaded)

**Important:** Must only be called after `ezcore_load_game` succeeds. Several cores crash on pre-load AV queries.

**Following the core:** the values start from what the core reported through `retro_get_system_av_info` at load and are replaced whenever the core announces a change through `RETRO_ENVIRONMENT_SET_GEOMETRY` or `RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO` (a resolution switch, a PAL frame rate, overscan). `ezcore_reset` reads the core's report again.

---

#### `ezcore_aspect_ratio`

```c
void ezcore_aspect_ratio(ezcore_session *s, double *ratio);
```

The display aspect ratio the core last announced, or width divided by height when it announced none. `0.0` when no game is loaded.

---

#### `ezcore_current_fps`

```c
double ezcore_current_fps(ezcore_session *s);
```

The frame rate the core is running at right now, following mid-session changes; `0.0` when no game is loaded. The run loop paces on it.

---

#### `ezcore_rotation`

```c
unsigned ezcore_rotation(ezcore_session *s);
```

Rotation requested through `RETRO_ENVIRONMENT_SET_ROTATION`, in quarter turns counter-clockwise: 0 upright, 1 left, 2 upside down, 3 right. A frontend applies it to the displayed picture; the frame buffer keeps its own size. Cleared by `ezcore_reset`.

---

#### `ezcore_last_av_answers`

```c
typedef struct {
  bool overscan_asked;
  bool overscan;
  bool refresh_asked;
  float target_refresh_rate;
} ezcore_av_query_answers;

bool ezcore_last_av_answers(ezcore_session *s, ezcore_av_query_answers *out);
```

Copies what the core learned from the two questions the frontend owns
(`GET_OVERSCAN`, `GET_TARGET_REFRESH_RATE`). Returns false with `out` zeroed
when no game is loaded or the core has asked neither yet.

---
#### `ezcore_set_throttle`

```c
void ezcore_set_throttle(ezcore_session *s, ezcore_throttle_mode mode, float rate);
```

Sets the speed the frontend runs this session at, which the runtime reports to a core that asks through
`GET_FASTFORWARDING` and `GET_THROTTLE_STATE`. `mode` is one of `EZCORE_THROTTLE_NONE` (normal speed),
`EZCORE_THROTTLE_FRAME_STEPPING` (paused), `EZCORE_THROTTLE_FAST_FORWARD`, `EZCORE_THROTTLE_SLOW_MOTION` or
`EZCORE_THROTTLE_UNBLOCKED`, matching libretro's `RETRO_THROTTLE_*`. `rate` is frames per second; a negative or zero
rate is reported as 0 (no fixed rate). The run loop sets this itself from its pause, fast-forward and slow-motion
controls; a caller that runs frames without a loop sets it here.

---

#### `ezcore_last_fastforwarding_answer`

```c
bool ezcore_last_fastforwarding_answer(ezcore_session *s, bool *out);
```

Copies whether the core was last told it is being fast-forwarded (`GET_FASTFORWARDING`). Returns false with `out` set
to false when the core has not asked yet.

---

#### `ezcore_last_throttle_answer`

```c
typedef struct {
  unsigned mode;
  float rate;
} ezcore_throttle_state;

bool ezcore_last_throttle_answer(ezcore_session *s, ezcore_throttle_state *out);
```

Copies the mode and rate the core last received from `GET_THROTTLE_STATE`. Returns false with `out` zeroed when the
core has not asked yet.

---

#### `ezcore_sample_rate`

```c
double ezcore_sample_rate(ezcore_session *s);
```

Returns the audio sample rate from the core's AV timing. `0.0` when no game
is loaded. Follows `SET_SYSTEM_AV_INFO`, so a core that changes its rate
mid-session is reported at the new one.

**Parameters:**
- `s` — session pointer

**Thread safety:** Not thread-safe — the value is kept current on the
emulation thread, so read it from there.

---

### Input

#### `ezcore_set_button`

```c
void ezcore_set_button(ezcore_session *s, unsigned port,
                       unsigned button_id, bool pressed);
```

Sets one button's pressed state. `button_id` is a `RETRO_DEVICE_ID_JOYPAD_*`
value; `port` is the player index (0–3). Out-of-range values are ignored.

**Thread safety:** Not thread-safe. The state is read by `ezcore_run_frame`'s
input poll — the caller must serialise against it (the frontend routes input
through its emulation worker).

---

#### `ezcore_clear_buttons`

```c
void ezcore_clear_buttons(ezcore_session *s, unsigned port);
```

Clears all pressed buttons for one port (0–3). Out-of-range ports are ignored.

**Thread safety:** Not thread-safe — same serialisation duty as
`ezcore_set_button`.

#### `ezcore_set_analog`

```c
void ezcore_set_analog(ezcore_session *s, unsigned port, unsigned stick,
                       unsigned axis, int16_t value);
```

Sets one analog stick axis for a port (0–3). `stick` is 0 (left) or 1
(right), as `RETRO_DEVICE_INDEX_ANALOG_*`; `axis` is 0 (x) or 1 (y); `value`
is −32768…32767. Analog-button reads (pressure triggers, index
`RETRO_DEVICE_INDEX_ANALOG_BUTTON`) follow the digital button state: a pressed
button reads `0x7fff`. Out-of-range arguments are ignored.

**Thread safety:** Not thread-safe — same serialisation duty as
`ezcore_set_button`.

#### `ezcore_mouse_move`

```c
void ezcore_mouse_move(ezcore_session *s, int dx, int dy);
```

Adds relative mouse motion. Motion accumulates until the next
`ezcore_run_frame`, which hands the core one delta for the whole frame; every
read during that frame returns the same delta.

**Thread safety:** Not thread-safe — same serialisation duty as
`ezcore_set_button`.

#### `ezcore_set_mouse_button`

```c
void ezcore_set_mouse_button(ezcore_session *s, unsigned id, bool pressed);
```

Sets a mouse button, where `id` is a `RETRO_DEVICE_ID_MOUSE_*` value (`LEFT`,
`RIGHT`, `MIDDLE`, `WHEELUP`, …). Ids of 32 and above are ignored.

**Thread safety:** Not thread-safe — same serialisation duty as
`ezcore_set_button`.

#### `ezcore_set_key`

```c
void ezcore_set_key(ezcore_session *s, unsigned keycode, bool pressed,
                    uint32_t character, uint16_t modifiers);
```

Sets a keyboard key, where `keycode` is a `RETROK_*` value, `character` the
UTF-32 character typed (or 0) and `modifiers` the `RETROKMOD_*` bits. Updates
the polled key state and, when the core registered one through
`RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK`, calls its keyboard callback.
Keycodes of `RETROK_LAST` and above are ignored.

**Thread safety:** Not thread-safe; the keyboard callback runs inside this
call, on the caller's thread, so it must be the thread that runs frames.

#### `ezcore_set_pointer`

```c
void ezcore_set_pointer(ezcore_session *s, int16_t x, int16_t y, bool pressed);
```

Sets the pointer (touchscreen). `x` and `y` span the core's whole output,
−32767 (left/top) to 32767 (right/bottom).

**Thread safety:** Not thread-safe — same serialisation duty as
`ezcore_set_button`.

All input — buttons, sticks, mouse buttons and motion, keys and the pointer —
is released by `ezcore_reset` and by a successful `ezcore_load_game`.

---

### Video

#### `ezcore_frame_pixels`

```c
const uint32_t *ezcore_frame_pixels(ezcore_session *s, unsigned *w, unsigned *h);
```

Returns a pointer to the latest video frame. The frame is in XRGB8888 format (4 bytes per pixel, upper byte ignored).

**Parameters:**
- `s` — session pointer
- `w` — output: frame width in pixels
- `h` — output: frame height in pixels

**Returns:** Pointer to frame buffer, or `NULL` if no frame available.

**Lifetime:** The pointer is valid until the next `ezcore_run_frame` call. Copy the data if you need to retain it.

---

#### `ezcore_frame_size`

```c
void ezcore_frame_size(ezcore_session *s, unsigned *w, unsigned *h);
```

Returns the latest frame's dimensions in pixels. `0`/`0` when no frame has
been produced yet.

---

#### `ezcore_frame_pixels_copy`

```c
size_t ezcore_frame_pixels_copy(ezcore_session *s, uint8_t *out,
                                size_t out_size);
```

Copies the latest frame into `out` as RGBA bytes. `out` must be at least
`w * h * 4` bytes.

**Returns:** Bytes copied (`w * h * 4`), or `0` if no frame has been produced
yet.

**Thread safety:** Not thread-safe — reads the frame state `ezcore_run_frame`
writes; call from the emulation thread.

---

#### `ezcore_video_attach`

```c
bool ezcore_video_attach(ezcore_session *s, void *window, unsigned width,
                         unsigned height);
```

Attaches the `ANativeWindow` behind a Flutter `SurfaceProducer` surface to a
session and sets its buffers to `width` × `height` RGBA. Attach takes its own
reference to the window handle and keeps it valid until `ezcore_video_detach`,
which releases that reference; the caller's own reference is still the caller's
to release. Returns `false` when any argument is invalid or the window refuses
the geometry (a failed attach drops the reference it took).

---

#### `ezcore_video_detach`

```c
void ezcore_video_detach(ezcore_session *s);
```

Stops presenting into the window and releases the reference attach took. Waits
for an in-progress present to finish before releasing the handle. Safe to call
on a session that is not attached.

---

#### `ezcore_video_present`

```c
bool ezcore_video_present(ezcore_session *s);
```

Copies the session's latest frame into the attached window and posts it. Call
from the emulation thread after the frame is complete. When the frame's size
differs from the window's geometry, the geometry is set again first and the
change is counted in `geometry_changes`. Returns `false` when no window is
attached, no frame exists, the geometry is refused, or the window's buffer is
too small.

---

#### `ezcore_video_stats`

```c
bool ezcore_video_stats(ezcore_session *s, ezcore_video_statistics *out);
```

Reads the presentation counters (`presents`, `failed_presents`,
`geometry_changes`) and current geometry. Returns `false` when no window is
attached. The counters are safe to read while frames are presented.

---

#### `ezcore_video_blit_rows`

```c
bool ezcore_video_blit_rows(uint8_t *dst, size_t dst_stride,
                            const uint32_t *src, unsigned width,
                            unsigned height, bool bgra);
```

Copies XRGB8888 pixels into 32-bit rows of `dst_stride` bytes, setting alpha to
opaque. `bgra` selects B,G,R,A byte order instead of R,G,B,A. Returns `false`
on invalid arguments. This is the platform-neutral copy the Android bridge
uses and the host test verifies.

---

### Audio

#### `ezcore_audio_drain`

```c
size_t ezcore_audio_drain(ezcore_session *s, int16_t *out, size_t frames);
```

Drains audio frames from the ring buffer. Audio is stereo signed 16-bit PCM.

**Parameters:**
- `s` — session pointer
- `out` — output buffer (must hold `frames * 2` int16_t values)
- `frames` — number of frames to drain

**Returns:** Number of frames actually drained (may be less than requested if ring is empty).

**Thread safety:** Not thread-safe. The drain is an unsynchronised
`memcpy`/`memmove` on the session's ring buffer
(`runtime/src/runtime.c:433-443`); the caller must serialise against
`ezcore_run_frame`, which appends to the same ring.

---

#### `ezcore_audio_drain_copy`

```c
size_t ezcore_audio_drain_copy(ezcore_session *s, int16_t *out,
                               size_t max_frames);
```

Drains up to `max_frames` stereo s16 samples into `out` — the copy variant of
`ezcore_audio_drain`.

**Returns:** Frames drained; may be less than requested when the ring is
empty.

**Thread safety:** Not thread-safe — same unsynchronised ring access as
`ezcore_audio_drain`.

---

#### `ezcore_audio_pending`

```c
size_t ezcore_audio_pending(ezcore_session *s);
```

Returns the number of audio frames currently queued in the ring buffer.

**Thread safety:** Not thread-safe. Reads the ring's fill level without
synchronisation.

---

### Native audio device

The device is process-wide and shared by the active session. Opening it
attaches a lock-free ring to the libretro audio callbacks; a resampler and
dynamic rate control run on the device thread. The same implementation drives
every release target: miniaudio selects AAudio/OpenSL on Android, Core Audio
on iOS and macOS, WASAPI on Windows, and ALSA, PulseAudio or PipeWire on Linux.
`EZCORE_AUDIO_BACKEND_NULL` selects a silent device that runs at the requested
sample rate for deterministic tests.

#### `ezcore_audio_open`

```c
ezcore_audio *ezcore_audio_open(const ezcore_audio_config *config, char *err,
                                size_t err_len);
```

Opens and starts the playback device. `config` supplies the core and device
sample rates, channel count (two), ring capacity, initial volume, mute state
and backend. On failure `err` receives a human-readable reason.

**Returns:** An opaque device handle, or `NULL` on failure.

**Thread safety:** Call from the emulation thread before frames run.

---

#### `ezcore_audio_close`

```c
void ezcore_audio_close(ezcore_audio *audio);
```

Stops the device, detaches it from the libretro audio callbacks and frees its
buffers. Passing `NULL` is a no-op.

**Thread safety:** Call from the emulation thread after the core stops
producing audio.

---

#### `ezcore_audio_set_volume`

```c
void ezcore_audio_set_volume(ezcore_audio *audio, float volume);
```

Sets a linear gain in the range 0 to 1; values outside the range are clamped.
The change reaches the next device callback.

**Thread safety:** Safe to call while the device is running.

---

#### `ezcore_audio_set_muted`

```c
void ezcore_audio_set_muted(ezcore_audio *audio, bool muted);
```

Mutes or unmutes playback. Muted callbacks still consume core audio and keep
the device clock running.

**Thread safety:** Safe to call while the device is running.

---

#### `ezcore_audio_stats`

```c
bool ezcore_audio_stats(ezcore_audio *audio, ezcore_audio_stats *out);
```

Copies the device counters into `out`: frames written by the core, frames
played, underruns, overruns, buffered frames, ring fill fraction, current
resample ratio, volume, mute state, the device sample rate and whether the
device is running.

**Returns:** `false` when either argument is `NULL`, otherwise `true`.

**Thread safety:** Safe to call while the device is running; the counters are
atomic snapshots, not a single instant across all fields.

---

### Native Run Loop

#### `ezcore_loop_start`

```c
ezcore_loop *ezcore_loop_start(ezcore_session *s, const ezcore_loop_config *config,
                               char *err, size_t err_len);
```

Starts one run thread for a loaded session. `config` may be `NULL` for defaults
(60 Hz pacing, 64 histogram buckets over 40 ms); a `target_fps` of zero uses the
core's reported rate. A session can have only one run loop at a time.

When no audio device is open yet, the loop opens the runtime's own device at the
core's sample rate and the host target rate, keeps it for the session, and
closes it when the loop stops. That device consumes the core's audio callbacks
and its clock paces the frames. `config->audio_backend` selects the platform
device (`EZCORE_AUDIO_BACKEND_AUTO`), the silent device for tests
(`EZCORE_AUDIO_BACKEND_NULL`) or no device at all
(`EZCORE_AUDIO_BACKEND_NONE`, which keeps pacing on the wall clock). A device
another caller opened first is reused and left open.

**Returns:** the loop handle, or `NULL` with a message in `err`.

#### `ezcore_loop_stop`

```c
void ezcore_loop_stop(ezcore_loop *loop);
```

Asks the thread to stop, joins it and frees the loop. Safe after the session's
core has crashed only if the loop thread is still alive.

#### `ezcore_loop_stop_within`

```c
bool ezcore_loop_stop_within(ezcore_loop *loop, uint32_t timeout_ms);
```

Like `ezcore_loop_stop`, for a caller that must not wait forever: a damaged
game can keep a core inside one frame for good.

**Returns:** `true` when the loop ended and was freed. `false` when the core did
not finish its frame in time; its sound is muted, but its thread still uses the
loop, the session and the core. Do not touch any of them again, and do not load
that core a second time in the same process.

#### `ezcore_loop_frame`

```c
const uint32_t *ezcore_loop_frame(ezcore_loop *loop, unsigned *w, unsigned *h);
```

Pins and returns the newest complete XRGB8888 frame, with its dimensions in
`w` and `h`. Returns `NULL` before the first frame or while another frame is
pinned.

**Thread safety:** Safe to call from the drawing thread. The pinned slot is not
overwritten until `ezcore_loop_frame_release`.

#### `ezcore_loop_frame_release`

```c
void ezcore_loop_frame_release(ezcore_loop *loop);
```

Releases the pinned frame. Never keep the pointer from `ezcore_loop_frame` past
this call.

#### `ezcore_loop_set_button`

```c
void ezcore_loop_set_button(ezcore_loop *loop, unsigned port, unsigned button,
                            bool pressed);
```

Writes one RetroPad button state into an atomic slot. The run thread copies it
into the session before the next `retro_run`, so the caller does not wait for a
frame. `port` is 0-3 and `button` is a `RETRO_DEVICE_ID_JOYPAD_*` value.

#### `ezcore_loop_clear_buttons`

```c
void ezcore_loop_clear_buttons(ezcore_loop *loop, unsigned port);
```

Clears every button on one port through the same atomic slot.

#### `ezcore_loop_set_analog`

```c
void ezcore_loop_set_analog(ezcore_loop *loop, unsigned port, unsigned stick,
                            unsigned axis, int16_t value);
```

Writes one analog axis into an atomic slot. `stick` is 0 (left) or 1 (right),
`axis` is 0 (x) or 1 (y), and `value` is -32768 to 32767.

#### `ezcore_loop_set_audio`

```c
void ezcore_loop_set_audio(ezcore_loop *loop, float volume, bool muted);
```

Sets the linear gain (0 to 1, clamped) and the mute flag for the device the loop
drives. The change reaches the open device at once and is re-applied before every
frame, so fast-forward muting is transient and never outlives normal speed. A
loop with no device ignores it.

**Thread safety:** Safe to call from any thread while the loop runs.

#### `ezcore_loop_control_pause`

```c
uint64_t ezcore_loop_control_pause(ezcore_loop *loop, bool paused);
```

Queues a pause or resume to be applied between frames. Returns a token, or 0 if
the queue is full.

#### `ezcore_loop_control_fast_forward`

```c
uint64_t ezcore_loop_control_fast_forward(ezcore_loop *loop, uint32_t factor);
```

Queues a fast-forward factor of 1-8. The loop runs that many frames per audio
period and mutes device audio until normal speed resumes.

#### `ezcore_loop_control_slow_motion`

```c
uint64_t ezcore_loop_control_slow_motion(ezcore_loop *loop, uint32_t divisor);
```

Queues slow motion: one frame every `divisor` frame periods, 1 (normal speed) to
8. Setting fast-forward or slow motion above normal speed returns the other to
normal, and the core is told the resulting rate through `GET_THROTTLE_STATE`.

#### `ezcore_loop_control_save`

```c
uint64_t ezcore_loop_control_save(ezcore_loop *loop, void *out, size_t size);
```

Queues a save state. The run thread writes the state into `out` between frames;
the caller keeps ownership of that buffer and must not read it before the token
has completed.

#### `ezcore_loop_control_load`

```c
uint64_t ezcore_loop_control_load(ezcore_loop *loop, const void *data, size_t size);
```

Queues a save state to load. The bytes are copied when the control is queued, so
the caller may free them immediately.

#### `ezcore_loop_control_reset`

```c
uint64_t ezcore_loop_control_reset(ezcore_loop *loop);
```

Queues a soft reset between frames.

#### `ezcore_loop_control_cheat_reset`

```c
uint64_t ezcore_loop_control_cheat_reset(ezcore_loop *loop);
```

Queues a cheat reset between frames.

#### `ezcore_loop_control_cheat_set`

```c
uint64_t ezcore_loop_control_cheat_set(ezcore_loop *loop, unsigned index,
                                        bool enabled, const char *code);
```

Queues one cheat code. The code string is copied when queued.

#### `ezcore_loop_control_option`

```c
uint64_t ezcore_loop_control_option(ezcore_loop *loop, const char *key,
                                     const char *value);
```

Queues a core option change. Both strings are copied when queued. The control
succeeds only when the loaded core registered that option.

#### `ezcore_loop_control_option_display`

```c
uint64_t ezcore_loop_control_option_display(ezcore_loop *loop);
```

Queues a run of the core's option-visibility callback on the loop thread,
between two frames, and its result reports what the callback returned. A
core registers that callback because its options hide and show by context;
entering the core anywhere but the frame thread would race a frame.

#### `ezcore_loop_control_port_device`

```c
uint64_t ezcore_loop_control_port_device(ezcore_loop *loop, unsigned port,
                                          unsigned device);
```

Queues a port-device selection (`ezcore_set_controller_port_device`) on the
loop thread, between two frames, and returns its token. The result reports
whether the core took it. `port` outside 0–3 returns 0 and queues nothing.

#### `ezcore_session_loop`

```c
ezcore_loop *ezcore_session_loop(ezcore_session *s);
```

The loop driving `s`, or NULL when the session runs without one. A host
call that enters the core must not do so concurrently with a loop's frames.

#### `ezcore_loop_thread_is_current`

```c
bool ezcore_loop_thread_is_current(ezcore_loop *loop);
```

Whether the caller is already on the loop's run thread, where entering the
core directly is safe (it is between frames there).

#### `ezcore_loop_control_wait`

```c
bool ezcore_loop_control_wait(ezcore_loop *loop, uint64_t token,
                              uint32_t timeout_ms, bool *result);
```

Waits up to `timeout_ms` for a queued control to be applied and writes whether
the core accepted it to `result`. Returns `false` on an unknown token or a
timeout.

#### `ezcore_loop_stats`

```c
bool ezcore_loop_stats(ezcore_loop *loop, ezcore_loop_statistics *out);
```

Copies a consistent statistics snapshot: frames run, frames dropped when every
buffer slot was ready, controls applied and pending, device underruns, the last,
mean, median, 95th and 99th percentile and maximum frame times, the frame
histogram, and the core's serialized state size in bytes together with whether
an audio device is open. The state size is queried on the loop thread, so a
host can size a save-state buffer before queueing `ezcore_loop_control_save`
without racing `retro_run`. Returns `false` when either argument is `NULL`.
Safe to poll at any rate.

---

### Cheats

#### `ezcore_cheat_reset`

```c
void ezcore_cheat_reset(ezcore_session *s);
```

Resets all cheats. Calls `retro_cheat_reset` when the core exports it;
otherwise this is a safe no-op.

**Parameters:**
- `s` — session pointer

---

#### `ezcore_cheat_set`

```c
bool ezcore_cheat_set(ezcore_session *s, unsigned index, bool enabled,
                      const char *code);
```

Attempts to set a cheat code. Calls `retro_cheat_set` when the core exports it.
The libretro hook has no return value, so this does not validate the code or
confirm that the core applied its effect.

**Parameters:**
- `s` — session pointer
- `index` — cheat slot index (0-based)
- `enabled` — whether the cheat is active
- `code` — cheat code string (GameShark/Action Replay format)

**Returns:** `true` when a non-null code was dispatched to an available core
hook; `false` when the runtime cannot dispatch it (for example, a missing core
hook or null code). It does not indicate code validity.

---

### Save States

#### `ezcore_serialize_size`

```c
size_t ezcore_serialize_size(ezcore_session *s);
```

Returns the size of the save state in bytes. Calls `retro_serialize_size`.

**Parameters:**
- `s` — session pointer

**Returns:** Size in bytes, or 0 if save states are not supported or no game is loaded.

---

#### `ezcore_serialize`

```c
bool ezcore_serialize(ezcore_session *s, void *out, size_t size);
```

Serializes the current state to a buffer. Calls `retro_serialize`.

**Parameters:**
- `s` — session pointer
- `out` — output buffer (must be at least `ezcore_serialize_size` bytes)
- `size` — size of output buffer

**Returns:** `true` on success, `false` on failure.

**Note:** The bytes are opaque — the frontend never interprets them. They are stored as-is and passed to `ezcore_unserialize` later.

---

#### `ezcore_unserialize`

```c
bool ezcore_unserialize(ezcore_session *s, const void *data, size_t size);
```

Restores a previously saved state. Calls `retro_unserialize`.

**Parameters:**
- `s` — session pointer
- `data` — save state data (from `ezcore_serialize`)
- `size` — size of data in bytes

**Returns:** `true` on success, `false` on failure.

---

#### `ezcore_battery_flush`

```c
void ezcore_battery_flush(ezcore_session *s);
```

Writes the battery save of a running game to the save directory, if it changed since the last call. A host that runs frames itself calls this when it pauses and before it takes a save state; the runtime's own loop does both. Without it the save is written only when the session is unloaded.

**Parameters:**
- `s` — session pointer

**Note:** Cores that save by file are left alone: their files are complete only once the game is closed.

---

#### `ezcore_serialization_flags`

```c
uint64_t ezcore_serialization_flags(ezcore_session *s);
```

Serialization quirks the core declared through
`RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS` and this host kept, as libretro's
`RETRO_SERIALIZATION_QUIRK_*` bits.

The quirks call is two-way: the core sends the flags it wants and the frontend
keeps the ones it can honour, clearing the rest in the same buffer. This host
writes states to disk for a later session, possibly on another machine, so it
keeps `INCOMPLETE`, `MUST_INITIALIZE`, `CORE_VARIABLE_SIZE` and
`FRONT_VARIABLE_SIZE`, and clears `SINGLE_SESSION`, `ENDIAN_DEPENDENT` and
`PLATFORM_DEPENDENT`. A state carrying one of the cleared three cannot be
exported: it would load as corruption in another session, byte order or
platform. The app refuses to save such a state rather than store it.

The same session answers `RETRO_ENVIRONMENT_GET_SAVESTATE_CONTEXT` with
`RETRO_SAVESTATE_CONTEXT_NORMAL`, the context of a state written to disk, so a
core leaves pointers and host-specific layout out of its state.

**Parameters:**
- `s` — session pointer

**Returns:** the kept flags, or 0 when no game is loaded or the core declared
nothing.

---

#### `ezcore_game_save_dir`

```c
const char *ezcore_game_save_dir(ezcore_session *s);
```

The per-game folder the core was given through
`RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY`, inside the location passed to
`ezcore_set_dirs`. Cores that save by file (the SNES core writes `<game>.srm`)
put their files there, so a frontend backs up this folder instead of guessing a
file name. The folder's files are packed into the same battery file the
memory-interface save uses when the session unloads, and unpacked before the
next load.

**Parameters:**
- `s` — session pointer

**Returns:** the path, owned by the session and valid until `ezcore_unload`,
or `NULL` when no game is loaded or no save location was configured (the core
was then answered with the working directory).

---

## Core Options & Capability Surface

The runtime deep-copies every string the core supplies via the libretro
environment calls (`RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2`,
`SET_CORE_OPTIONS_INTL`, `SET_INPUT_DESCRIPTORS`, `SET_CONTROLLER_INFO`,
`SET_MEMORY_MAPS`).  The host-owned copies persist until `ezcore_unload`
or the next `SET_CORE_OPTIONS*` call.  All out-pointer parameters return
pointers into runtime-owned memory — do **not** free them.

### Core Options

#### `ezcore_get_core_option_count`

```c
unsigned ezcore_get_core_option_count(ezcore_session *s);
```

Returns the number of core options registered by the loaded core via
`RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2` or `SET_CORE_OPTIONS_INTL`.

**Parameters:**
- `s` — session pointer

**Returns:** Option count (0 when none registered or `s` is invalid).

#### `ezcore_get_core_option`

```c
bool ezcore_get_core_option(ezcore_session *s, unsigned index,
                            const char **key, const char **default_value,
                            const char **value);
```

Retrieves a stored core option by zero-based index.  The `value` field is
the current selection (initialised to `default_value` when the option is
registered, then changed by `ezcore_set_core_option`).

**Parameters:**
- `s` — session pointer
- `index` — zero-based option index
- `key` — output: option key
- `default_value` — output: default value for the option
- `value` — output: current value (may differ from default after
  `ezcore_set_core_option`)

**Returns:** `true` on success, `false` if the index is out of range or
`s` is invalid.

#### `ezcore_set_core_option`

```c
bool ezcore_set_core_option(ezcore_session *s, const char *key,
                            const char *value);
```

Sets the current value of a core option identified by `key`.  The new
value is deep-copied into runtime memory; the caller's `value` pointer
may be freed or reused immediately after the call returns.

**Parameters:**
- `s` — session pointer
- `key` — option key (must match a registered option)
- `value` — new value string

**Returns:** `true` when `key` matched a registered option, `false`
otherwise (including when `s` or `key` is NULL).

#### `ezcore_get_core_option_visible`

```c
bool ezcore_get_core_option_visible(ezcore_session *s, unsigned index);
```

Whether the core currently wants option `index` shown. Cores hide and
show options by context through `SET_CORE_OPTIONS_DISPLAY` or the
callback they register with `SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK`;
a hidden option keeps its stored value and is only hidden.

**Parameters:**
- `s` — session pointer
- `index` — zero-based option index

**Returns:** `true` when the option is visible, and also for an
out-of-range index or a NULL session (a missing option is not a hidden
one; `ezcore_get_core_option` reports the miss).

#### `ezcore_update_core_option_display`

```c
bool ezcore_update_core_option_display(ezcore_session *s);
```

Runs the core's visibility callback, if it registered one, so it can
re-hide or re-show options after a value changed. Call it after
`ezcore_set_core_option` (the runtime also runs it there) and once
after loading a game, then re-read `ezcore_get_core_option_visible`.
When the session runs on the runtime-owned loop from another thread,
the call is queued to the loop, so the callback always runs on the
thread that runs frames.

**Parameters:**
- `s` — session pointer

**Returns:** `true` when the core reports that some option's
visibility changed, `false` otherwise.

### Input Descriptors

#### `ezcore_get_input_descriptor_count`

```c
unsigned ezcore_get_input_descriptor_count(ezcore_session *s);
```

Returns the number of input descriptors registered via
`RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS`.  Returns 0 when none or
`s` is invalid.

#### `ezcore_get_input_descriptor`

```c
bool ezcore_get_input_descriptor(ezcore_session *s, unsigned index,
                                 unsigned *port, unsigned *device,
                                 unsigned *desc_index, unsigned *id,
                                 const char **description);
```

Retrieves a stored input descriptor by zero-based index.  Any of the
out-params may be NULL (skipped).  The `description` pointer is
runtime-owned (do not free).

**Returns:** `true` on success, `false` if the index is out of range.

### Controller Info

#### `ezcore_get_controller_port_count`

```c
unsigned ezcore_get_controller_port_count(ezcore_session *s);
```

Returns the number of controller ports with info registered via
`RETRO_ENVIRONMENT_SET_CONTROLLER_INFO`.  Returns 0 when none or
`s` is invalid.

#### `ezcore_get_controller_port_type_count`

```c
unsigned ezcore_get_controller_port_type_count(ezcore_session *s, unsigned port);
```

Returns the number of device types the core registered for one port via
`RETRO_ENVIRONMENT_SET_CONTROLLER_INFO`.  Returns 0 when the port is out of
range, the core registered none, or `s` is invalid.

A port count of 1 tells you a core has ports, not which devices they accept.
This is the first half of that answer.

#### `ezcore_get_controller_port_type`

```c
bool ezcore_get_controller_port_type(ezcore_session *s, unsigned port,
                                     unsigned type_index, unsigned *id,
                                     const char **description);
```

Retrieves one device type of one port.  On success fills any non-NULL
out-params.  `description` is runtime-owned and valid for the session
lifetime (do not free).

**Returns:** `true` on success, `false` if the port or the type index is out
of range.

Iterate `port` over `0..ezcore_get_controller_port_count` and `type_index`
over `0..ezcore_get_controller_port_type_count` to enumerate every device a
core accepts on every port — `RETRO_DEVICE_JOYPAD`, `RETRO_DEVICE_MOUSE`,
`RETRO_DEVICE_LIGHTGUN` and the rest.  This is what a frontend needs to offer
the right control scheme per port, and it is the prerequisite for P3's
non-joypad device support: until a core's declared capabilities were readable,
a frontend could only assume every port is a joypad.

#### `ezcore_set_controller_port_device`

```c
bool ezcore_set_controller_port_device(ezcore_session *s, unsigned port,
                                       unsigned device);
```

Selects the device a port is treated as, exactly as libretro's
`retro_set_controller_port_device` does: `device` is a type id the core listed
for `port` through `SET_CONTROLLER_INFO` (`RETRO_DEVICE_JOYPAD`, a
`RETRO_DEVICE_*` class or a `RETRO_DEVICE_SUBCLASS` of one). The runtime
forwards it to the core when the core exports that entry point, so a light
gun, paddle, mouse or analog pad the core publishes can actually be chosen.
Ports 0–3 are kept.

Call it after `ezcore_load_game`: a core sets its defaults while loading, and
the runtime re-sends every port's device after the load anyway (a plain joypad
for a port with no choice).

**Returns:** `true` when the core took it, `false` for a NULL session, a port
outside 0–3, no loaded game, or a core without the entry point.

#### `ezcore_get_controller_port_device`

```c
unsigned ezcore_get_controller_port_device(ezcore_session *s, unsigned port);
```

The device last selected for `port`, or `RETRO_DEVICE_NONE` (0) when none was
selected yet, or for an out-of-range port or a NULL session. After a game
loads, a port with no selection runs as `RETRO_DEVICE_JOYPAD`.

### Memory Map

#### `ezcore_get_memory_descriptor_count`

```c
unsigned ezcore_get_memory_descriptor_count(ezcore_session *s);
```

Returns the number of memory-map descriptors registered via
`RETRO_ENVIRONMENT_SET_MEMORY_MAPS`.  Returns 0 when none or `s` is
invalid.

#### `ezcore_get_memory_descriptor`

```c
bool ezcore_get_memory_descriptor(ezcore_session *s, unsigned index,
                                  uint64_t *flags, void **ptr,
                                  size_t *offset, size_t *start,
                                  size_t *select, size_t *disconnect,
                                  size_t *len, const char **addrspace);
```

Retrieves a stored memory descriptor by zero-based index.  The `ptr`
field aliases core-owned memory (valid for the session lifetime); all
other out-params copy runtime-owned metadata.  Any out-param may be
NULL.

**Returns:** `true` on success, `false` if the index is out of range.

#### `ezcore_get_legacy_memory`

```c
bool ezcore_get_legacy_memory(ezcore_session *s, unsigned id,
                              void **ptr, size_t *size);
```

Fallback for cores with no `SAVE_RAM`-flagged memory-map descriptor: reads the
legacy `retro_get_memory_data`/`retro_get_memory_size` entry points for the
requested libretro memory id. The returned pointer aliases core-owned memory
valid for the session lifetime. Empty regions and cores without the optional
entry points return `false`.

**Returns:** `true` when a non-empty legacy memory region is available.

---

## Error Handling

All functions that can fail follow one of two patterns:

1. **Return NULL/false** — the function returns a null pointer or false, and the error buffer is filled
2. **Return 0** — the function returns 0 (size_t) indicating failure

The Flutter layer checks all return values and surfaces errors to the user.

---

## Thread Safety

| Function | Thread Safety |
|---|---|
| `ezcore_abi_version` | Thread-safe |
| `ezcore_set_dirs` | Not thread-safe (call once at startup) |
| `ezcore_set_target_sample_rate` | Not thread-safe (call before `ezcore_load_game`) |
| `ezcore_target_sample_rate` | Not thread-safe |
| `ezcore_set_language` | Not thread-safe (call before `ezcore_load_game`) |
| `ezcore_set_username` | Not thread-safe (call before `ezcore_load_game`) |
| `ezcore_set_log_callback` | Not thread-safe to install (the callback may run on any thread) |
| `ezcore_load` | Not thread-safe |
| `ezcore_unload` | Not thread-safe |
| `ezcore_init` | Not thread-safe |
| `ezcore_load_game` | Not thread-safe |
| `ezcore_run_frame` | Not thread-safe (single emulation thread) |
| `ezcore_core_name` | Thread-safe (read-only) |
| `ezcore_core_version` | Thread-safe (read-only) |
| `ezcore_system_geometry` | Not thread-safe (call from emulation thread) |
| `ezcore_aspect_ratio` | Not thread-safe (call from emulation thread) |
| `ezcore_current_fps` | Not thread-safe (call from emulation thread) |
| `ezcore_rotation` | Not thread-safe (call from emulation thread) |
| `ezcore_last_av_answers` | Not thread-safe (call from emulation thread) |
| `ezcore_set_throttle` | Not thread-safe (call from the thread that runs frames) |
| `ezcore_last_fastforwarding_answer` | Not thread-safe (call from emulation thread) |
| `ezcore_last_throttle_answer` | Not thread-safe (call from emulation thread) |
| `ezcore_frame_pixels` | Not thread-safe (call from emulation thread) |
| `ezcore_audio_drain` | Not thread-safe (serialise against `ezcore_run_frame`) |
| `ezcore_reset` | Not thread-safe (emulation thread) |
| `ezcore_sample_rate` | Not thread-safe (emulation thread — queries the core) |
| `ezcore_set_button` | Not thread-safe (emulation thread) |
| `ezcore_clear_buttons` | Not thread-safe (emulation thread) |
| `ezcore_frame_size` | Not thread-safe (emulation thread) |
| `ezcore_frame_pixels_copy` | Not thread-safe (emulation thread) |
| `ezcore_video_attach` | Not thread-safe (call before the session runs) |
| `ezcore_video_detach` | Not thread-safe (call after the session stops) |
| `ezcore_video_present` | Not thread-safe (emulation thread) |
| `ezcore_video_stats` | Thread-safe (snapshot behind a lock) |
| `ezcore_video_blit_rows` | Thread-safe (operates on caller buffers) |
| `ezcore_audio_drain_copy` | Not thread-safe (serialise against `ezcore_run_frame`) |
| `ezcore_audio_pending` | Not thread-safe (emulation thread) |
| `ezcore_cheat_reset` | Not thread-safe |
| `ezcore_cheat_set` | Not thread-safe |
| `ezcore_serialize_size` | Not thread-safe |
| `ezcore_serialize` | Not thread-safe |
| `ezcore_battery_flush` | Not thread-safe |
| `ezcore_unserialize` | Not thread-safe |
| `ezcore_get_core_option_count` | Not thread-safe (reads session-owned storage) |
| `ezcore_get_core_option` | Not thread-safe (reads session-owned storage) |
| `ezcore_set_core_option` | Not thread-safe (mutates session-owned storage) |
| `ezcore_get_input_descriptor_count` | Not thread-safe (reads session-owned storage) |
| `ezcore_get_input_descriptor` | Not thread-safe (reads session-owned storage) |
| `ezcore_get_controller_port_count` | Not thread-safe (reads session-owned storage) |
| `ezcore_get_memory_descriptor_count` | Not thread-safe (reads session-owned storage) |
| `ezcore_get_memory_descriptor` | Not thread-safe (reads session-owned storage) |
| `ezcore_get_legacy_memory` | Not thread-safe (aliases core-owned memory) |

**Typical usage:** One thread owns the session and runs `ezcore_run_frame` in a loop. Everything else — audio drain, input, cheats, save states — happens on that thread, or between frames with the caller serialising. The runtime has no internal locks; the frontend owns the concurrency.

---

## Memory Management

- The runtime owns all memory associated with a session
- The frontend never frees runtime-allocated memory
- Frame buffers and audio rings are freed by `ezcore_unload`
- Save state buffers are owned by the frontend (allocated before `ezcore_serialize`)

---

## Future ABI Extensions

When new features are added, the ABI version is bumped and new functions are appended. Existing functions never change signature.

Planned for ABI v2:
- `ezcore_get_log` — retrieve core log messages
- `ezcore_get_perf` — performance counters (frame time, audio latency)
- per-game core options (GL-renderer cores currently need them)
