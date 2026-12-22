// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* synth_shutdown_core.c -- minimal libretro core that asks to shut down.
 *
 * NOT a real emulator. After EZCORE_SYNTH_SHUTDOWN_AFTER frames (default 3)
 * it calls RETRO_ENVIRONMENT_SHUTDOWN from inside retro_run, the way ScummVM
 * does when its main loop returns, and keeps drawing frames afterwards.
 *
 * Every retro_run appends one line, "<run number> <what the host answered>"
 * ("asked" or "accepted"), to EZCORE_SYNTH_SHUTDOWN_FILE. The test reads the
 * file back: the last line proves how many frames the runtime ran, so a
 * runtime that keeps calling retro_run after the request fails the test
 * instead of hanging on a core whose emulation is gone.
 */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "libretro.h"

static retro_environment_t env_cb;
static retro_video_refresh_t video_cb;
static uint32_t g_fb[4 * 4];
static unsigned g_run;
static FILE *g_file;

static unsigned shutdown_after(void) {
   const char *n = getenv("EZCORE_SYNTH_SHUTDOWN_AFTER");
   return n ? (unsigned)strtoul(n, NULL, 10) : 3;
}

void retro_set_environment(retro_environment_t cb) { env_cb = cb; }
void retro_set_video_refresh(retro_video_refresh_t cb) { video_cb = cb; }
void retro_set_audio_sample(retro_audio_sample_t cb) { (void)cb; }
void retro_set_audio_sample_batch(retro_audio_sample_batch_t cb) { (void)cb; }
void retro_set_input_poll(retro_input_poll_t cb) { (void)cb; }
void retro_set_input_state(retro_input_state_t cb) { (void)cb; }

void retro_init(void) {
   const char *path = getenv("EZCORE_SYNTH_SHUTDOWN_FILE");
   if (path) g_file = fopen(path, "w");
   g_run = 0;
}
void retro_deinit(void) {
   if (g_file) g_file = (fclose(g_file), NULL);
}
unsigned retro_api_version(void) { return RETRO_API_VERSION; }

void retro_get_system_info(struct retro_system_info *info) {
   memset(info, 0, sizeof(*info));
   info->library_name = "ezSynthShutdown";
   info->library_version = "1";
   info->valid_extensions = "bin";
   info->need_fullpath = true;
}

void retro_get_system_av_info(struct retro_system_av_info *info) {
   memset(info, 0, sizeof(*info));
   info->geometry.base_width = 4;
   info->geometry.base_height = 4;
   info->geometry.max_width = 4;
   info->geometry.max_height = 4;
   info->timing.fps = 60.0;
   info->timing.sample_rate = 48000.0;
}

void retro_set_controller_port_device(unsigned port, unsigned device) {
   (void)port; (void)device;
}
void retro_reset(void) { g_run = 0; }

void retro_run(void) {
   g_run++;
   const char *answer = "";
   if (g_run == shutdown_after() && env_cb) {
      answer = env_cb(RETRO_ENVIRONMENT_SHUTDOWN, NULL) ? " accepted" : " asked";
   }
   if (g_file) {
      fprintf(g_file, "%u%s\n", g_run, answer);
      fflush(g_file);
   }
   if (video_cb) video_cb(g_fb, 4, 4, 4 * sizeof(uint32_t));
}

size_t retro_serialize_size(void) { return 0; }
bool retro_serialize(void *data, size_t size) { (void)data; (void)size; return false; }
bool retro_unserialize(const void *data, size_t size) { (void)data; (void)size; return false; }
void retro_cheat_reset(void) {}
void retro_cheat_set(unsigned i, bool e, const char *c) { (void)i; (void)e; (void)c; }

bool retro_load_game(const struct retro_game_info *game) { (void)game; return true; }
bool retro_load_game_special(unsigned t, const struct retro_game_info *g, size_t n) {
   (void)t; (void)g; (void)n; return false;
}
void retro_unload_game(void) {}
unsigned retro_get_region(void) { return RETRO_REGION_NTSC; }
void *retro_get_memory_data(unsigned id) { (void)id; return NULL; }
size_t retro_get_memory_size(unsigned id) { (void)id; return 0; }
