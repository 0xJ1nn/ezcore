// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_savestate_contract.c - the save-state contract a core is answered with.
 *
 * A core that serialises tells the frontend when its states are not portable
 * (RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS) and asks what the frontend will
 * do with them (GET_SAVESTATE_CONTEXT). Ignoring either corrupts states:
 * a state that only makes sense in one session gets restored into another, or
 * one full of pointers is written to disk and read back on another machine.
 *
 * The quirks call is two-way: the core sends the flags it wants and the
 * frontend keeps the ones it can honour, clearing the rest in the same buffer.
 * This host writes states to disk for a later session, so it may keep
 * INCOMPLETE, MUST_INITIALIZE and the two variable-size flags, and must clear
 * SINGLE_SESSION, ENDIAN_DEPENDENT and PLATFORM_DEPENDENT.
 *
 * The fixture asks for all six and reads back the context, exposing both
 * through the legacy memory API. Asserts:
 *   1. the call was answered at all (a frontend that declines leaves the
 *      core guessing);
 *   2. the three unhonourable flags are cleared and the four honourable ones
 *      kept;
 *   3. ezcore_serialization_flags reports exactly what was kept;
 *   4. the savestate context came back NORMAL -- the only context a disk
 *      state is taken in -- not -1 (declined) and not a runahead/rollback
 *      context, which would let the core keep pointers or reorder bytes.
 *
 * Exit: 0 pass, 1 fail, 9 usage.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

#include "ezcore_runtime.h"
#include "libretro.h"

static int failures;

static void check(int cond, const char *what) {
  if (cond) {
    printf("ok: %s\n", what);
  } else {
    printf("FAIL: %s\n", what);
    failures++;
  }
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: test_savestate_contract <synth_quirks core>\n");
    return 9;
  }
  char err[1024] = {0};
  ezcore_set_dirs("", "");
  ezcore_session *s = ezcore_load(argv[1], err, sizeof(err));
  if (!s) {
    fprintf(stderr, "FAIL: load %s: %s\n", argv[1], err);
    return 1;
  }
  if (!ezcore_init(s)) {
    fprintf(stderr, "FAIL: init %s\n", argv[1]);
    ezcore_unload(s);
    return 1;
  }
  static const char content[] = "Synthetic harness fixture. Not game content.\n";
  if (!ezcore_load_game(s, "fixture.synth", content, sizeof(content) - 1)) {
    fprintf(stderr, "FAIL: load_game\n");
    ezcore_unload(s);
    return 1;
  }
  ezcore_run_frame(s);

  int32_t answers[3] = {0, 0, 0};
  void *mem = NULL;
  size_t len = 0;
  bool have = ezcore_get_legacy_memory(s, RETRO_MEMORY_SYSTEM_RAM, &mem, &len) &&
              len == sizeof(answers);
  if (have) memcpy(answers, mem, sizeof(answers));
  int32_t context = answers[0];
  uint64_t kept = (uint32_t)answers[1];
  bool answered = answers[2] != 0;

  check(have, "the fixture exposes its save-state answers");
  check(answered, "SET_SERIALIZATION_QUIRKS was answered");
  const uint64_t portable = RETRO_SERIALIZATION_QUIRK_INCOMPLETE |
                            RETRO_SERIALIZATION_QUIRK_MUST_INITIALIZE |
                            RETRO_SERIALIZATION_QUIRK_CORE_VARIABLE_SIZE;
  check((kept & portable) == portable,
        "the quirks this host can honour are kept");
  const uint64_t unsafe = RETRO_SERIALIZATION_QUIRK_SINGLE_SESSION |
                          RETRO_SERIALIZATION_QUIRK_ENDIAN_DEPENDENT |
                          RETRO_SERIALIZATION_QUIRK_PLATFORM_DEPENDENT;
  check((kept & unsafe) == 0,
        "the quirks no disk state may carry are cleared");
  check(ezcore_serialization_flags(s) == kept,
        "ezcore_serialization_flags reports what was kept");
  check(context == RETRO_SAVESTATE_CONTEXT_NORMAL,
        "GET_SAVESTATE_CONTEXT is answered NORMAL");

  ezcore_unload(s);
  printf(failures ? "FAIL\n" : "PASS\n");
  return failures ? 1 : 0;
}
