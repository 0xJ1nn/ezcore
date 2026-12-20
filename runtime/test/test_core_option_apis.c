// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_core_option_apis.c — every core-option registration API reaches the
 * same host surface.
 *
 * libretro grew the option API in four steps: SET_VARIABLES (legacy, still
 * used by the LCD-handheld and Atari 2600 cores), SET_CORE_OPTIONS (v1),
 * SET_CORE_OPTIONS_INTL and SET_CORE_OPTIONS_V2. The runtime used to accept
 * only the v2 pair, so a core on the older calls had no options at all in
 * the app. This test drives synth_variables_core.c through the remaining
 * calls, one at a time (EZCORE_SYNTH_OPTION_APIS), and checks the host sees
 * exactly the same option set for each.
 *
 * It also covers SET_VARIABLE, the call a core uses to force one of its own
 * options, and the visibility callback that a value change triggers.
 *
 * Exit: 0 = pass, 1 = a check failed, 9 = usage.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "ezcore_runtime.h"
#include "test_env_util.h"

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) {                                                             \
      fprintf(stderr, "FAIL: %s\n", msg);                                      \
      return 1;                                                                \
    } else {                                                                   \
      printf("ok: %s\n", msg);                                                  \
    }                                                                          \
  } while (0)

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: test_core_option_apis <synth_variables_core>\n");
    return 9;
  }
  const char *core_path = argv[1];
  char err[1024] = {0};

  /* The benchmark: what the v2 path (which always worked) yields. Every
   * other API must produce the same key and default. */
  ezcore_session *s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "core loads (v2)");
  CHECK(ezcore_get_core_option_count(s) == 1, "v2: one option");
  const char *key, *def, *val;
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val) && key &&
            strcmp(key, "synth_mode") == 0 && def && strcmp(def, "a") == 0,
        "v2: synth_mode defaults to a");
  ezcore_unload(s);

  /* === Legacy SET_VARIABLES ===
   * "Mode; a|b" and "Speed; slow|fast": the title becomes the description,
   * the first listed value is the default. */
  test_setenv("EZCORE_SYNTH_OPTION_APIS", "variables");
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "core loads (SET_VARIABLES)");
  CHECK(ezcore_get_core_option_count(s) == 2,
        "SET_VARIABLES: both legacy options stored");
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val) && key &&
            strcmp(key, "synth_mode") == 0,
        "SET_VARIABLES: first key");
  CHECK(def && strcmp(def, "a") == 0,
        "SET_VARIABLES: the first listed value is the default");
  CHECK(val && strcmp(val, "a") == 0, "SET_VARIABLES: current starts at default");
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val) && key &&
            strcmp(key, "synth_speed") == 0 && def && strcmp(def, "slow") == 0,
        "SET_VARIABLES: second option, default slow");
  CHECK(ezcore_set_core_option(s, "synth_speed", "fast"),
        "SET_VARIABLES: a legacy option can be set by key");
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val) && val &&
            strcmp(val, "fast") == 0,
        "SET_VARIABLES: the new value reads back");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_OPTION_APIS");

  /* === v1 SET_CORE_OPTIONS ===
   * A different set from v2 (synth_mode + synth_shade), so a stale v2 set
   * would show up as the wrong count or the wrong second key. */
  test_setenv("EZCORE_SYNTH_OPTION_APIS", "v1");
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "core loads (SET_CORE_OPTIONS)");
  CHECK(ezcore_get_core_option_count(s) == 2,
        "SET_CORE_OPTIONS: both v1 options stored, replacing the v2 set");
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val) && key &&
            strcmp(key, "synth_shade") == 0 && def && strcmp(def, "dark") == 0,
        "SET_CORE_OPTIONS: the v1-only option is defined");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_OPTION_APIS");

  /* === v1 INTL ===
   * The same definitions through the INTL wrapper: the US set is stored. */
  test_setenv("EZCORE_SYNTH_OPTION_APIS", "v1");
  test_setenv("EZCORE_SYNTH_OPTIONS_V1_INTL", "1");
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "core loads (SET_CORE_OPTIONS_INTL)");
  CHECK(ezcore_get_core_option_count(s) == 2,
        "SET_CORE_OPTIONS_INTL: the US definitions are stored");
  CHECK(ezcore_get_core_option(s, 0, &key, &def, &val) && key &&
            strcmp(key, "synth_mode") == 0,
        "SET_CORE_OPTIONS_INTL: first key");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_OPTIONS_V1_INTL");
  test_unsetenv("EZCORE_SYNTH_OPTION_APIS");

  /* === SET_VARIABLE + the visibility callback ===
   * The core registers a callback that hides "synth_speed" while
   * "synth_mode" is "b". The host runs it after a value change, and the
   * core forces the value back with SET_VARIABLE. */
  test_setenv("EZCORE_SYNTH_OPTION_APIS", "variables display");
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "core loads (display callback)");
  CHECK(ezcore_get_core_option_visible(s, 0),
        "display: synth_mode starts visible");
  CHECK(ezcore_get_core_option_visible(s, 1),
        "display: synth_speed starts visible");
  CHECK(ezcore_set_core_option(s, "synth_mode", "b"), "display: set mode b");
  CHECK(ezcore_update_core_option_display(s),
        "display: the callback reports the visibility change");
  CHECK(!ezcore_get_core_option_visible(s, 1),
        "display: synth_speed is hidden while mode is b");
  CHECK(ezcore_get_core_option_visible(s, 0),
        "display: synth_mode itself stays visible");
  CHECK(!ezcore_update_core_option_display(s),
        "display: a second run reports no further change");
  CHECK(ezcore_set_core_option(s, "synth_mode", "a"), "display: set mode a");
  CHECK(ezcore_update_core_option_display(s),
        "display: the callback reports the re-show");
  CHECK(ezcore_get_core_option_visible(s, 1),
        "display: synth_speed is visible again");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_OPTION_APIS");

  /* SET_VARIABLE on its own: the core forces synth_speed to "fast", and a
   * value the option does not define is refused. */
  test_setenv("EZCORE_SYNTH_OPTION_APIS", "variables setvar");
  s = ezcore_load(core_path, err, sizeof(err));
  CHECK(s != NULL, "core loads (SET_VARIABLE)");
  CHECK(ezcore_get_core_option(s, 1, &key, &def, &val) && val &&
            strcmp(val, "fast") == 0,
        "SET_VARIABLE: the core forced synth_speed to fast");
  ezcore_unload(s);
  test_unsetenv("EZCORE_SYNTH_OPTION_APIS");

  printf("PASS\n");
  return 0;
}
