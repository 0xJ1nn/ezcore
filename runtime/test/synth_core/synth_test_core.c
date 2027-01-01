// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* synth_test_core.c — deterministic synthetic libretro core.
 *
 * NOT a real emulator. A minimal libretro ABI citizen used to verify
 * the ezCore runtime's input, reset, audio, frame, and lifecycle paths
 * without needing copyrighted ROMs.
 *
 *   - 256x240 @ 60fps, stereo s16 @ 44100 Hz
 *   - Requests XRGB8888 pixel format from the host
 *   - Frame: R channel = frame_counter & 0xFF, G = (frame_counter/2) & 0x3F,
 *     B increments every 16 frames -- except the 64x48 block at (192, 96),
 *     which lights up only while a joypad button is held, so a play check
 *     sees a reaction to input rather than the picture's own animation
 *   - Audio: a quiet 440 Hz tone at 0x1000/32768 amplitude plus
 *     (button_state & 0x00FF)/32768 -- deterministic, so button presses are
 *     verifiable in the audio output, and the output is a real tone rather
 *     than a DC level (a constant sample carries no sound a listener hears,
 *     and the play harness measures the sound, not the offset)
 *   - Reset: zeroes frame_counter, audio_sample_counter
 *   - Green high bits expose optional cheat-hook dispatch to the test
 *   - Serialize: 16-byte state blob
 *
 * Build variants: EZCORE_SYNTH_NO_CHEAT / _NO_CHEAT_RESET / _NO_CHEAT_SET
 * drop the optional cheat entry points. EZCORE_SYNTH_ALL_PORTS switches the
 * input path to poll buttons 0 and 9 on all four ports and packs the result
 * into one byte (bit N = port N button 0, bit 4+N = port N button 9) XORed
 * into the audio sample, so a single sample shows every port's state. The
 * default build keeps the original per-bit port-0 behaviour unchanged.
 * EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD exposes save RAM and clears it in
 * retro_unload_game, the way mGBA frees its savedata there.
 */
#include <stdint.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#ifndef _WIN32
#include <pthread.h>
#include <sys/stat.h>
#else
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <direct.h>
#endif
#include <time.h>

#include "libretro.h"

#define WIDTH 256
#define HEIGHT 240
#define FPS 60.0
#define SAMPLE_RATE 44100.0
#define FRAME_CAP (WIDTH * HEIGHT)
#define AUDIO_FRAMES_PER_RUN 480
/* The tone the synthetic core's audio is carried on. */
#define TONE_HZ 440.0
#define TONE_AMPLITUDE 1024.0
#define CHEAT_RESET_MARK 0x40u
#define CHEAT_SET_MARK 0x80u

struct synth_state {
    uint32_t frame_counter;
    uint32_t button_state;
    uint32_t audio_sample_counter;
    uint32_t magic; /* sentinel: 0x53594E54 "SYNT" */
};

static struct synth_state g_state = {0, 0, 0, 0x53594E54};
static bool g_cheat_reset_seen;
#if defined(EZCORE_SYNTH_CONTROLLER_INFO)
/* EZCORE_SYNTH_CONTROLLER_INFO publishes two ports with several devices each
 * and records what the host selects through retro_set_controller_port_device,
 * so a test proves a published device type can actually be chosen. */
static unsigned g_port_device[4];
static unsigned g_port_echo;
static bool g_loaded_once;
#endif
#if defined(EZCORE_SYNTH_LAZY_SAVE)
/* Some cores start their emulation thread on the first frame and only know
 * their serialization size once that thread is running. */
static bool g_serialization_ready;
#endif
#if defined(EZCORE_SYNTH_GROWING_SAVE)
/* A core whose snapshot grows once content is mounted: the size reported at
 * boot is smaller than the size after the first input, and serializing into
 * the boot-sized buffer fails. DOSBox-pure behaves this way as a program
 * loads. The engine state is followed by a fixed tail so the serialized bytes
 * keep their length: only the size the frontend is told varies. */
#define SYNTH_GROWING_SAVE_TAIL 97u
static bool g_growing_mounted;
static unsigned char g_growing_tail[SYNTH_GROWING_SAVE_TAIL];
#endif
static bool g_cheat_set_seen;
#if defined(EZCORE_SYNTH_REQUIRE_DIR)
static bool g_dir_ready;
#endif
#if defined(EZCORE_SYNTH_WRITE_DIRS)
static char g_content_path[1200];
#endif

/* EZCORE_SYNTH_VOLATILE_FRAME renders one pixel differently on the first
 * frame after a snapshot is loaded. The difference lives in a render surface
 * that is not part of the serialized state, as with hardware-rendered cores;
 * every later frame is identical. A save-state check must not report a real
 * state divergence from this one-frame settling effect. */
#if defined(EZCORE_SYNTH_VOLATILE_FRAME)
static bool g_volatile_frame_after_load;
#endif
#if defined(EZCORE_SYNTH_VOLATILE_FRAMES2)
static unsigned g_volatile_frames_after_load;
#endif

/* EZCORE_SYNTH_LEGACY_SRAM exposes battery RAM only through the legacy
 * retro_get_memory_data/size entry points, with no memory-map descriptors.
 * EZCORE_SYNTH_LEGACY_SRAM_ZERO fills it with zeros and _ERASED fills it with
 * 0xFF, the erased state of flash save memory; neither is proof of a battery
 * save. The default legacy fixture writes two distinct values. */
#if defined(EZCORE_SYNTH_LEGACY_SRAM)
static unsigned char g_legacy_sram[4096];
#endif

/* EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD models a core that frees its save RAM in
 * retro_unload_game (mGBA unmaps its savedata there). The frontend must take
 * its copy before that call, not read the region afterwards. */
#if defined(EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD)
static unsigned char g_cleared_sram[4096];
#endif

/* EZCORE_SYNTH_SRAM_RESIZED models a core whose save region is sized by what
 * the game has touched: mGBA answers 1M (its flash default) until the game
 * first reads the save region, then the cart's real 32K. The bytes past the
 * reported size are not part of the save. */
#if defined(EZCORE_SYNTH_SRAM_RESIZED)
static unsigned char g_resized_sram[131072];
static size_t g_resized_size = 131072;
#endif

/* EZCORE_SYNTH_LATE_SRAM_WRITE models a game whose save finishes after the
 * last scripted button release: the game starts copying its SRAM when the
 * button is pressed and finishes a few frames later, as µCity's MBC5 save
 * does. The write only becomes visible after the release, so a battery
 * check that reads the region at the release misses it. */
#if defined(EZCORE_SYNTH_LATE_SRAM_WRITE)
static unsigned char g_late_sram[4096];
static unsigned g_late_write_left;
static bool g_late_pressed;
static unsigned g_late_delay;
static bool g_late_sram_seen;
/* Long enough that the copy is unfinished at the release frame, short
 * enough that it finishes well inside the spec's route. */
#define SYNTH_LATE_WRITE_FRAMES 100
#endif

/* EZCORE_SYNTH_TARGET_RATE models the one behaviour that made a real core
 * unusable: it asks the frontend for the device rate while loading content and
 * turns its own clock into samples only when nobody answers. SameBoy does
 * exactly this with GB_get_clock_rate()/2, and the 2097152 Hz it produced is
 * neither a rate any sink opens nor one the audio ring can hold. A host that
 * answers gets a normal rate; a host that stays silent gets the crystal. */
#ifdef EZCORE_SYNTH_TARGET_RATE
#define SYNTH_CLOCK_RATE 4194304u
static double g_reported_sample_rate = (double)(SYNTH_CLOCK_RATE / 2u);
#endif

#if defined(EZCORE_SYNTH_OPTION_CACHED)
/* A core that reads its options once and caches them, the way a core written
 * before GET_VARIABLE_UPDATE did: the frontend's later change never arrives. */
static bool g_tint_cached;
#endif

#if defined(EZCORE_SYNTH_NONDETERMINISTIC)
/* Kept outside the serialized state, like a clock or a global RNG: two
 * sessions in one process render different frames from the same input. */
static uint32_t g_run_seed = 1;
#endif

/* Declared before render_frame, which reads the option value through it. */
static retro_environment_t       env_cb;

/* EZCORE_SYNTH_DYNAMIC_AV models a core whose picture changes mid-session,
 * like a console that switches resolution or a vertical arcade game: on its
 * fourth frame it reports 192x160 at 50 fps through SET_GEOMETRY and
 * SET_SYSTEM_AV_INFO, asks the frontend for overscan and its target refresh
 * rate, and requests a 90-degree rotation. Three frames later it changes only
 * the aspect, three after that only the rotation.
 *
 * Its retro_get_system_av_info deliberately keeps returning the initial
 * 256x240 at 60 fps: a frontend must follow the environment calls, not depend
 * on the core having also updated its own getter.
 */
#if defined(EZCORE_SYNTH_DYNAMIC_AV)
#define SYNTH_SWITCH_FRAME 3
#define SYNTH_ASPECT_FRAME 6
#define SYNTH_ROTATE_FRAME 9
#define DYN_WIDTH 192
#define DYN_HEIGHT 160
#define DYN_FPS 50.0
static unsigned g_dyn_width = WIDTH, g_dyn_height = HEIGHT;
static bool av_calls(bool *geometry_ok, bool *av_info_ok, bool *rotation_ok,
                     bool *overscan_ok, bool *refresh_ok) {
    struct retro_game_geometry geo = {DYN_WIDTH, DYN_HEIGHT, WIDTH, HEIGHT,
                                      (float)DYN_WIDTH / (float)DYN_HEIGHT};
    struct retro_system_av_info av = {
        {DYN_WIDTH, DYN_HEIGHT, WIDTH, HEIGHT,
         (float)DYN_WIDTH / (float)DYN_HEIGHT},
        {DYN_FPS, SAMPLE_RATE},
    };
    unsigned rotation = 1;
    *geometry_ok = env_cb(RETRO_ENVIRONMENT_SET_GEOMETRY, &geo);
    *av_info_ok = env_cb(RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO, &av);
    *rotation_ok = env_cb(RETRO_ENVIRONMENT_SET_ROTATION, &rotation);
    /* Two answers the frontend owns. Overscan decides whether the host
     * expects the core to draw the full picture or a cropped one. */
    bool overscan = false;
    *overscan_ok = env_cb(RETRO_ENVIRONMENT_GET_OVERSCAN, &overscan);
    float refresh = 0.0f;
    *refresh_ok = env_cb(RETRO_ENVIRONMENT_GET_TARGET_REFRESH_RATE, &refresh);
    return overscan;
}
#endif

static void render_frame(uint32_t *buf) {
    uint8_t r = (uint8_t)(g_state.frame_counter & 0xFF);
    uint8_t g = (uint8_t)((g_state.frame_counter / 2) & 0x3F);
    if (g_cheat_reset_seen) g |= CHEAT_RESET_MARK;
    if (g_cheat_set_seen) g |= CHEAT_SET_MARK;
    uint8_t b = (uint8_t)((g_state.frame_counter / 16) & 0xFF);
#if defined(EZCORE_SYNTH_NONDETERMINISTIC)
    r ^= (uint8_t)g_run_seed;
    b ^= (uint8_t)(g_run_seed >> 8);
#endif
    uint32_t pixel = ((uint32_t)r << 16) | ((uint32_t)g << 8) | b;
#if defined(EZCORE_SYNTH_CONTROLLER_INFO)
    /* The device of each port marks the frame, so a play spec can see which
     * device a port really runs as. */
    pixel ^= g_port_device[0] | (g_port_device[1] << 8) |
             (g_port_device[2] << 16) | (g_port_device[3] << 24);
#endif
    for (int i = 0; i < FRAME_CAP; i++) {
        buf[i] = pixel;
    }
    /* A block that only lights up while a joypad button is held: the
     * picture's own animation never stops, so this is the only part a play
     * check can attribute to input. */
    if (g_state.button_state) {
        for (int y = 96; y < 96 + 48; y++) {
            for (int x = 192; x < 192 + 64; x++) {
                buf[y * WIDTH + x] = 0x00FFFFFFu;
            }
        }
    }
#if defined(EZCORE_SYNTH_OPTION_TINT)
    /* The option's live value, read every frame through GET_VARIABLE, so a
     * frontend that only stores a new value fails this gate and one that hands
     * it to the core passes. */
    if (env_cb) {
        struct retro_variable var = {"tint", NULL};
        if (env_cb(RETRO_ENVIRONMENT_GET_VARIABLE, &var) && var.value &&
            !strcmp(var.value, "on")) {
            for (int i = 0; i < FRAME_CAP; i++) buf[i] ^= 0x00FF00FFu;
        }
    }
#endif
#if defined(EZCORE_SYNTH_OPTION_CACHED)
    /* A core that reads its options once and caches them, the way a core
     * written before GET_VARIABLE_UPDATE did: the frontend's later change
     * never arrives. */
    if (g_tint_cached) {
        for (int i = 0; i < FRAME_CAP; i++) buf[i] ^= 0x00FF00FFu;
    }
#endif
#if defined(EZCORE_SYNTH_VOLATILE_FRAME)
    if (g_volatile_frame_after_load) {
        buf[0] ^= 1u;
        g_volatile_frame_after_load = false;
    }
#endif
#if defined(EZCORE_SYNTH_VOLATILE_FRAMES2)
    if (g_volatile_frames_after_load) {
        buf[0] ^= 1u;
        g_volatile_frames_after_load--;
    }
#endif
}

static retro_video_refresh_t     video_cb;
static retro_audio_sample_t      audio_sample_cb;
static retro_audio_sample_batch_t audio_batch_cb;
static retro_input_poll_t        input_poll_cb;
static retro_input_state_t       input_state_cb;

/* EZCORE_SYNTH_THROTTLE asks the frontend the two speed questions a core with
 * its own frame limiter asks (the DOS core does): GET_FASTFORWARDING and
 * GET_THROTTLE_STATE. Every answer is kept and exposed through the memory
 * API, so a test can read what the frontend said at the time it said it,
 * including the last answer before and after a speed change.
 *
 * The identity questions (GET_LANGUAGE, GET_USERNAME) are asked once at load,
 * the way a game asks for its text language and the player's name, and are
 * exposed beside them. */
#if defined(EZCORE_SYNTH_THROTTLE)
static int32_t g_ff_answers[2];      /* answered, last answer */
static int32_t g_throttle_mode;      /* last mode the frontend reported */
static float g_throttle_rate;        /* last rate the frontend reported */
static int32_t g_throttle_answered;
static int32_t g_language_answers[2]; /* answered, value */
static char g_username[64];
static int32_t g_username_answered;
static void ask_identity(void) {
    if (!env_cb) return;
    unsigned language = 0xFFFFFFFFu;
    if (env_cb(RETRO_ENVIRONMENT_GET_LANGUAGE, &language)) {
        g_language_answers[0] = 1;
        g_language_answers[1] = (int32_t)language;
    }
    const char *name = NULL;
    if (env_cb(RETRO_ENVIRONMENT_GET_USERNAME, &name)) {
        g_username_answered = 1;
        snprintf(g_username, sizeof(g_username), "%s", name ? name : "");
    }
}
static void ask_throttle(void) {
    if (!env_cb) return;
    bool ff = false;
    if (env_cb(RETRO_ENVIRONMENT_GET_FASTFORWARDING, &ff)) {
        g_ff_answers[0] = 1;
        g_ff_answers[1] = ff ? 1 : 0;
    }
    struct retro_throttle_state state = {0, 0.0f};
    if (env_cb(RETRO_ENVIRONMENT_GET_THROTTLE_STATE, &state)) {
        g_throttle_mode = (int32_t)state.mode;
        g_throttle_rate = state.rate;
        g_throttle_answered = 1;
    }
}

/* The answers live in a small buffer a test reads with retro_get_memory_data:
 * [ff answered, ff value, throttle mode, throttle answered, the rate as its
 * float bits, language answered, language, username answered, then the
 * username's first four bytes as one word so one int array carries it all]. */
static int32_t g_throttle_probe[10];
static int32_t *throttle_probe(void) {
    g_throttle_probe[0] = g_ff_answers[0];
    g_throttle_probe[1] = g_ff_answers[1];
    g_throttle_probe[2] = g_throttle_mode;
    g_throttle_probe[3] = g_throttle_answered;
    memcpy(&g_throttle_probe[4], &g_throttle_rate, sizeof(float));
    g_throttle_probe[5] = g_language_answers[0];
    g_throttle_probe[6] = g_language_answers[1];
    g_throttle_probe[7] = g_username_answered;
    g_throttle_probe[8] = 0;
    memcpy(&g_throttle_probe[8], g_username, 4);
    return g_throttle_probe;
}
#endif

#if defined(EZCORE_SYNTH_QUIRKS)
/* What the core asked for through SET_SERIALIZATION_QUIRKS, and what the
 * frontend kept. The ask includes flags no disk-writing host can honour
 * (single-session, endian- and platform-dependent), so a frontend that
 * echoes them back unchanged is wrong and this fixture makes that visible:
 * ezcore_serialization_flags must report only the kept ones. */
static uint64_t g_quirks_kept;
static bool g_quirks_answered;
/* The context the frontend says the state is taken in. A frontend that
 * declines leaves this at a value a correct answer never produces. */
static int g_savestate_context = -1;
#endif

#if defined(EZCORE_SYNTH_FILE_SAVE)
    /* A core that saves by file, like the SNES one: no SAVE_RAM region at all,
     * just <save dir>/<content>.srm written in retro_unload_game. The file is
     * 64 bytes of a pattern derived from two numbers -- the frames this
     * session ran, and whether a save was present at load -- so the test can
     * tell a restored session from a fresh one and a replayed session from a
     * different one by the content alone. */
static char g_file_save_path[1200];
static unsigned g_file_save_written;
static bool g_file_save_loaded;
#if defined(EZCORE_SYNTH_FILE_SAVE_NESTED)
/* A core that keeps its save in a tree under the save directory, as the
 * memory-card and SAVEDATA systems do: one file at the top, one a folder
 * deeper. Both are the save; a host that keeps only the top file loses it. */
static char g_file_save_nested_path[1200];
static bool g_file_save_nested_loaded;
#define FILE_SAVE_NESTED_LOADED_BIT (1u << 21)
#define FILE_SAVE_NESTED_DIR "Card A"
#define FILE_SAVE_NESTED_NAME "memory-card.bin"
#endif
#if defined(EZCORE_SYNTH_VMU_CARD)
/* A Dreamcast-shaped core: its card is <stem>.A1.bin in the save directory. */
static char g_vmu_card_path[1200];
static bool g_vmu_card_loaded;
#define VMU_CARD_LOADED_BIT (1u << 22)
#endif
#define FILE_SAVE_LOADED_BIT (1u << 20)
/* The save file's shape: "EZFS", the count, the count's complement, then a
 * pattern of it. The complement makes a truncated or stale file detectable,
 * which is what a real core's header does for its SRAM. */
static void file_save_derive(unsigned char *buf, size_t len, unsigned seed) {
    if (len < 12) return;
    memcpy(buf, "EZFS", 4);
    for (int i = 0; i < 4; i++) {
        buf[4 + i] = (unsigned char)(seed >> (8 * i));
        buf[8 + i] = (unsigned char)(~seed >> (8 * i));
    }
    for (size_t i = 12; i < len; i++)
        buf[i] = (unsigned char)((seed * 31u + i * 7u) & 0xFF);
}
#endif

/* EZCORE_SYNTH_DISPLAY_CALLBACK: the visibility callback answers whether it
 * runs on the thread that runs frames. */
static uintptr_t frame_thread;
static uintptr_t current_thread(void) {
#ifdef _WIN32
    return (uintptr_t)GetCurrentThreadId();
#else
    return (uintptr_t)pthread_self();
#endif
}
static bool synth_update_display(void) {
    return frame_thread != 0 && frame_thread == current_thread();
}

void retro_init(void) {
    g_cheat_reset_seen = false;
    g_cheat_set_seen = false;
}

void retro_deinit(void) { }

unsigned retro_api_version(void) { return RETRO_API_VERSION; }

void retro_get_system_info(struct retro_system_info *info) {
    info->library_name     = "ezTest Synth";
    info->library_version  = "1.0.0";
    info->valid_extensions = "synth";
    info->need_fullpath    = false;
    info->block_extract    = false;
}

void retro_get_system_av_info(struct retro_system_av_info *av) {
    av->geometry.base_width   = WIDTH;
    av->geometry.base_height  = HEIGHT;
    av->geometry.max_width    = WIDTH;
    av->geometry.max_height  = HEIGHT;
    av->geometry.aspect_ratio = (float)WIDTH / (float)HEIGHT;
    av->timing.fps            = FPS;
#ifdef EZCORE_SYNTH_TARGET_RATE
    av->timing.sample_rate    = g_reported_sample_rate;
#else
    av->timing.sample_rate    = SAMPLE_RATE;
#endif
}

bool retro_set_pixel_format(unsigned fmt) {
    if (fmt != RETRO_PIXEL_FORMAT_XRGB8888 &&
        fmt != RETRO_PIXEL_FORMAT_0RGB1555 &&
        fmt != RETRO_PIXEL_FORMAT_RGB565) {
        return false;
    }
    /* We render in XRGB8888, so request that format */
    (void)fmt;
    return true;
}

#if defined(EZCORE_SYNTH_CONTROLLER_INFO)
static struct retro_controller_description g_port0_types[] = {
    {"Joypad", RETRO_DEVICE_JOYPAD},
    {"Paddle", RETRO_DEVICE_SUBCLASS(RETRO_DEVICE_ANALOG, 1)},
    {"Light Gun", RETRO_DEVICE_LIGHTGUN},
};
static struct retro_controller_description g_port1_types[] = {
    {"Joypad", RETRO_DEVICE_JOYPAD},
    {"Mouse", RETRO_DEVICE_MOUSE},
};
static struct retro_controller_info g_port_infos[] = {
    {g_port0_types, 3},
    {g_port1_types, 2},
    {NULL, 0},
};
#endif

void retro_set_environment(retro_environment_t cb) {
    env_cb = cb;
    /* Request XRGB8888 format from the host */
    if (env_cb) {
        enum retro_pixel_format fmt = RETRO_PIXEL_FORMAT_XRGB8888;
        env_cb(RETRO_ENVIRONMENT_SET_PIXEL_FORMAT, &fmt);
    }
#if defined(EZCORE_SYNTH_CONTROLLER_INFO)
    if (env_cb)
        env_cb(RETRO_ENVIRONMENT_SET_CONTROLLER_INFO, (void *)g_port_infos);
#endif
#if defined(EZCORE_SYNTH_QUIRKS)
    /* Announce quirks the way a core with a threaded emulator does: it wants
     * the frontend to know that a state is only good for this session, on
     * this endianness and platform, and that its size can change -- plus two
     * flags any host can keep. The frontend must clear the three it cannot
     * honour and keep the rest, in the same buffer it was handed. */
    if (env_cb) {
        uint64_t want = RETRO_SERIALIZATION_QUIRK_INCOMPLETE |
                        RETRO_SERIALIZATION_QUIRK_MUST_INITIALIZE |
                        RETRO_SERIALIZATION_QUIRK_CORE_VARIABLE_SIZE |
                        RETRO_SERIALIZATION_QUIRK_SINGLE_SESSION |
                        RETRO_SERIALIZATION_QUIRK_ENDIAN_DEPENDENT |
                        RETRO_SERIALIZATION_QUIRK_PLATFORM_DEPENDENT;
        if (env_cb(RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS, &want)) {
            g_quirks_kept = want;
            g_quirks_answered = true;
        }
    }
#endif
#if defined(EZCORE_SYNTH_OPTION_TINT) || defined(EZCORE_SYNTH_OPTION_CACHED) || \
    defined(EZCORE_SYNTH_NONDETERMINISTIC)
    /* One boolean option whose value tints every frame, so a frontend that
     * changes it and a core that reads the change can be told apart by the
     * picture alone. */
    static struct retro_core_option_v2_definition defs[] = {
        {
            .key = "tint",
            .desc = "Tint",
            .values = {{"off", "Off"}, {"on", "On"}, {NULL, NULL}},
            .default_value = "off",
        },
        {NULL},
    };
    static struct retro_core_options_v2 v2 = {NULL, defs};
    if (env_cb(RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION, NULL)) {
        env_cb(RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2, &v2);
    }
#endif
    /* EZCORE_SYNTH_DISPLAY_CALLBACK: register a visibility callback that
     * answers whether it runs on the frame thread. The loop test calls
     * ezcore_update_core_option_display from another thread and reads the
     * answer back. */
    if (env_cb && getenv("EZCORE_SYNTH_DISPLAY_CALLBACK")) {
        static struct retro_core_options_update_display_callback update;
        update.callback = synth_update_display;
        env_cb(RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK,
               &update);
    }
}

void retro_set_video_refresh(retro_video_refresh_t cb) { video_cb = cb; }

void retro_set_audio_sample(retro_audio_sample_t cb) { audio_sample_cb = cb; }

void retro_set_audio_sample_batch(retro_audio_sample_batch_t cb) {
    audio_batch_cb = cb;
}

void retro_set_input_poll(retro_input_poll_t cb) { input_poll_cb = cb; }

void retro_set_input_state(retro_input_state_t cb) { input_state_cb = cb; }

bool retro_load_game(const struct retro_game_info *game) {
#if defined(EZCORE_SYNTH_CONTROLLER_INFO)
    /* A loaded console starts with its default devices; the host must send
     * the app's choice again after the load for it to take effect. */
    memset(g_port_device, 0, sizeof(g_port_device));
    g_port_echo = 0;
    g_loaded_once = true;
#endif
#if defined(EZCORE_SYNTH_THROTTLE)
    /* The identity questions a game asks while loading, once each. */
    ask_identity();
#endif
#ifdef EZCORE_SYNTH_CONTENT_MAGIC
    /* EZCORE_SYNTH_CONTENT_MAGIC: the content must carry this byte (set at
     * offset 0x8000 of the generated fixture) and [game->size] must cover
     * it. Proves the core sees the whole mapped file, tail included, not a
     * copy truncated to a window. */
    if (!game || !game->data || game->size <= 0x8000 ||
        ((const uint8_t *)game->data)[0x8000] != EZCORE_SYNTH_CONTENT_MAGIC) {
        return false;
    }
#endif
#if defined(EZCORE_SYNTH_WRITE_DIRS)
    /* The content path, kept for the directory-answer record written on the
     * first frame. */
    if (game && game->path)
        snprintf(g_content_path, sizeof(g_content_path), "%s", game->path);
#endif
    (void)game;
#if defined(EZCORE_SYNTH_NONDETERMINISTIC)
    /* Seeded from the clock, never serialized: the core behaves like one
     * whose RNG or clock is process-global rather than part of its state,
     * so two sessions render different frames from the same input. The
     * running counter keeps a same-tick clock read from repeating a seed. */
    g_run_seed = g_run_seed * 1664525u + (uint32_t)clock() + (uint32_t)time(NULL);
#endif
#if defined(EZCORE_SYNTH_OPTION_CACHED)
    /* Read the option once, at load time, and never ask again. */
    if (env_cb) {
        struct retro_variable var = {"tint", NULL};
        if (env_cb(RETRO_ENVIRONMENT_GET_VARIABLE, &var) && var.value)
            g_tint_cached = !strcmp(var.value, "on");
    }
#endif
#ifdef EZCORE_SYNTH_TARGET_RATE
    /* Ask the host for the device rate the way a core with its own resampler
     * does. A false answer leaves the crystal rate in place, which is the
     * behaviour this fixture exists to expose. */
    unsigned target = 0;
    if (env_cb && env_cb(RETRO_ENVIRONMENT_GET_TARGET_SAMPLE_RATE, &target) &&
        target >= 8000u && target <= 192000u) {
        g_reported_sample_rate = (double)target;
    }
#endif
    /* EZCORE_SYNTH_FAIL_LOAD: reject content-less loads so a test can drive
     * ezcore_load_game()'s failure path. Everything else behaves normally. */
#ifdef EZCORE_SYNTH_FAIL_LOAD
    if (!game || !game->path || game->path[0] == '\0' || game->size == 0) {
        return false;
    }
#endif
    g_state.frame_counter = 0;
    g_state.audio_sample_counter = 0;
    g_cheat_reset_seen = false;
    g_cheat_set_seen = false;
#ifdef EZCORE_SYNTH_DYNAMIC_AV
    g_dyn_width = WIDTH;
    g_dyn_height = HEIGHT;
#endif
#if defined(EZCORE_SYNTH_QUIRKS)
    /* Ask what the frontend will do with the state before taking one. A host
     * that declines leaves -1, which is not a valid context. */
    if (env_cb) {
        int context = -1;
        if (env_cb(RETRO_ENVIRONMENT_GET_SAVESTATE_CONTEXT, &context))
            g_savestate_context = context;
    }
#endif
#if defined(EZCORE_SYNTH_FILE_SAVE)
    /* No SAVE_RAM at all: the save is a file in the save directory, named
     * after the content. Read it now, as a real core loads its SRAM with the
     * cart, and write it back on unload. */
    g_file_save_written = 0;
    g_file_save_loaded = 0;
    g_file_save_path[0] = '\0';
#if defined(EZCORE_SYNTH_FILE_SAVE_NESTED)
    g_file_save_nested_loaded = 0;
#endif
#if defined(EZCORE_SYNTH_VMU_CARD)
    g_vmu_card_path[0] = '\0';
    g_vmu_card_loaded = 0;
#endif
    if (env_cb && game && game->path) {
        const char *save_dir = NULL;
        if (env_cb(RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY, &save_dir) && save_dir) {
            const char *base = strrchr(game->path, '/');
            base = base ? base + 1 : game->path;
            snprintf(g_file_save_path, sizeof(g_file_save_path), "%s/%s.srm",
                     save_dir, base);
#if defined(EZCORE_SYNTH_FILE_SAVE_NESTED)
            /* The nested half of the save, written by the game into a folder
             * it creates itself. The folder is made on the host's side only
             * by a host that restores a tree. */
            snprintf(g_file_save_nested_path, sizeof(g_file_save_nested_path),
                     "%s/%s/%s", save_dir, FILE_SAVE_NESTED_DIR,
                     FILE_SAVE_NESTED_NAME);
#endif
            FILE *sf = fopen(g_file_save_path, "rb");
            if (sf) {
                unsigned char buf[64];
                size_t got = fread(buf, 1, sizeof(buf), sf);
                fclose(sf);
                /* Only our own shape counts: a short or foreign file is
                 * ignored, as a real core ignores a wrong-sized srm. */
                if (got == sizeof(buf)) g_file_save_loaded = 1;
            }
#if defined(EZCORE_SYNTH_FILE_SAVE_NESTED)
            /* The nested file counts only when a host restored the tree
             * before this load: a core reads its card, it does not write it
             * first. A host that keeps only top-level files leaves it absent,
             * so the save it holds is gone even though the game runs. */
            sf = fopen(g_file_save_nested_path, "rb");
            if (sf) {
                unsigned char buf[64];
                size_t got = fread(buf, 1, sizeof(buf), sf);
                fclose(sf);
                if (got == sizeof(buf)) g_file_save_nested_loaded = 1;
            }
#endif
#if defined(EZCORE_SYNTH_VMU_CARD)
            /* A Dreamcast-shaped core: its card is <stem>.A1.bin in the save
             * directory, read at load like a real card and written back at
             * unload. A card the frontend put there (carried over, or
             * restored) is found here; a fresh one is not. */
            {
                const char *dot = strrchr(base, '.');
                int stem_len = dot ? (int)(dot - base) : (int)strlen(base);
                snprintf(g_vmu_card_path, sizeof(g_vmu_card_path),
                         "%s/%.*s.A1.bin", save_dir, stem_len, base);
                sf = fopen(g_vmu_card_path, "rb");
                if (sf) {
                    unsigned char buf[64];
                    size_t got = fread(buf, 1, sizeof(buf), sf);
                    fclose(sf);
                    if (got == sizeof(buf)) g_vmu_card_loaded = 1;
                }
            }
#endif
        }
    }
#endif
#if defined(EZCORE_SYNTH_REQUIRE_DIR)
    g_dir_ready = false;
    if (game && game->path && game->path[0]) {
        char marker[1200];
        snprintf(marker, sizeof(marker), "%s/SYNTH-DIR-MARKER", game->path);
        FILE *f = fopen(marker, "rb");
        if (f) { fclose(f); g_dir_ready = true; }
    }
#endif
#if defined(EZCORE_SYNTH_LEGACY_SRAM)
    memset(g_legacy_sram,
#if defined(EZCORE_SYNTH_LEGACY_SRAM_ZERO)
           0x00,
#elif defined(EZCORE_SYNTH_LEGACY_SRAM_ERASED)
           0xFF,
#else
           0xA5,
#endif
           sizeof(g_legacy_sram));
#if !defined(EZCORE_SYNTH_LEGACY_SRAM_ZERO) && \
    !defined(EZCORE_SYNTH_LEGACY_SRAM_ERASED) && \
    !defined(EZCORE_SYNTH_LEGACY_SRAM_INPUT)
    /* Simulate a game writing battery RAM: the region now holds two
     * distinct byte values, which is the smallest honest save evidence. */
    g_legacy_sram[0] = 0x5A;
    g_legacy_sram[sizeof(g_legacy_sram) - 1] = 0x5A;
#endif
#if defined(EZCORE_SYNTH_LEGACY_SRAM_INPUT)
    /* This fixture starts uniform and only writes battery RAM when the
     * scripted button is pressed. Only the short battery round-trip session
     * flushes the save file; the long evidence session deliberately does not,
     * so the test isolates what the battery check itself exercised. */
    const char *save_dir = NULL;
    if (env_cb && env_cb(RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY, &save_dir) &&
        save_dir && g_state.frame_counter < 200) {
        char path[1024];
        snprintf(path, sizeof(path), "%s/synth-input-sram.bin", save_dir);
        FILE *f = fopen(path, "rb");
        if (f) {
            size_t got = fread(g_legacy_sram, 1, sizeof(g_legacy_sram), f);
            (void)got;
            fclose(f);
        }
    }
#endif
#endif
#if defined(EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD)
    /* A game that saves during play: the region holds real data before the
     * core is unloaded, and nothing after. */
    memset(g_cleared_sram, 0xA5, sizeof(g_cleared_sram));
    g_cleared_sram[0] = 0x5A;
    g_cleared_sram[sizeof(g_cleared_sram) - 1] = 0x5A;
#endif
#if defined(EZCORE_SYNTH_LATE_SRAM_WRITE)
    /* The cart's SRAM keeps whatever the frontend restored into it, as a real
     * cart does; only a copy left half done by an earlier session starts
     * over. A fresh process starts erased. */
    if (!g_late_sram_seen) {
        memset(g_late_sram, 0xFF, sizeof(g_late_sram));
        g_late_sram_seen = true;
    }
    g_late_write_left = 0;
    g_late_delay = 0;
    g_late_pressed = false;
#endif
#if defined(EZCORE_SYNTH_SRAM_RESIZED)
    /* Unprogrammed save memory is erased flash, and the cart type is not
     * known yet: mGBA starts at its 1M default, all 0xFF. */
    memset(g_resized_sram, 0xFF, sizeof(g_resized_sram));
    g_resized_size = sizeof(g_resized_sram);
#endif
    return true;
}

void retro_unload_game(void) {
#if defined(EZCORE_SYNTH_FILE_SAVE)
    /* The file-based save, flushed at unload like a cart's SRAM. */
    {
        unsigned char buf[64];
#if defined(EZCORE_SYNTH_VMU_CARD)
        /* In card mode the game's save is the card alone, as on a Dreamcast:
         * the card the game read at load, written back with the session's
         * count so a later run can tell a played card from a carried-in one. */
        if (g_vmu_card_path[0] && g_file_save_written && g_vmu_card_loaded) {
            file_save_derive(buf, sizeof(buf), g_file_save_written);
            FILE *f = fopen(g_vmu_card_path, "wb");
            if (f) {
                fwrite(buf, 1, sizeof(buf), f);
                fclose(f);
            }
        }
#else
        if (g_file_save_path[0] && g_file_save_written) {
            file_save_derive(buf, sizeof(buf), g_file_save_written);
            FILE *f = fopen(g_file_save_path, "wb");
            if (f) {
                fwrite(buf, 1, sizeof(buf), f);
                fclose(f);
            }
        }
#endif
#if defined(EZCORE_SYNTH_FILE_SAVE_NESTED)
        /* The second file lives in a folder the core makes under the save
         * directory and fills with a different seed, so a host that keeps
         * only the top file loses a file the card needs. */
        if (g_file_save_nested_path[0]) {
            char folder[1200];
            snprintf(folder, sizeof(folder), "%.*s",
                     (int)(strlen(g_file_save_nested_path) -
                           strlen(FILE_SAVE_NESTED_NAME) - 1),
                     g_file_save_nested_path);
#ifdef _WIN32
            _mkdir(folder);
#else
            mkdir(folder, 0755);
#endif
            file_save_derive(buf, sizeof(buf), g_file_save_written ^ 0x5A5A5A5Au);
            FILE *f = fopen(g_file_save_nested_path, "wb");
            if (f) {
                fwrite(buf, 1, sizeof(buf), f);
                fclose(f);
            }
        }
#endif
    }
#endif
#if defined(EZCORE_SYNTH_LEGACY_SRAM_INPUT)
    const char *save_dir = NULL;
    if (env_cb && env_cb(RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY, &save_dir) &&
        save_dir && g_state.frame_counter < 200) {
        char path[1024];
        snprintf(path, sizeof(path), "%s/synth-input-sram.bin", save_dir);
        FILE *f = fopen(path, "wb");
        if (f) {
            fwrite(g_legacy_sram, 1, sizeof(g_legacy_sram), f);
            fclose(f);
        }
    }
#endif
#if defined(EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD)
    /* Teardown frees the save buffer, as mGBA's mappedMemoryFree(savedata)
     * does, so a frontend that reads it after this call sees zeros. */
    memset(g_cleared_sram, 0, sizeof(g_cleared_sram));
#endif
}

unsigned retro_get_region(void) { return RETRO_REGION_NTSC; }

void *retro_get_memory_data(unsigned id) {
#if defined(EZCORE_SYNTH_THROTTLE)
    /* The speed answers, readable by the test: what the frontend said to the
     * last GET_FASTFORWARDING and GET_THROTTLE_STATE. */
    if (id == RETRO_MEMORY_SYSTEM_RAM) return throttle_probe();
#endif
#if defined(EZCORE_SYNTH_QUIRKS)
    /* The save-state answers, readable by the test through the memory API:
     * the context the frontend reported, the quirks it kept, and whether it
     * answered the quirks call at all. A frontend that answers correctly
     * leaves NORMAL (0) here; a declined call leaves -1. */
    static int32_t probe[3];
    if (id == RETRO_MEMORY_SYSTEM_RAM) {
        probe[0] = (int32_t)g_savestate_context;
        probe[1] = (int32_t)g_quirks_kept;
        probe[2] = g_quirks_answered ? 1 : 0;
        return probe;
    }
#endif
#if defined(EZCORE_SYNTH_LEGACY_SRAM)
    if (id == RETRO_MEMORY_SAVE_RAM) return g_legacy_sram;
#endif
#if defined(EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD)
    if (id == RETRO_MEMORY_SAVE_RAM) return g_cleared_sram;
#endif
#if defined(EZCORE_SYNTH_SRAM_RESIZED)
    if (id == RETRO_MEMORY_SAVE_RAM) return g_resized_sram;
#endif
#if defined(EZCORE_SYNTH_LATE_SRAM_WRITE)
    if (id == RETRO_MEMORY_SAVE_RAM) return g_late_sram;
#endif
#if !defined(EZCORE_SYNTH_LEGACY_SRAM) && \
    !defined(EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD) && \
    !defined(EZCORE_SYNTH_SRAM_RESIZED) && \
    !defined(EZCORE_SYNTH_LATE_SRAM_WRITE)
    (void)id;
#endif
    return NULL;
}
size_t retro_get_memory_size(unsigned id) {
#if defined(EZCORE_SYNTH_THROTTLE)
    if (id == RETRO_MEMORY_SYSTEM_RAM) return 10 * sizeof(int32_t);
#endif
#if defined(EZCORE_SYNTH_QUIRKS)
    if (id == RETRO_MEMORY_SYSTEM_RAM) return 3 * sizeof(int32_t);
#endif
#if defined(EZCORE_SYNTH_LEGACY_SRAM)
    if (id == RETRO_MEMORY_SAVE_RAM) return sizeof(g_legacy_sram);
#endif
#if defined(EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD)
    if (id == RETRO_MEMORY_SAVE_RAM) return sizeof(g_cleared_sram);
#endif
#if defined(EZCORE_SYNTH_SRAM_RESIZED)
    if (id == RETRO_MEMORY_SAVE_RAM) return g_resized_size;
#endif
#if defined(EZCORE_SYNTH_LATE_SRAM_WRITE)
    if (id == RETRO_MEMORY_SAVE_RAM) return sizeof(g_late_sram);
#endif
#if !defined(EZCORE_SYNTH_LEGACY_SRAM) && \
    !defined(EZCORE_SYNTH_SRAM_CLEARED_ON_UNLOAD) && \
    !defined(EZCORE_SYNTH_SRAM_RESIZED) && \
    !defined(EZCORE_SYNTH_LATE_SRAM_WRITE)
    (void)id;
#endif
    return 0;
}

void retro_reset(void) {
    g_state.frame_counter = 0;
    g_state.audio_sample_counter = 0;
    g_cheat_reset_seen = false;
    g_cheat_set_seen = false;
#if defined(EZCORE_SYNTH_RESET_IGNORED)
    /* A core that accepts the call and does nothing: the play harness's reset
     * gate must notice that the picture never restarted. */
    g_state.frame_counter = 1000;
#endif
}

/* Only compiled into the EZCORE_SYNTH_ALL_PORTS variant. Reads two buttons
 * (id 0 and id 9) on every port through the host's input_state callback and
 * packs them into a byte: bit N = "port N has button 0 held", bit 4+N = "port
 * N has button 9 held". Both the low and high nibbles are XORed into the
 * audio sample, so a single sample shows the full state of all four ports. */
#if defined(EZCORE_SYNTH_ALL_PORTS)
#define SYNTH_HIGH_BUTTON_ID 9u

static uint32_t poll_all_ports(void) {
    uint32_t packed = 0;
    for (unsigned port = 0; port < 4; port++) {
        if (input_state_cb(port, RETRO_DEVICE_JOYPAD, 0, 0))
            packed |= (1u << port);
        if (input_state_cb(port, RETRO_DEVICE_JOYPAD, 0, SYNTH_HIGH_BUTTON_ID))
            packed |= (1u << (4 + port));
    }
    return packed;
}
#endif

void retro_run(void) {
    frame_thread = current_thread();
#if defined(EZCORE_SYNTH_STUCK)
    /* A frame that never ends, as a damaged game can cause. */
    static volatile bool stuck = true;
    while (stuck) {}
#endif
#if defined(EZCORE_SYNTH_THROTTLE)
    /* Once per frame, like a core's own frame limiter: it asks how fast the
     * frontend wants it to run before deciding whether to wait. */
    ask_throttle();
#endif
#if defined(EZCORE_SYNTH_LAZY_SAVE)
    g_serialization_ready = true;
#endif
    if (input_poll_cb) input_poll_cb();

#ifdef EZCORE_SYNTH_DYNAMIC_AV
    /* The picture changes mid-session, the way a resolution switch or a
     * vertical arcade game does. The calls are made once each, at known
     * frames, so a host that follows them and one that declines them are
     * told apart by what it reports afterwards. */
    if (g_state.frame_counter == SYNTH_SWITCH_FRAME) {
        bool geo, avi, rot, over, refresh;
        av_calls(&geo, &avi, &rot, &over, &refresh);
        g_dyn_width = DYN_WIDTH;
        g_dyn_height = DYN_HEIGHT;
    } else if (g_state.frame_counter == SYNTH_ASPECT_FRAME) {
        struct retro_game_geometry geo = {DYN_WIDTH, DYN_HEIGHT, WIDTH, HEIGHT, 1.5f};
        env_cb(RETRO_ENVIRONMENT_SET_GEOMETRY, &geo);
    } else if (g_state.frame_counter == SYNTH_ROTATE_FRAME) {
        /* A different value than the first request, so a frontend that keeps
         * the old one instead of replacing it is caught. */
        unsigned rotation = 3;
        env_cb(RETRO_ENVIRONMENT_SET_ROTATION, &rotation);
    }
#endif

    if (input_state_cb) {
#if defined(EZCORE_SYNTH_ALL_PORTS)
        g_state.button_state = poll_all_ports();
#else
        uint32_t mask = 0;
        for (unsigned id = 0; id < 16; id++) {
            if (input_state_cb(0, RETRO_DEVICE_JOYPAD, 0, id))
                mask |= (1u << id);
        }
        g_state.button_state = mask;
#endif
    }

#if defined(EZCORE_SYNTH_LEGACY_SRAM_INPUT)
    if (g_state.button_state) g_legacy_sram[0] = 0x5A;
#endif

#if defined(EZCORE_SYNTH_FILE_SAVE)
    /* Count the frames this session ran into the save, with one high bit when
     * a save was present at load. A restored session therefore writes a
     * different file from a fresh one that ran the same frames.
     * EZCORE_SYNTH_FILE_SAVE_ON_INPUT is a game that saves only when the
     * player asks (its save menu): with no confirm press there is nothing to
     * write, so an inherited save cannot be mistaken for one the route made. */
#if defined(EZCORE_SYNTH_FILE_SAVE_ON_INPUT)
    if (g_state.button_state) {
#endif
    g_file_save_written = g_state.frame_counter + 1 +
                          (g_file_save_loaded ? FILE_SAVE_LOADED_BIT : 0u)
#if defined(EZCORE_SYNTH_VMU_CARD)
                          + (g_vmu_card_loaded ? VMU_CARD_LOADED_BIT : 0u)
#endif
#if defined(EZCORE_SYNTH_FILE_SAVE_NESTED)
                          + (g_file_save_nested_loaded ? FILE_SAVE_NESTED_LOADED_BIT : 0u)
#endif
                          ;
#if defined(EZCORE_SYNTH_FILE_SAVE_ON_INPUT)
    }
#endif
#endif

#if defined(EZCORE_SYNTH_WRITE_DIRS)
    /* A core that keeps its own files beside the ones the frontend names:
     * mupen64plus wrote its ini into the working directory and a sweep found
     * it in the repository root. With both directories answered, everything
     * this fixture writes lands inside them and nothing in the cwd.
     *
     * The answers are also recorded next to the content, because the test has
     * to see them when no directory is configured: writing into "." and
     * writing into an absolute path then land in the same folder, so the
     * location alone cannot tell the two answers apart. */
    const char *sys_dir = NULL, *save_dir = NULL;
    if (env_cb) {
        env_cb(RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY, &sys_dir);
        env_cb(RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY, &save_dir);
    }
    if (g_state.frame_counter == 0 && g_content_path[0]) {
        char record[1200];
        const char *slash = strrchr(g_content_path, '/');
        int dir_len = slash ? (int)(slash - g_content_path) : 0;
        snprintf(record, sizeof(record), "%.*s/synth-dir-answer.txt", dir_len,
                 g_content_path);
        FILE *rf = fopen(record, "wb");
        if (rf) {
            fprintf(rf, "system=%s\nsave=%s\n", sys_dir ? sys_dir : "(none)",
                    save_dir ? save_dir : "(none)");
            fclose(rf);
        }
    }
    if (sys_dir && save_dir && g_state.frame_counter == 0) {
        char path[1200];
        FILE *f;
        snprintf(path, sizeof(path), "%s/synth-system.cfg", sys_dir);
        if ((f = fopen(path, "wb"))) { fputs("system\n", f); fclose(f); }
        snprintf(path, sizeof(path), "%s/synth-save.dat", save_dir);
        if ((f = fopen(path, "wb"))) { fputs("save\n", f); fclose(f); }
    }
#endif

#if defined(EZCORE_SYNTH_GROWING_SAVE)
    /* The content mounts on the first input, after the boot size was read. */
    if (g_state.button_state) g_growing_mounted = true;
#endif
#if defined(EZCORE_SYNTH_SRAM_RESIZED)
    /* The game reads the save region once gameplay starts: the cart type is
     * detected then and the region shrinks to the cart's real size, the same
     * buffer with a smaller size, as mGBA's savedata does. The game then
     * writes its save into the region while the button is held. */
    if (g_state.button_state) {
        g_resized_size = 32768;
        g_resized_sram[0] = 0x44;
        g_resized_sram[1] = 0x41;
        g_resized_sram[3] = (unsigned char)g_state.frame_counter;
    } else if (g_resized_size == 32768) {
        /* The game's save stays in the cart after the button is released. */
        g_resized_sram[2] = 0x53;
    }
#endif
#if defined(EZCORE_SYNTH_LATE_SRAM_WRITE)
    /* The game saves after the button is released, as µCity does once the
     * player confirms the slot: it first clears the bank it saves to, then
     * copies its data in over SYNTH_LATE_WRITE_FRAMES frames. The region is
     * still uniform at the release frame, so a check that stops there sees
     * no save. */
    if (g_state.button_state) {
        /* The save flow clears the bank it writes to, as µCity's CityMapSave
         * does when the slot is confirmed: from here on the region is erased
         * until the copy below fills it. Only when the copy is actually
         * pending -- a restored save is left alone until the game saves. */
        g_late_pressed = true;
    } else if (g_late_pressed && !g_late_write_left && !g_late_delay) {
        /* The copy starts a few frames after the release, as µCity's does
         * while it closes the slot menu. A check that stops at the release
         * frame reads the erased region and sees no save. */
        g_late_pressed = false;
        g_late_delay = 3;
    } else if (g_late_delay && !--g_late_delay) {
        memset(g_late_sram, 0xFF, sizeof(g_late_sram));
        g_late_write_left = SYNTH_LATE_WRITE_FRAMES;
    }
    if (g_late_write_left) {
        g_late_sram[SYNTH_LATE_WRITE_FRAMES - g_late_write_left] =
            (unsigned char)(0x40 + g_late_write_left);
        g_late_write_left--;
    }
#endif
    g_state.frame_counter++;
#if defined(EZCORE_SYNTH_REQUIRE_DIR)
    /* Without the expanded location the synthetic engine is stuck on a flat
     * screen and produces no sound, just like an engine that found no data. */
    if (!g_dir_ready) {
        if (video_cb) {
            static uint32_t flat[FRAME_CAP];
            for (int i = 0; i < FRAME_CAP; i++) flat[i] = 0x00777777u;
            video_cb(flat, WIDTH, HEIGHT, (size_t)WIDTH * 4);
        }
        return;
    }
#endif

#if defined(EZCORE_SYNTH_ALL_PORTS)
    int16_t sample = (int16_t)(0x1000 ^ (g_state.button_state & 0xFF));
#else
    uint8_t btn_lo = (uint8_t)(g_state.button_state & 0x00FF);
    int16_t sample = (int16_t)(0x1000 ^ btn_lo);
#endif
#if defined(EZCORE_SYNTH_CONTROLLER_INFO)
    /* The device retro_set_controller_port_device last gave each port, one
     * port per sample, so a host test reads the whole port set from audio.
     * g_port_echo counts frames since load, independent of the game-visible
     * frame counter, so the first frame after load echoes port 0. */
    sample = (int16_t)(0x2000 + (g_port_device[g_port_echo % 4] & 0xFF));
    g_port_echo++;
#endif

#if defined(EZCORE_SYNTH_AUDIO_HEAD_ONLY)
    /* Frames 0..45 only: the play spec's last event releases at frame 46.
     * Audio after that must be silent so the measured RMS window is exact. */
    if (g_state.frame_counter >= 46) sample = 0;
#endif
    static int16_t audio_buf[2048];
    for (size_t i = 0; i < AUDIO_FRAMES_PER_RUN; i++) {
        /* The probe value rides on a quiet tone instead of being the whole
         * output. A constant sample is a DC level: it carries no sound a
         * listener hears, and a frontend that measures sound (as the play
         * harness does) rightly reports it as silence whatever its value.
         *
         * The tone restarts at every frame, so its first sample is exactly
         * zero and sample 0 of each frame is still the probe value the
         * native tests read -- while the rest of the frame is a real tone
         * they would not mistake for silence. */
        double tone = TONE_AMPLITUDE * sin((double)i * 2.0 * 3.14159265358979323846 *
                                          TONE_HZ / SAMPLE_RATE);
        int16_t v = (int16_t)((double)sample + tone);
        audio_buf[i * 2]     = v;
        audio_buf[i * 2 + 1] = v;
    }
    if (audio_batch_cb) audio_batch_cb(audio_buf, AUDIO_FRAMES_PER_RUN);
    else if (audio_sample_cb) {
        for (size_t i = 0; i < AUDIO_FRAMES_PER_RUN; i++)
            audio_sample_cb(audio_buf[i * 2], audio_buf[i * 2 + 1]);
    }

    if (video_cb) {
        static uint32_t frame_buf[FRAME_CAP];
#ifdef EZCORE_SYNTH_RESIZING
        /* A picture that changes size every few frames, each frame a single
         * flat colour, so a reader of a torn or recycled frame sees two. */
        static const unsigned sizes[3][2] = {
            {WIDTH, HEIGHT}, {192, 160}, {224, 192},
        };
        unsigned pick = (g_state.frame_counter / 4u) % 3u;
        unsigned w = sizes[pick][0], h = sizes[pick][1];
        uint32_t flat = ((g_state.frame_counter * 7919u) & 0xFFFFFFu) | 1u;
        for (unsigned i = 0; i < w * h; i++) frame_buf[i] = flat;
        video_cb(frame_buf, w, h, (size_t)w * 4);
#else
        render_frame(frame_buf);
#ifdef EZCORE_SYNTH_DYNAMIC_AV
        video_cb(frame_buf, g_dyn_width, g_dyn_height,
                 (size_t)g_dyn_width * 4);
#else
        video_cb(frame_buf, WIDTH, HEIGHT, (size_t)WIDTH * 4);
#endif
#endif
    }
}

size_t retro_serialize_size(void) {
#if defined(EZCORE_SYNTH_NO_SAVE)
    /* A core that has no save states at all, like the LCD-handheld one:
     * the app must learn this from OPEN, not from a failed SAVE. */
    return 0;
#else
#if defined(EZCORE_SYNTH_LAZY_SAVE)
    /* A core whose size is unavailable before the first frame. */
    if (!g_serialization_ready) return 0;
#endif
#if defined(EZCORE_SYNTH_GROWING_SAVE)
    /* Before the content mounts the size is the engine state alone; after,
     * it carries the content's tail too. */
    return sizeof(g_state) + (g_growing_mounted ? SYNTH_GROWING_SAVE_TAIL : 0);
#else
    return sizeof(g_state);
#endif
#endif
}

bool retro_serialize(void *data, size_t size) {
#if defined(EZCORE_SYNTH_SAVE_FAIL)
    /* A core that reports a snapshot size but refuses to serialize. The
     * harness must still collect frame and audio evidence from the session. */
    (void)data; (void)size;
    return false;
#else
#if defined(EZCORE_SYNTH_GROWING_SAVE)
    /* A short buffer is refused the way DOSBox-pure refuses it; the bytes it
     * writes carry the engine state followed by the mounted content's tail. */
    size_t need = sizeof(g_state) + (g_growing_mounted ? SYNTH_GROWING_SAVE_TAIL : 0);
    if (size < need) return false;
    if (g_growing_mounted)
        memcpy((unsigned char *)data + sizeof(g_state), g_growing_tail,
               SYNTH_GROWING_SAVE_TAIL);
#else
    if (size < sizeof(g_state)) return false;
#endif
    memcpy(data, &g_state, sizeof(g_state));
    return true;
#endif
}

bool retro_unserialize(const void *data, size_t size) {
    if (size < sizeof(g_state)) return false;
    memcpy(&g_state, data, sizeof(g_state));
#if defined(EZCORE_SYNTH_VOLATILE_FRAME)
    g_volatile_frame_after_load = true;
#endif
#if defined(EZCORE_SYNTH_VOLATILE_FRAMES2)
    g_volatile_frames_after_load = 2;
#endif
#if defined(EZCORE_SYNTH_SAVE_DIVERGE)
    /* A deliberately wrong snapshot: the loaded state really is different,
     * so every replayed frame must differ even after the settling frame. */
    g_state.frame_counter++;
#endif
    return true;
}

#if !defined(EZCORE_SYNTH_NO_CHEAT) && \
    !defined(EZCORE_SYNTH_NO_CHEAT_RESET)
void retro_cheat_reset(void) { g_cheat_reset_seen = true; }
#endif

#if !defined(EZCORE_SYNTH_NO_CHEAT) && \
    !defined(EZCORE_SYNTH_NO_CHEAT_SET)
void retro_cheat_set(unsigned index, bool enabled, const char *code) {
    (void)index; (void)enabled; (void)code;
    g_cheat_set_seen = true;
}
#endif

#if !defined(EZCORE_SYNTH_NO_PORT_DEVICE)
void retro_set_controller_port_device(unsigned port, unsigned device) {
#if defined(EZCORE_SYNTH_CONTROLLER_INFO)
    /* A fresh load starts its ports at the libretro default, the way a real
     * core resets its console in retro_load_game, so a device set before the
     * load is only still in effect if the host sends it again afterwards. */
    if (g_loaded_once) {
        if (port < 4) g_port_device[port] = device;
        return;
    }
    (void)port; (void)device;
#else
    (void)port; (void)device;
#endif
}
#endif
