// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* synth_play_core.c -- the synthetic core's play-harness fixtures.
 *
 * NOT a real emulator. Each build variant is one behaviour the ezplay
 * harness's video and audio checks have to tell apart, chosen at compile
 * time:
 *
 *   EZCORE_PLAY_ANIMATED_IGNORES_INPUT
 *       The picture animates on its own and never looks at input: an
 *       "any change after a press" check passes it wrongly, a check that
 *       compares against a control run of the same route does not.
 *   EZCORE_PLAY_REACTS_LATE
 *       The picture is still until a press, then changes five frames
 *       after the release: a check that only looks at the release frame
 *       misses a real reaction.
 *   EZCORE_PLAY_REACTS_AT_ONCE
 *       The picture is still until a press and changes on the frame the
 *       press is applied: the plain case that must pass.
 *   EZCORE_PLAY_RUN_VARIES
 *       Every session renders a different picture from the same input,
 *       like a core seeded from the clock: a reaction cannot be told
 *       from the core's own noise, so the event is "not reproducible".
 *   EZCORE_PLAY_AUDIO_DC
 *       Constant full-scale DC output: silence with an offset, which a
 *       mean-square RMS cannot tell from a loud tone.
 *   EZCORE_PLAY_AUDIO_DC_TONE
 *       The same DC offset with a real 440 Hz tone on top.
 *   EZCORE_PLAY_AUDIO_RAMP
 *       The level ramps from zero to full scale over five seconds: a
 *       slow drift, which is inaudible but carries real power.
 *   EZCORE_PLAY_AUDIO_RAMP_TONE
 *       The same ramp with a 440 Hz tone on top: audible.
 *
 * The picture of the input variants encodes its frame counter, so any two
 * frames differ; the tone variants run at 44100 Hz stereo, 60 fps.
 */
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "libretro.h"

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

#define WIDTH 64
#define HEIGHT 48
#define FPS 60.0
#define SAMPLE_RATE 44100.0
#define AUDIO_FRAMES_PER_RUN 735 /* 44100 / 60 */
#define LATE_FRAMES 5
/* The tone the "real sound" variants carry, and its level. */
#define TONE_HZ 440.0
#define TONE_LEVEL 0.25

static retro_environment_t env_cb;
static retro_video_refresh_t video_cb;
static retro_audio_sample_batch_t audio_batch_cb;
static retro_input_poll_t input_poll_cb;
static retro_input_state_t input_state_cb;

static uint32_t g_frame;
static bool g_pressed;
static uint32_t g_change_at;
static double g_phase;
#if defined(EZCORE_PLAY_RUN_VARIES)
static uint32_t g_run_seed;
#endif

static bool button_held(void) {
    if (!input_state_cb) return false;
    for (unsigned id = 0; id < 16; id++)
        if (input_state_cb(0, RETRO_DEVICE_JOYPAD, 0, id)) return true;
    return false;
}

void retro_init(void) { }
void retro_deinit(void) { }

unsigned retro_api_version(void) { return RETRO_API_VERSION; }

void retro_get_system_info(struct retro_system_info *info) {
    info->library_name = "ezTest Play";
    info->library_version = "1.0.0";
    info->valid_extensions = "synth";
    info->need_fullpath = false;
    info->block_extract = false;
}

void retro_get_system_av_info(struct retro_system_av_info *av) {
    av->geometry.base_width = WIDTH;
    av->geometry.base_height = HEIGHT;
    av->geometry.max_width = WIDTH;
    av->geometry.max_height = HEIGHT;
    av->geometry.aspect_ratio = (float)WIDTH / (float)HEIGHT;
    av->timing.fps = FPS;
    av->timing.sample_rate = SAMPLE_RATE;
}

void retro_set_environment(retro_environment_t cb) {
    env_cb = cb;
    if (env_cb) {
        enum retro_pixel_format fmt = RETRO_PIXEL_FORMAT_XRGB8888;
        env_cb(RETRO_ENVIRONMENT_SET_PIXEL_FORMAT, &fmt);
    }
}

void retro_set_video_refresh(retro_video_refresh_t cb) { video_cb = cb; }
void retro_set_audio_sample(retro_audio_sample_t cb) { (void)cb; }
void retro_set_audio_sample_batch(retro_audio_sample_batch_t cb) { audio_batch_cb = cb; }
void retro_set_input_poll(retro_input_poll_t cb) { input_poll_cb = cb; }
void retro_set_input_state(retro_input_state_t cb) { input_state_cb = cb; }

bool retro_load_game(const struct retro_game_info *game) {
    (void)game;
    g_frame = 0;
    g_pressed = false;
    g_change_at = 0;
    g_phase = 0.0;
#if defined(EZCORE_PLAY_RUN_VARIES)
    /* Seeded from the clock and from the address of a global, never
     * serialized: two sessions in one process render different pictures
     * from the same input. */
    g_run_seed = (uint32_t)time(NULL) * 2654435761u ^
                 (uint32_t)(uintptr_t)&g_run_seed ^ (uint32_t)clock();
    g_run_seed |= 1u;
#endif
    return true;
}

void retro_unload_game(void) { }

unsigned retro_get_region(void) { return RETRO_REGION_NTSC; }

void *retro_get_memory_data(unsigned id) { (void)id; return NULL; }
size_t retro_get_memory_size(unsigned id) { (void)id; return 0; }

void retro_reset(void) { g_frame = 0; g_pressed = false; }

void retro_set_controller_port_device(unsigned port, unsigned device) {
    (void)port; (void)device;
}

void retro_run(void) {
    if (input_poll_cb) input_poll_cb();
    bool held = button_held();
#if defined(EZCORE_PLAY_REACTS_LATE) || defined(EZCORE_PLAY_REACTS_AT_ONCE)
    /* reacts_at_once changes on the frame the press is read. reacts_late
     * changes five frames after the button is released, the way a game
     * finishes an animation it started on the press: the release frame
     * itself still shows the old picture, so a check that only compares
     * that frame with the one before the press must miss the reaction. */
    if (held && !g_pressed) {
#if defined(EZCORE_PLAY_REACTS_AT_ONCE)
        g_change_at = g_frame;
#endif
    } else if (!held && g_pressed) {
        g_change_at = g_frame + LATE_FRAMES;
    }
    g_pressed = held;
#else
    (void)held;
#endif
    uint32_t level = (uint32_t)(g_frame & 0xFF);
#if defined(EZCORE_PLAY_REACTS_LATE) || defined(EZCORE_PLAY_REACTS_AT_ONCE)
    if (g_change_at && g_frame >= g_change_at) level = (level + 0x80u) & 0xFFu;
#endif
#if defined(EZCORE_PLAY_RUN_VARIES)
    level ^= g_run_seed & 0xFFu;
#endif
    if (video_cb) {
        static uint32_t buf[WIDTH * HEIGHT];
        uint32_t pixel = (level << 16) | ((level * 3u) & 0xFFu) << 8 | (level * 7u) & 0xFFu;
        for (int i = 0; i < WIDTH * HEIGHT; i++) buf[i] = pixel;
        video_cb(buf, WIDTH, HEIGHT, (size_t)WIDTH * 4);
    }
    if (audio_batch_cb) {
        static int16_t audio[AUDIO_FRAMES_PER_RUN * 2];
        for (size_t i = 0; i < AUDIO_FRAMES_PER_RUN; i++) {
            double v = 0.0;
#if defined(EZCORE_PLAY_AUDIO_DC) || defined(EZCORE_PLAY_AUDIO_DC_TONE)
            v += 0.5;
#endif
#if defined(EZCORE_PLAY_AUDIO_RAMP) || defined(EZCORE_PLAY_AUDIO_RAMP_TONE)
            /* The level of the ramp: zero to full scale over five seconds
             * of samples, held at full scale afterwards. */
            double total = 5.0 * SAMPLE_RATE;
            double pos = g_phase;
            v += pos < total ? pos / total : 1.0;
#endif
#if defined(EZCORE_PLAY_AUDIO_DC_TONE) || defined(EZCORE_PLAY_AUDIO_RAMP_TONE)
            v += TONE_LEVEL * sin(g_phase * 2.0 * M_PI * TONE_HZ / SAMPLE_RATE);
#endif
            if (v > 1.0) v = 1.0;
            if (v < -1.0) v = -1.0;
            int16_t sample = (int16_t)(v * 32767.0);
            audio[i * 2] = sample;
            audio[i * 2 + 1] = sample;
            g_phase += 1.0;
        }
        audio_batch_cb(audio, AUDIO_FRAMES_PER_RUN);
    }
    g_frame++;
}

size_t retro_serialize_size(void) { return sizeof(g_frame); }

bool retro_serialize(void *data, size_t size) {
    if (size < sizeof(g_frame)) return false;
    memcpy(data, &g_frame, sizeof(g_frame));
    return true;
}

bool retro_unserialize(const void *data, size_t size) {
    if (size < sizeof(g_frame)) return false;
    memcpy(&g_frame, data, sizeof(g_frame));
    return true;
}
