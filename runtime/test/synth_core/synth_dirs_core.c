// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* synth_dirs_core.c - a core that asks for every directory the frontend can
 * name and writes a file into each answer.
 *
 * NOT a real emulator. A core keeps its own files beside the game, and where
 * it may keep them is decided by these environment calls, not by the core:
 * GET_SYSTEM_DIRECTORY, GET_SAVE_DIRECTORY, GET_CORE_ASSETS_DIRECTORY (the
 * obsolete alias GET_CONTENT_DIRECTORY is the same number) and
 * GET_LIBRETRO_PATH. GET_VFS_INTERFACE is asked too and only recorded: it is
 * a function table, not a folder, so a frontend that declines it makes cores
 * fall back to plain file calls rather than to the working directory.
 *
 * Every answer is written into one file per call inside the directory it
 * answered (`dirprobe-<call>.txt`), so a frontend that answers "." or the
 * working directory leaves the core's files there -- which is exactly what
 * the test in test_core_folders.c fails on. The answers themselves are
 * recorded in `dirprobe-answers.txt` next to the content file, because the
 * test has to tell "answered with an absolute path" from "answered with a
 * relative one" when both point at the same place. GET_LIBRETRO_PATH names
 * the core file, so its folder is what the probe writes into.
 */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "libretro.h"

static retro_environment_t g_env_cb;
static retro_video_refresh_t g_video_cb;
static char g_content_path[1200];
static uint32_t g_frame[4 * 4];

unsigned retro_api_version(void) { return RETRO_API_VERSION; }

void retro_get_system_info(struct retro_system_info *info) {
  info->library_name = "ezTest Directories";
  info->library_version = "1.0.0";
  info->valid_extensions = "synth";
  info->need_fullpath = false;
  info->block_extract = false;
}

void retro_get_system_av_info(struct retro_system_av_info *av) {
  av->geometry.base_width = 4;
  av->geometry.base_height = 4;
  av->geometry.max_width = 4;
  av->geometry.max_height = 4;
  av->geometry.aspect_ratio = 1.0f;
  av->timing.fps = 60.0;
  av->timing.sample_rate = 44100.0;
}

void retro_set_environment(retro_environment_t cb) { g_env_cb = cb; }
void retro_set_video_refresh(retro_video_refresh_t cb) { g_video_cb = cb; }
void retro_set_audio_sample(retro_audio_sample_t cb) { (void)cb; }
void retro_set_audio_sample_batch(retro_audio_sample_batch_t cb) { (void)cb; }
void retro_set_input_poll(retro_input_poll_t cb) { (void)cb; }
void retro_set_input_state(retro_input_state_t cb) { (void)cb; }

void retro_init(void) {}
void retro_deinit(void) {}

/* Asks one directory call and writes a file into the answer. Returns the
 * answer (or NULL) so the caller can record it. `file_answer` marks a call
 * that names a file (GET_LIBRETRO_PATH): the probe then writes into its
 * folder, which is what a core loading an asset beside its library does. */
static const char *ask(unsigned cmd, const char *name, char *record,
                       size_t record_len, bool file_answer) {
  const char *dir = NULL;
  bool ok = g_env_cb ? g_env_cb(cmd, &dir) : false;
  if (!ok || !dir) {
    snprintf(record, record_len, "%s=(none)", name);
    return NULL;
  }
  snprintf(record, record_len, "%s=%s", name, dir);
  if (dir[0]) {
    char folder[1300];
    snprintf(folder, sizeof(folder), "%s", dir);
    if (file_answer) {
      char *slash = strrchr(folder, '/');
#ifdef _WIN32
      char *backslash = strrchr(folder, '\\');
      if (!slash || (backslash && backslash > slash)) slash = backslash;
#endif
      if (slash && slash != folder) *slash = '\0';
    }
    char path[1400];
    snprintf(path, sizeof(path), "%s/dirprobe-%s.txt", folder, name);
    FILE *f = fopen(path, "wb");
    if (f) {
      fputs("written by the directory probe core\n", f);
      fclose(f);
    }
  }
  return dir;
}

bool retro_load_game(const struct retro_game_info *game) {
  if (game && game->path) snprintf(g_content_path, sizeof(g_content_path), "%s", game->path);
  if (!g_env_cb) return true;
  char rec[5][1300];
  ask(RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY, "system", rec[0], sizeof(rec[0]), false);
  ask(RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY, "save", rec[1], sizeof(rec[1]), false);
  ask(RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY, "assets", rec[2], sizeof(rec[2]), false);
  ask(RETRO_ENVIRONMENT_GET_LIBRETRO_PATH, "core", rec[3], sizeof(rec[3]), true);
  struct retro_vfs_interface_info vfs;
  memset(&vfs, 0, sizeof(vfs));
  vfs.required_interface_version = 3;
  bool vfs_ok = g_env_cb(RETRO_ENVIRONMENT_GET_VFS_INTERFACE, &vfs);
  snprintf(rec[4], sizeof(rec[4]), "vfs=%s", vfs_ok ? "yes" : "no");
  /* The answers land next to the content, inside the test's work folder,
   * so the test reads them even when every answer is wrong. */
  if (g_content_path[0]) {
    char path[1300];
    snprintf(path, sizeof(path), "%s.dirprobe-answers.txt", g_content_path);
    FILE *f = fopen(path, "wb");
    if (f) {
      for (int i = 0; i < 5; i++) fprintf(f, "%s\n", rec[i]);
      fclose(f);
    }
  }
  return true;
}

void retro_unload_game(void) {}

void retro_run(void) {
  if (g_video_cb) g_video_cb(g_frame, 4, 4, 4 * sizeof(uint32_t));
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
