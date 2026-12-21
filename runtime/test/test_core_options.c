// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_core_options.c — exercises the runtime's P1b core-options &
 * capability-surface env handlers and the ezcore_* host query API.
 *
 * Uses the synthetic options core (synth_options_core.c) which, during
 * retro_set_environment, calls:
 *   - RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION
 *   - RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL   (v1 intl)
 *   - RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2     (v2 — overwrites INTL)
 *   - RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS
 *   - RETRO_ENVIRONMENT_SET_CONTROLLER_INFO
 *   - RETRO_ENVIRONMENT_SET_MEMORY_MAPS
 *
 * The synth core additionally zeros all its static data inside
 * retro_load_game, so any pointer the runtime merely stashed (rather
 * than deep-copying) would be gone — proving ownership transfer.
 *
 * Exit: 0 = pass, 1-9 = step that failed.
 */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* libretro.h for the RETRO_DEVICE_* ids the controller-info assertions
 * compare against. ezcore_runtime.h is the ezCORE-owned ABI and does not
 * carry them. */
#include <libretro.h>

#include "ezcore_runtime.h"
#include "test_env_util.h"

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) {                                                             \
      fprintf(stderr, "FAIL: %s\n", msg);                                      \
      return 1;                                                                \
    } else {                                                                   \
      printf("ok: %s\n", msg);                                                 \
    }                                                                          \
  } while (0)

static int g_disk_lines, g_rumble_lines;
static void count_log(int level, const char *msg, void *user) {
  (void)level; (void)user;
  if (strstr(msg, "unsupported") && strstr(msg, "SET_DISK_CONTROL_INTERFACE")) g_disk_lines++;
  if (strstr(msg, "unsupported") && strstr(msg, "GET_RUMBLE_INTERFACE")) g_rumble_lines++;
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: test_core_options <synth_options_core>\n");
    return 9;
  }
  const char *core_path = argv[1];

  /* --- ABI --- */
  CHECK(ezcore_abi_version() == 1, "ABI version is 1");

  /* --- Load (triggers retro_set_environment → env_cb) --- */
  char err[1024] = {0};
  ezcore_session *s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "options core loaded");
  CHECK(ezcore_init(s), "init ok");

  /* === Version round-trip ===
   * The synth core calls GET_CORE_OPTIONS_VERSION and only sends V2
   * options if the host reported >= 0x20000.  Finding 2 V2 options
   * stored proves the host answered the version query correctly. */
  unsigned opt_count = ezcore_get_core_option_count(s);
  CHECK(opt_count == 2, "version round-trip: host reported v2, 2 V2 options stored");

  /* Option 0: test_region, default "auto" */
  const char *key, *def, *val;
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val), "get option[0] ok");
  CHECK(key != NULL && strcmp(key, "test_region") == 0, "option[0] key");
  CHECK(def != NULL && strcmp(def, "auto") == 0, "option[0] default");
  CHECK(val != NULL && strcmp(val, "auto") == 0, "option[0] initial value == default");

  /* Option 1: test_frameskip, default "disabled" */
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val), "get option[1] ok");
  CHECK(key != NULL && strcmp(key, "test_frameskip") == 0, "option[1] key");
  CHECK(def != NULL && strcmp(def, "disabled") == 0, "option[1] default");

  /* Out-of-range index → false */
  CHECK(!ezcore_get_core_option(s, opt_count, &key, &def, &val),
        "get option out-of-range returns false");

  /* === ezcore_set_core_option (set a value) === */
  CHECK(ezcore_set_core_option(s, "test_region", "pal"), "set existing option");
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val), "re-get option[0]");
  CHECK(strcmp(val, "pal") == 0, "option[0] value updated to pal");

  /* Setting to a different valid value */
  CHECK(ezcore_set_core_option(s, "test_region", "ntsc-u"), "set option to ntsc-u");
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val), "re-get option[0] after ntsc-u");
  CHECK(strcmp(val, "ntsc-u") == 0, "option[0] value updated to ntsc-u");

  /* === Unknown key tolerated === */
  CHECK(!ezcore_set_core_option(s, "nonexistent_key", "x"),
        "set unknown key returns false");
  /* Stored option unchanged */
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val), "get option[0] still valid");
  CHECK(strcmp(val, "ntsc-u") == 0, "option[0] unchanged after failed set");

  /* === SET_INPUT_DESCRIPTORS stored === */
  unsigned id_count = ezcore_get_input_descriptor_count(s);
  CHECK(id_count == 2, "two input descriptors stored");
  unsigned port, dev, idx, id; const char *desc;
  CHECK(ezcore_get_input_descriptor(s, 0, &port, &dev, &idx, &id, &desc),
        "get input desc[0] ok");
  CHECK(desc != NULL && strcmp(desc, "B Button") == 0, "input desc[0] text");
  CHECK(port == 0, "input desc[0] port");
  CHECK(ezcore_get_input_descriptor(s, 1, &port, &dev, &idx, &id, &desc) &&
        desc != NULL && strcmp(desc, "Start") == 0,
        "input desc[1] text");

  /* === SET_CONTROLLER_INFO stored AND readable ===
   * Previously this only asserted the port COUNT. The device types a core
   * registers were stored but unreachable through the ABI, so a frontend
   * could learn that a core has ports and nothing about what they accept --
   * which is precisely what P3 needs and why the reader functions were
   * added. The counts below differ per port on purpose: a single-port,
   * single-type fixture would pass while proving nothing. */
  unsigned port_count = ezcore_get_controller_port_count(s);
  CHECK(port_count == 2, "two controller ports stored");

  CHECK(ezcore_get_controller_port_type_count(s, 0) == 3,
        "port 0 declares three device types");
  CHECK(ezcore_get_controller_port_type_count(s, 1) == 1,
        "port 1 declares one device type");

  unsigned dev_id = 0xFFFFFFFFu;
  const char *dev_desc = NULL;
  CHECK(ezcore_get_controller_port_type(s, 0, 0, &dev_id, &dev_desc),
        "port 0 type 0 readable");
  CHECK(dev_id == RETRO_DEVICE_JOYPAD, "port 0 type 0 is a joypad");
  CHECK(dev_desc != NULL && strcmp(dev_desc, "ezTest Gamepad") == 0,
        "port 0 type 0 description");

  CHECK(ezcore_get_controller_port_type(s, 0, 1, &dev_id, &dev_desc),
        "port 0 type 1 readable");
  CHECK(dev_id == RETRO_DEVICE_MOUSE, "port 0 type 1 is a mouse");

  CHECK(ezcore_get_controller_port_type(s, 0, 2, &dev_id, &dev_desc),
        "port 0 type 2 readable");
  CHECK(dev_id == RETRO_DEVICE_LIGHTGUN, "port 0 type 2 is a lightgun");

  /* Order must follow registration, not be sorted or re-ordered. */
  CHECK(ezcore_get_controller_port_type(s, 1, 0, &dev_id, &dev_desc),
        "port 1 type 0 readable");
  CHECK(dev_id == RETRO_DEVICE_JOYPAD, "port 1 accepts a joypad");

  /* Out-of-range on either axis must be refused, not read past the end. */
  CHECK(!ezcore_get_controller_port_type(s, 0, 3, &dev_id, &dev_desc),
        "type index past the port's count is refused");
  CHECK(!ezcore_get_controller_port_type(s, 2, 0, &dev_id, &dev_desc),
        "port index past the port count is refused");
  CHECK(ezcore_get_controller_port_type_count(s, 2) == 0,
        "type count of an out-of-range port is 0, not a read past the end");

  /* A NULL session must be safe, matching every other reader in the ABI. */
  CHECK(ezcore_get_controller_port_count(NULL) == 0, "port count of NULL is 0");
  CHECK(!ezcore_get_controller_port_type(NULL, 0, 0, &dev_id, &dev_desc),
        "type read of NULL session is refused");

  /* === SET_MEMORY_MAPS stored === */
  unsigned mm_count = ezcore_get_memory_descriptor_count(s);
  CHECK(mm_count == 2, "two memory descriptors stored");
  uint64_t flags; void *ptr; size_t off, start, sel, disc, len;
  const char *addrspace;
  CHECK(ezcore_get_memory_descriptor(s, 0, &flags, &ptr, &off, &start,
                                     &sel, &disc, &len, &addrspace),
        "get mem desc[0] ok");
  CHECK(addrspace != NULL && strcmp(addrspace, "RAM") == 0, "mem desc[0] addrspace");
  CHECK(start == 0x0000, "mem desc[0] start");
  CHECK(len == 0x2000, "mem desc[0] length");
  CHECK(ezcore_get_memory_descriptor(s, 1, &flags, &ptr, &off, &start,
                                     &sel, &disc, &len, &addrspace) &&
        addrspace != NULL && strcmp(addrspace, "ROM") == 0,
        "mem desc[1] addrspace");

  /* === Deep-copy proof: load_game zeros the core's static data ===
   * After load_game the runtime's copies must still be valid. */
  CHECK(ezcore_load_game(s, "/dev/null", NULL, 0), "load_game ok");

  /* Options still stored and correct (runtime deep-copied, not pointer-stashed) */
  CHECK(ezcore_get_core_option_count(s) == 2, "option count persists after source zeroed");
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val) &&
        key && strcmp(key, "test_region") == 0,
        "option[0] key survives source zeroing");
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val) &&
        val && strcmp(val, "ntsc-u") == 0,
        "option[0] value survives source zeroing");

  /* Input descriptors survive zeroing */
  CHECK(ezcore_get_input_descriptor_count(s) == 2, "input descs survive source zeroing");
  CHECK(ezcore_get_input_descriptor(s, 0, &port, &dev, &idx, &id, &desc) &&
        desc && strcmp(desc, "B Button") == 0,
        "input desc[0] survives source zeroing");

  /* Controller info survives */
  CHECK(ezcore_get_controller_port_count(s) == 2, "controller info survives zeroing");

  /* Memory descriptors survive */
  CHECK(ezcore_get_memory_descriptor_count(s) == 2, "memory descs survive source zeroing");
  CHECK(ezcore_get_memory_descriptor(s, 0, &flags, &ptr, &off, &start,
                                     &sel, &disc, &len, &addrspace) &&
        addrspace && strcmp(addrspace, "RAM") == 0,
        "mem desc[0] addrspace survives source zeroing");

  /* === Lifecycle: unload (must free all deep copies without crashing) === */
  ezcore_unload(s);
  s = NULL;

  /* Re-load to verify no stale global state */
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "re-load options core ok");
  CHECK(ezcore_get_core_option_count(s) == 2, "fresh load has 2 options (no stale state)");
  CHECK(ezcore_get_controller_port_count(s) == 2, "fresh load has controller info");
  CHECK(ezcore_get_controller_port_type_count(s, 0) == 3,
        "a fresh load still exposes the per-port device types");
  CHECK(ezcore_get_memory_descriptor_count(s) == 2, "fresh load has memory maps");
  ezcore_unload(s);

  /* === SET_CORE_OPTIONS_V2_INTL ===
   * How the standard libretro options template sends options (PPSSPP and
   * many more): v2 definitions inside an INTL struct. The host used to have
   * no case for it, so the core was left with only its earlier v1 INTL set
   * (one option) and every v2 option was undefined. */
  test_setenv("EZCORE_SYNTH_OPTIONS_V2_INTL", "1");
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "options core loads (V2_INTL)");
  CHECK(ezcore_get_core_option_count(s) == 2,
        "V2_INTL: both v2 options stored, not just the v1 set");
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val) && key &&
            strcmp(key, "test_frameskip") == 0,
        "V2_INTL: the v2-only option is defined");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_OPTIONS_V2_INTL");

  /* === SET_CORE_OPTIONS_DISPLAY + UPDATE_DISPLAY_CALLBACK ===
   * A core hides one option by context and registers the callback that
   * re-computes visibility. The host must store the hidden flag, expose it,
   * and be able to run the callback on demand. */
  test_setenv("EZCORE_SYNTH_OPTION_DISPLAY", "1");
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "options core loads (display)");
  CHECK(ezcore_get_core_option_count(s) == 2, "display: both options stored");
  CHECK(ezcore_get_core_option_visible(s, 0), "display: option 0 visible");
  CHECK(!ezcore_get_core_option_visible(s, 1),
        "display: the hidden option reports hidden");
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val) &&
            key && strcmp(key, "test_frameskip") == 0,
        "display: a hidden option is still readable, only hidden");
  CHECK(!ezcore_update_core_option_display(s),
        "display: the callback runs and reports no change");
  CHECK(!ezcore_get_core_option_visible(s, 1),
        "display: a callback that changes nothing leaves the option hidden");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_OPTION_DISPLAY");

  /* A core with no callback: update_display is false, not a crash. */
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "options core loads (no callback)");
  CHECK(!ezcore_update_core_option_display(s),
        "no callback: update_display reports false");
  CHECK(ezcore_get_core_option_visible(s, 0), "no callback: options visible");
  ezcore_unload(s);

  /* === A NULL default_value means the first value is the default ===
   * libretro.h says so for retro_core_option_definition (v1) and for the v2
   * struct too. A core that leaves it NULL used to get a NULL default and a
   * NULL current value, so GET_VARIABLE answered "no such option" for it. */
  test_setenv("EZCORE_SYNTH_OPTIONS_V2_INTL", "0");
  test_setenv("EZCORE_SYNTH_OPTION_BLANK_DEFAULT", "1");
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "options core loads (blank default)");
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val) && key &&
            strcmp(key, "test_frameskip") == 0,
        "blank default: the option is stored");
  CHECK(def != NULL && strcmp(def, "disabled") == 0,
        "blank default: the default is the first value");
  CHECK(val != NULL && strcmp(val, "disabled") == 0,
        "blank default: the current value starts at the default");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_OPTION_BLANK_DEFAULT");

  /* === A re-registration keeps the player's current values ===
   * A core that registers again while a game loads (common) must not reset
   * an option the player already changed, as long as the new definition
   * still allows that value. A key that disappeared goes away. */
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "options core loads (re-register)");
  CHECK(ezcore_set_core_option(s, "test_region", "pal"),
        "re-register: the player picks pal");
  test_setenv("EZCORE_SYNTH_REREGISTER", "1");
  CHECK(ezcore_load_game(s, "/dev/null", NULL, 0), "re-register: game loads");
  CHECK(ezcore_get_core_option_count(s) == 2,
        "re-register: the new definition set is the stored one");
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val) && val &&
            strcmp(val, "pal") == 0,
        "re-register: the player's value survives");
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val) && def &&
            strcmp(def, "disabled") == 0,
        "re-register: a NULL default becomes the first value");
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val) && val &&
            strcmp(val, "disabled") == 0,
        "re-register: an untouched option takes the new default");
  CHECK(!ezcore_get_core_option_visible(s, 1),
        "re-register: the visibility the core set while loading is kept");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_REREGISTER");

  /* A value the new definition no longer allows falls back to its default. */
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "options core loads (dropped value)");
  CHECK(ezcore_set_core_option(s, "test_region", "pal"),
        "dropped value: the player picks pal");
  test_setenv("EZCORE_SYNTH_REREGISTER_NARROW", "1");
  CHECK(ezcore_load_game(s, "/dev/null", NULL, 0), "dropped value: game loads");
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val) && val &&
            strcmp(val, "auto") == 0,
        "dropped value: a value the new list drops falls back to the default");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_REREGISTER_NARROW");

  /* === Unsupported frontend features are named in the log, once each ===
   * A core that asks for rotation or rumble must learn the host declined, and
   * whoever reads the log must see which feature the core wanted. */
  test_setenv("EZCORE_SYNTH_UNSUPPORTED", "1");
  ezcore_set_log_callback(count_log, NULL);
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "options core loads (unsupported features)");
  CHECK(g_disk_lines == 1, "SET_DISK_CONTROL_INTERFACE is logged exactly once");
  CHECK(g_rumble_lines == 1, "GET_RUMBLE_INTERFACE is logged exactly once");
  ezcore_unload(s);
  g_disk_lines = g_rumble_lines = 0;
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL && g_disk_lines == 1, "a new session logs the feature again");
  ezcore_unload(s);
  ezcore_set_log_callback(NULL, NULL);
  test_unsetenv("EZCORE_SYNTH_UNSUPPORTED");

  printf("\n✅ ALL CORE OPTIONS TESTS PASSED\n");
  return 0;
}
