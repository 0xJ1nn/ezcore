// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* synth_memory_core.c — a minimal libretro core that publishes a memory map
 * and applies plain address/value cheat codes to it.
 *
 * NOT a real emulator. It exists so the runtime, the host process and the app
 * can prove the memory-search path end to end: a value is seeded in WRAM, a
 * search finds its address, a code built for that address is handed to
 * retro_cheat_set, and reading the region back shows the write.
 *
 * The code syntax is the plain Action Replay shape "AAAAAAAABBBBBBBB"
 * (eight-digit address, eight-digit 32-bit value, an optional space between
 * them), which is what a player would build from a search result. Offsets
 * inside WRAM only; anything else is ignored, as a core would ignore a code
 * for memory it does not map.
 *
 * The core also publishes a read-only region: a search must not offer it,
 * because no code can write there.
 */
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "libretro.h"

#define WRAM_BASE 0x03000000u
#define WRAM_LEN 0x100u
#define ROM_BASE 0x08000000u
#define ROM_LEN 0x40u

/* Marker the tests search for; deliberately not zero so an equal search has
 * exactly one answer per width. */
#define WRAM_MARKER_OFFSET 0x10u
#define WRAM_MARKER_VALUE 0x42u

static uint8_t g_wram[WRAM_LEN];
static uint8_t g_rom[ROM_LEN];
static retro_environment_t g_env_cb;
static bool g_have_content;

static struct retro_memory_descriptor g_mem_descs[] = {
   {
      .flags      = RETRO_MEMDESC_SYSTEM_RAM,
      .ptr        = g_wram,
      .offset     = 0,
      .start      = WRAM_BASE,
      .select     = 0,
      .disconnect = 0,
      .len        = WRAM_LEN,
      .addrspace  = "WRAM",
   },
   {
      .flags      = RETRO_MEMDESC_CONST,
      .ptr        = g_rom,
      .offset     = 0,
      .start      = ROM_BASE,
      .select     = 0,
      .disconnect = 0,
      .len        = ROM_LEN,
      .addrspace  = "ROM",
   },
};

static struct retro_memory_map g_memory_map = {
   .descriptors     = g_mem_descs,
   .num_descriptors = 2,
};

unsigned retro_api_version(void) { return RETRO_API_VERSION; }

void retro_get_system_info(struct retro_system_info *info) {
   info->library_name     = "ezTest Memory";
   info->library_version  = "1.0.0";
   info->valid_extensions = "mem";
   info->need_fullpath    = false;
   info->block_extract    = false;
}

void retro_get_system_av_info(struct retro_system_av_info *av) {
   av->geometry.base_width   = 256;
   av->geometry.base_height  = 240;
   av->geometry.max_width    = 256;
   av->geometry.max_height   = 240;
   av->geometry.aspect_ratio = (float)256 / (float)240;
   av->timing.fps            = 60.0;
   av->timing.sample_rate    = 44100.0;
}

void retro_set_environment(retro_environment_t cb) {
   g_env_cb = cb;
   if (!g_env_cb) return;
   enum retro_pixel_format fmt = RETRO_PIXEL_FORMAT_XRGB8888;
   g_env_cb(RETRO_ENVIRONMENT_SET_PIXEL_FORMAT, &fmt);
   g_env_cb(RETRO_ENVIRONMENT_SET_MEMORY_MAPS, (void *)&g_memory_map);
}

void retro_set_video_refresh(retro_video_refresh_t cb) { (void)cb; }
void retro_set_audio_sample(retro_audio_sample_t cb) { (void)cb; }
void retro_set_audio_sample_batch(retro_audio_sample_batch_t cb) { (void)cb; }
void retro_set_input_poll(retro_input_poll_t cb) { (void)cb; }
void retro_set_input_state(retro_input_state_t cb) { (void)cb; }

void retro_init(void) {}
void retro_deinit(void) {}

bool retro_load_game(const struct retro_game_info *game) {
   (void)game;
   for (unsigned i = 0; i < WRAM_LEN; i++) {
      g_wram[i] = (uint8_t)(i * 3u + 1u);
   }
   g_wram[WRAM_MARKER_OFFSET] = WRAM_MARKER_VALUE;
   g_wram[WRAM_MARKER_OFFSET + 1] = 0;
   g_wram[WRAM_MARKER_OFFSET + 2] = 0;
   g_wram[WRAM_MARKER_OFFSET + 3] = 0;
   for (unsigned i = 0; i < ROM_LEN; i++) g_rom[i] = 0x11;
   g_have_content = true;
   /* Registration is only meaningful after the map's storage exists, so it
    * is re-announced here for hosts that ignore the first call. */
   if (g_env_cb)
      g_env_cb(RETRO_ENVIRONMENT_SET_MEMORY_MAPS, (void *)&g_memory_map);
   return true;
}

void retro_unload_game(void) { g_have_content = false; }

void retro_run(void) {
   if (!g_have_content) return;
   /* A little movement, so a search over several frames sees change without
    * the marker changing. */
   g_wram[0] = (uint8_t)(g_wram[0] + 1u);
}

void retro_reset(void) {
   g_wram[0] = 1;
}

void retro_cheat_reset(void) {}

/* Plain Action Replay write: eight hex digits of address, eight of value. */
void retro_cheat_set(unsigned index, bool enabled, const char *code) {
   (void)index;
   if (!enabled || !code) return;
   char clean[32];
   size_t out = 0;
   for (const char *p = code; *p && out + 1 < sizeof(clean); p++) {
      if (*p == ' ' || *p == '\t') continue;
      clean[out++] = *p;
   }
   clean[out] = '\0';
   if (out != 16) return;
   char addr_text[9];
   memcpy(addr_text, clean, 8);
   addr_text[8] = '\0';
   char value_text[9];
   memcpy(value_text, clean + 8, 8);
   value_text[8] = '\0';
   char *end = NULL;
   unsigned long addr = strtoul(addr_text, &end, 16);
   if (!end || *end) return;
   unsigned long value = strtoul(value_text, &end, 16);
   if (!end || *end) return;
   if (addr < WRAM_BASE || addr + 4 > WRAM_BASE + WRAM_LEN) return;
   unsigned long offset = addr - WRAM_BASE;
   for (unsigned i = 0; i < 4; i++) {
      g_wram[offset + i] = (uint8_t)((value >> (8u * i)) & 0xFFu);
   }
}

size_t retro_serialize_size(void) { return 0; }
bool retro_serialize(void *data, size_t size) {
   (void)data; (void)size;
   return false;
}
bool retro_unserialize(const void *data, size_t size) {
   (void)data; (void)size;
   return false;
}

void *retro_get_memory_data(unsigned id) {
   return id == RETRO_MEMORY_SYSTEM_RAM ? g_wram : NULL;
}

size_t retro_get_memory_size(unsigned id) {
   return id == RETRO_MEMORY_SYSTEM_RAM ? WRAM_LEN : 0;
}

void retro_set_controller_port_device(unsigned port, unsigned device) {
   (void)port; (void)device;
}
