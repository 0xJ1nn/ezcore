// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_save_carry_over.c - an old shared save reaches the game where the core
 * looks for it.
 *
 * Dreamcast used to keep one VMU card for every game in the system folder.
 * The app now asks the runtime to carry that card into the game's own save
 * folder, but the core does not get the save directory the app passes: it
 * gets a per-game folder inside it (ezcore_game_save_dir). A copy placed one
 * level too high is never read, and the player starts with an empty card.
 *
 * The fixture is a Dreamcast-shaped core: it reads <stem>.A1.bin from its
 * save directory at load and writes it back at unload. This test walks the
 * app's path:
 *   1. ezcore_game_save_dir_for names the folder the core will get;
 *   2. with no card anywhere, the core starts without one;
 *   3. with the old shared card in the system folder and carry-over
 *      declared, the core finds the card under the name it looks for, and the
 *      old file is unchanged;
 *   4. a second start does not overwrite the card the game now has;
 *   5. a card the game already had (restored from its own battery archive)
 *      wins over the shared one.
 *
 * Exit: 0 pass, 1 fail, 9 usage.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <direct.h>
#include <io.h>
#define MAKE_DIR(p) _mkdir(p)
#define FILE_EXISTS(p) (_access(p, 0) == 0)
#else
#include <sys/stat.h>
#include <unistd.h>
#define MAKE_DIR(p) mkdir(p, 0755)
#define FILE_EXISTS(p) (access(p, F_OK) == 0)
#endif

#include "ezcore_runtime.h"
#include "libretro.h"

#define CARD_LEN 64
#define CARD_LOADED_BIT (1u << 22)

static char g_err[1024];

static int write_bytes(const char *path, const unsigned char *data, size_t len) {
  FILE *f = fopen(path, "wb");
  if (!f) return 1;
  bool ok = fwrite(data, 1, len, f) == len;
  if (fclose(f) != 0) ok = false;
  return ok ? 0 : 1;
}

/* One session: load, init, load the game, one frame, unload. Returns the
 * count the core wrote into its card (the loaded bit is in it), or 0 when the
 * session could not run. */
static unsigned play(const char *core, const char *sys, const char *save,
                     const char *content) {
  ezcore_set_dirs(sys, save);
  ezcore_session *s = ezcore_load(core, g_err, sizeof(g_err));
  if (!s) {
    fprintf(stderr, "FAIL: load %s: %s\n", core, g_err);
    return 0;
  }
  if (!ezcore_init(s)) {
    fprintf(stderr, "FAIL: init %s\n", core);
    ezcore_unload(s);
    return 0;
  }
  static const char data[] = "Synthetic harness fixture. Not game content.\n";
  if (!ezcore_load_game(s, content, data, sizeof(data) - 1)) {
    fprintf(stderr, "FAIL: load_game %s\n", content);
    ezcore_unload(s);
    return 0;
  }
  ezcore_run_frame(s);
  ezcore_unload(s);
  return 1;
}

/* The count in a fixture card, or 0 for a missing or foreign file. */
static unsigned read_card(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f) return 0;
  unsigned char buf[CARD_LEN];
  size_t got = fread(buf, 1, sizeof(buf), f);
  bool extra = fgetc(f) != EOF;
  fclose(f);
  if (got != CARD_LEN || extra || memcmp(buf, "EZFS", 4) != 0) return 0;
  unsigned count = 0;
  for (int i = 3; i >= 0; i--) count = (count << 8) | buf[4 + i];
  return count;
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: test_save_carry_over <vmu card core> <workroot>\n");
    return 9;
  }
  const char *core = argv[1];
  const char *work = argv[2];
  char sys[1200], save[1200], content[1200], shared[1200], card[1200];
  if (snprintf(sys, sizeof(sys), "%s/system", work) >= (int)sizeof(sys) ||
      snprintf(save, sizeof(save), "%s/sram/game", work) >= (int)sizeof(save) ||
      snprintf(content, sizeof(content), "%s/fixture.synth", work) >=
          (int)sizeof(content) ||
      snprintf(shared, sizeof(shared), "%s/dc/vmu_save_A1.bin", sys) >=
          (int)sizeof(shared)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }
  MAKE_DIR(work);
  /* Start from nothing: this test owns everything under its work root, and a
   * folder left by an earlier run would be read as an existing card. */
  char cmd_clean[1400];
  snprintf(cmd_clean, sizeof(cmd_clean), "rm -rf '%s/system' '%s/sram' '%s/fixture.synth'",
           work, work, work);
  if (system(cmd_clean) != 0) {
    fprintf(stderr, "FAIL: cannot clear %s\n", work);
    return 1;
  }
  MAKE_DIR(save);
  char dc[1200];
  snprintf(dc, sizeof(dc), "%s/dc", sys);
  MAKE_DIR(sys);
  MAKE_DIR(dc);
  if (write_bytes(content, (const unsigned char *)"Synthetic harness fixture. Not game content.\n",
                  46) != 0) {
    fprintf(stderr, "FAIL: cannot write %s\n", content);
    return 1;
  }

  /* 1. The folder the core will get is the runtime's own rule. */
  ezcore_set_dirs(sys, save);
  char game_dir[1200];
  if (!ezcore_game_save_dir_for(content, game_dir, sizeof(game_dir))) {
    fprintf(stderr, "FAIL: the runtime named no per-game save folder\n");
    return 1;
  }
  char expected[1200];
  snprintf(expected, sizeof(expected), "%s/fixture", save);
  if (strcmp(game_dir, expected) != 0) {
    fprintf(stderr, "FAIL: per-game folder is %s, expected %s\n", game_dir,
            expected);
    return 1;
  }
  if (snprintf(card, sizeof(card), "%s/fixture.A1.bin", game_dir) >=
      (int)sizeof(card)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }

  /* 2. No card anywhere: the core starts without one. */
  const char *const entries[1][3] = {{"dc", "vmu_save_A1.bin", "%s.A1.bin"}};
  if (!ezcore_set_save_carry_over(entries, 1)) {
    fprintf(stderr, "FAIL: the runtime refused the carry-over entry\n");
    return 1;
  }
  if (!play(core, sys, save, content)) return 1;
  if (read_card(card) & CARD_LOADED_BIT) {
    fprintf(stderr, "FAIL: the core found a card that does not exist\n");
    return 1;
  }
  printf("ok: no old card, no card for the game\n");

  /* 3. The old shared card is carried into the folder the core reads. */
  unsigned char shared_bytes[CARD_LEN];
  memset(shared_bytes, 0, sizeof(shared_bytes));
  memcpy(shared_bytes, "EZFS", 4);
  for (int i = 0; i < 4; i++) shared_bytes[4 + i] = (unsigned char)(0x11 >> (8 * i));
  for (size_t i = 12; i < sizeof(shared_bytes); i++)
    shared_bytes[i] = (unsigned char)(i * 3);
  if (write_bytes(shared, shared_bytes, sizeof(shared_bytes)) != 0) {
    fprintf(stderr, "FAIL: cannot write %s\n", shared);
    return 1;
  }
  if (!play(core, sys, save, content)) return 1;
  if (!(read_card(card) & CARD_LOADED_BIT)) {
    fprintf(stderr,
            "FAIL: the core did not find the carried card at %s\n", card);
    return 1;
  }
  FILE *sf = fopen(shared, "rb");
  unsigned char after[CARD_LEN];
  size_t got = sf ? fread(after, 1, sizeof(after), sf) : 0;
  if (sf) fclose(sf);
  if (got != sizeof(shared_bytes) || memcmp(after, shared_bytes, got) != 0) {
    fprintf(stderr, "FAIL: the old shared card was changed\n");
    return 1;
  }
  printf("ok: the old shared card reaches the core, unchanged\n");

  /* 4. The game's card now exists: a second start keeps it rather than taking
   * the old shared one. The shared card is changed first, so it is visible if
   * it wins. */
  unsigned first = read_card(card);
  memset(shared_bytes, 0x3C, sizeof(shared_bytes));
  if (write_bytes(shared, shared_bytes, sizeof(shared_bytes)) != 0) {
    fprintf(stderr, "FAIL: cannot write %s\n", shared);
    return 1;
  }
  if (!play(core, sys, save, content)) return 1;
  unsigned second = read_card(card);
  if (!(second & CARD_LOADED_BIT) || second != first) {
    fprintf(stderr,
            "FAIL: the second session did not keep the game's own card "
            "(was %u, now %u)\n", first, second);
    return 1;
  }
  printf("ok: an existing card is not overwritten by the shared one\n");

  /* 5. A restored card wins: the game's battery archive holds a card, the
   * folder is wiped, and the restored one must be what the core reads even
   * though the shared card is still there. */
  char archive[1200];
  snprintf(archive, sizeof(archive), "%s/fixture.srm", save);
  if (!FILE_EXISTS(archive)) {
    fprintf(stderr, "FAIL: no battery archive at %s\n", archive);
    return 1;
  }
  char cmd[1400];
  snprintf(cmd, sizeof(cmd), "rm -rf '%s'", game_dir);
  if (system(cmd) != 0) {
    fprintf(stderr, "FAIL: cannot remove %s\n", game_dir);
    return 1;
  }
  /* The restored card is the archive's, so it is not the shared card's bytes:
   * the shared card is erased to 0xFF first, and the game must not get that. */
  memset(shared_bytes, 0xFF, sizeof(shared_bytes));
  if (write_bytes(shared, shared_bytes, sizeof(shared_bytes)) != 0) {
    fprintf(stderr, "FAIL: cannot write %s\n", shared);
    return 1;
  }
  if (!play(core, sys, save, content)) return 1;
  if (!(read_card(card) & CARD_LOADED_BIT)) {
    fprintf(stderr, "FAIL: the restored card was not there for the core\n");
    return 1;
  }
  printf("ok: a restored card wins over the shared one\n");

  printf("PASS\n");
  return 0;
}
