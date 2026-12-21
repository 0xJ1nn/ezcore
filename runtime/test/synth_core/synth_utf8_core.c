// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* synth_utf8_core.c - a core that keeps a file next to itself, addressed by
 * a path the frontend built.
 *
 * NOT a real emulator. The runtime's whole file surface is UTF-8 paths, and
 * on Windows the ANSI calls cannot open a folder named 日本語 at all. This
 * core proves the path survives the trip: it is loaded from such a folder
 * (the frontend's dlopen/LoadLibrary path), is loaded with content from one,
 * is handed SAVE and SYSTEM directories inside one, writes its own file
 * there, and reads back the file the runtime restored into its save folder.
 *
 * The content is a text file the test writes: "marker=<hex>\n", where the
 * marker is what retro_load_game must see byte for byte.
 */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "libretro.h"

/* A core sees only the libretro ABI, not the runtime's headers; this test
 * core is built against the path seam's header alone so its own save file
 * reaches a non-ASCII folder on every platform. */
#include "ezcore_path.h"

static retro_environment_t g_env_cb;
static unsigned g_marker_seen;
static char g_save_dir[1024];
static char g_system_dir[1024];

unsigned retro_api_version(void) { return RETRO_API_VERSION; }

void retro_get_system_info(struct retro_system_info *info) {
  info->library_name = "ezTest UTF-8 Paths";
  info->library_version = "1.0.0";
  info->valid_extensions = "synth";
  info->need_fullpath = false;
  info->block_extract = false;
}

void retro_get_system_av_info(struct retro_system_av_info *av) {
  av->geometry.base_width = 8;
  av->geometry.base_height = 8;
  av->geometry.max_width = 8;
  av->geometry.max_height = 8;
  av->geometry.aspect_ratio = 1.0f;
  av->timing.fps = 60.0;
  av->timing.sample_rate = 44100.0;
}

void retro_set_environment(retro_environment_t cb) { g_env_cb = cb; }
void retro_set_video_refresh(retro_video_refresh_t cb) { (void)cb; }
void retro_set_audio_sample(retro_audio_sample_t cb) { (void)cb; }
void retro_set_audio_sample_batch(retro_audio_sample_batch_t cb) { (void)cb; }
void retro_set_input_poll(retro_input_poll_t cb) { (void)cb; }
void retro_set_input_state(retro_input_state_t cb) { (void)cb; }

void retro_init(void) {}
void retro_deinit(void) {}

bool retro_load_game(const struct retro_game_info *game) {
  if (!game || !game->data || game->size == 0) return false;
  const char *text = (const char *)game->data;
  g_marker_seen = 0;
  if (sscanf(text, "marker=%x", &g_marker_seen) != 1) return false;
  if (g_env_cb) {
    const char *dir = NULL;
    if (g_env_cb(RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY, &dir) && dir)
      snprintf(g_save_dir, sizeof(g_save_dir), "%s", dir);
    dir = NULL;
    if (g_env_cb(RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY, &dir) && dir)
      snprintf(g_system_dir, sizeof(g_system_dir), "%s", dir);
  }
  return true;
}

void retro_unload_game(void) {}

void retro_run(void) {
  /* A file of its own in the save folder, named for the marker it read, so
   * the test sees both that the write landed and what the core saw. */
  char path[1300];
  snprintf(path, sizeof(path), "%s/utf8-%x.txt", g_save_dir, g_marker_seen);
  FILE *f = ezcore_fopen(path, "wb");
  if (f) {
    fprintf(f, "marker=%x\nsystem=%s\n", g_marker_seen, g_system_dir);
    fclose(f);
  }
}

void retro_reset(void) {}
void retro_cheat_reset(void) {}
void retro_cheat_set(unsigned index, bool enabled, const char *code) {
  (void)index;
  (void)enabled;
  (void)code;
}
size_t retro_serialize_size(void) { return 0; }
bool retro_serialize(void *data, size_t size) {
  (void)data;
  (void)size;
  return false;
}
bool retro_unserialize(const void *data, size_t size) {
  (void)data;
  (void)size;
  return false;
}
void *retro_get_memory_data(unsigned id) {
  (void)id;
  return NULL;
}
size_t retro_get_memory_size(unsigned id) {
  (void)id;
  return 0;
}
void retro_set_controller_port_device(unsigned port, unsigned device) {
  (void)port;
  (void)device;
}
