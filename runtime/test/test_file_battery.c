// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_file_battery.c - a core that saves by file keeps its save.
 *
 * Some cores have no SAVE_RAM memory at all. They ask for
 * GET_SAVE_DIRECTORY and write their own file there (the SNES core's
 * <game>.srm is the example). Nothing in the memory API can see those bytes,
 * so a frontend that only persists retro_get_memory_data loses every save
 * such a core makes.
 *
 * The fixture writes <save dir>/<content>.srm on unload, encoding the frames
 * it ran plus 1000 when it found a save at load. This test walks the whole
 * contract:
 *   1. the core is given a per-game folder inside the configured save
 *      location, and a session's file reaches it;
 *   2. that folder is packed into the host's battery file on unload, so the
 *      save survives with no memory region to copy;
 *   3. after the per-game folder is wiped (an app update, a fresh install of
 *      the same data), the next session gets the save back before its first
 *      frame -- proven by the fixture's restored flag, which a fresh start
 *      never sets;
 *   4. two games in one save location keep separate folders and separate
 *      saves.
 *
 * Exit: 0 pass, 1 fail, 9 usage.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <direct.h>
#define MAKE_DIR(p) _mkdir(p)
#else
#include <sys/stat.h>
#define MAKE_DIR(p) mkdir(p, 0755)
#endif

#include "ezcore_runtime.h"
#include "libretro.h"

#define SAVE_LEN 64
#define LOADED_BIT (1u << 20)
/* Set by the fixture when it found a save in a folder under the save
 * directory at load, so a restore of the whole tree is visible on its own. */
#define NESTED_LOADED_BIT (1u << 21)

static char g_err[1024];

static ezcore_session *run_session(const char *core, const char *savedir,
                                   const char *content, int frames) {
  ezcore_set_dirs("", savedir);
  ezcore_session *s = ezcore_load(core, g_err, sizeof(g_err));
  if (!s) {
    fprintf(stderr, "FAIL: load %s: %s\n", core, g_err);
    return NULL;
  }
  if (!ezcore_init(s)) {
    fprintf(stderr, "FAIL: init %s\n", core);
    ezcore_unload(s);
    return NULL;
  }
  static const char data[] = "Synthetic harness fixture. Not game content.\n";
  if (!ezcore_load_game(s, content, data, sizeof(data) - 1)) {
    fprintf(stderr, "FAIL: load_game %s\n", content);
    ezcore_unload(s);
    return NULL;
  }
  for (int i = 0; i < frames; i++) ezcore_run_frame(s);
  return s;
}

/* The count encoded in the fixture's save, or 0 for a missing file or one
 * whose header does not check out. A count with LOADED_BIT set came from a
 * session that found a restored save at load. */
static unsigned read_save(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f) return 0;
  unsigned char buf[SAVE_LEN];
  size_t got = fread(buf, 1, sizeof(buf), f);
  bool extra = fgetc(f) != EOF;
  fclose(f);
  if (got != SAVE_LEN || extra || memcmp(buf, "EZFS", 4) != 0) return 0;
  unsigned count = 0;
  for (int i = 3; i >= 0; i--) count = (count << 8) | buf[4 + i];
  for (int i = 0; i < 4; i++)
    if (buf[8 + i] != (unsigned char)(~count >> (8 * i))) return 0;
  for (size_t i = 12; i < SAVE_LEN; i++)
    if (buf[i] != (unsigned char)((count * 31u + i * 7u) & 0xFF)) return 0;
  return count;
}

static int remove_tree(const char *dir) {
#if defined(_WIN32)
  char cmd[1300];
  snprintf(cmd, sizeof(cmd), "rmdir /s /q \"%s\"", dir);
#else
  char cmd[1300];
  snprintf(cmd, sizeof(cmd), "rm -rf '%s'", dir);
#endif
  return system(cmd);
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: test_file_battery <synth_file_save core> <workroot>\n");
    return 9;
  }
  const char *core = argv[1];
  const char *work = argv[2];
  char savedir[1200], content[1200], other[1200];
  char game_dir[1200], other_dir[1200], srm[1200], other_srm[1200];
  if (snprintf(savedir, sizeof(savedir), "%s/save", work) >= (int)sizeof(savedir) ||
      snprintf(content, sizeof(content), "%s/fixture.synth", work) >= (int)sizeof(content) ||
      snprintf(other, sizeof(other), "%s/second.synth", work) >= (int)sizeof(other) ||
      snprintf(game_dir, sizeof(game_dir), "%s/fixture", savedir) >= (int)sizeof(game_dir) ||
      snprintf(other_dir, sizeof(other_dir), "%s/second", savedir) >= (int)sizeof(other_dir) ||
      snprintf(srm, sizeof(srm), "%s/fixture.synth.srm", game_dir) >= (int)sizeof(srm) ||
      snprintf(other_srm, sizeof(other_srm), "%s/second.synth.srm", other_dir) >=
          (int)sizeof(other_srm)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }
  MAKE_DIR(work);
  /* Start from nothing: a folder left by an earlier run would be restored as
   * a save and every count below would be off. */
  remove_tree(savedir);
  MAKE_DIR(savedir);

  /* 1. A session that runs ten frames leaves a save for ten in its own
   * folder under the configured location. */
  ezcore_session *s = run_session(core, savedir, content, 10);
  if (!s) return 1;
  ezcore_unload(s);
  if (read_save(srm) != 10) {
    fprintf(stderr,
            "FAIL: after ten frames the save at %s reads %u, expected 10 "
            "(the core's file did not reach its per-game save folder)\n",
            srm, read_save(srm));
    return 1;
  }
  printf("ok: a file-based save reaches %s\n", srm);

  /* 2. The folder was packed into the host's battery file on unload, and the
   * next session gets it back before its first frame: the fixture reports a
   * restored save, which a fresh start cannot. Wiping the folder first is
   * what a fresh install of the same app data looks like -- and it must be
   * wiped BEFORE the session, because unloading packs whatever is there. */
  if (remove_tree(game_dir) != 0) {
    fprintf(stderr, "FAIL: cannot remove %s\n", game_dir);
    return 1;
  }
  s = run_session(core, savedir, content, 3);
  if (!s) return 1;
  ezcore_unload(s);
  unsigned restored = read_save(srm);
  /* A save from a folder tree carries the nested bit as well; the point
   * here is that the top-level file came back from the archive. */
  if ((restored & ~NESTED_LOADED_BIT) != LOADED_BIT + 3) {
    fprintf(stderr,
            "FAIL: a session after the folder was wiped reads %u, expected %u "
            "(the save was not restored from the host's battery file)\n",
            restored, LOADED_BIT + 3);
    return 1;
  }
  printf("ok: a wiped save folder is restored from the battery file\n");

  /* 3. A second game gets its own folder and its own save: it must not
   * inherit the first game's, and must not overwrite it. */
  s = run_session(core, savedir, other, 7);
  if (!s) return 1;
  ezcore_unload(s);
  if (read_save(other_srm) != 7) {
    fprintf(stderr, "FAIL: the second game's save reads %u, expected 7\n",
            read_save(other_srm));
    return 1;
  }
  if ((read_save(srm) & ~NESTED_LOADED_BIT) != LOADED_BIT + 3) {
    fprintf(stderr, "FAIL: the second game overwrote the first game's save\n");
    return 1;
  }
  printf("ok: two games in one save location keep separate saves\n");

  /* 4. A save kept in a folder under the save directory (a memory card, a
   * SAVEDATA tree) survives a restart too. Only the nested-capable core
   * writes one; the plain file-saving core skips this part, and the nested
   * core reports a restored save through NESTED_LOADED_BIT, which a fresh
   * start never sets -- so this cannot pass just because the second session
   * wrote its own file. */
  char nested[1200];
  if (snprintf(nested, sizeof(nested), "%s/Card A/memory-card.bin",
               game_dir) >= (int)sizeof(nested)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }
  s = run_session(core, savedir, content, 12);
  if (!s) return 1;
  ezcore_unload(s);
  if (read_save(nested) == 0) {
    printf("ok: this core keeps only top-level save files, no tree to keep\n");
  } else {
    if (remove_tree(game_dir) != 0) {
      fprintf(stderr, "FAIL: cannot remove %s\n", game_dir);
      return 1;
    }
    s = run_session(core, savedir, content, 2);
    if (!s) return 1;
    ezcore_unload(s);
    if (!(read_save(srm) & NESTED_LOADED_BIT)) {
      fprintf(stderr,
              "FAIL: a save in a folder under the save directory was not "
              "restored after the folder was wiped\n");
      return 1;
    }
    printf("ok: a save in a folder under the save directory survives a restart\n");
  }

  /* 5. A truncated battery file restores nothing rather than a half save:
   * the archive is cut exactly at the end of its first member. The old
   * reader took that as a clean end and restored the first member as if the
   * save were whole; with an end record the cut is refused. The archive is
   * one written by this check's own first session, so it has two members. */
  char archive[1200];
  if (snprintf(archive, sizeof(archive), "%s/fixture.srm", savedir) >=
      (int)sizeof(archive)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }
  FILE *af = fopen(archive, "rb");
  if (!af) {
    fprintf(stderr, "FAIL: no battery file at %s\n", archive);
    return 1;
  }
  unsigned char head[4];
  uint32_t name_len = 0;
  uint64_t member_len = 0;
  bool read_prefix = fread(head, 1, sizeof(head), af) == sizeof(head);
  if (read_prefix) {
    for (int i = 3; i >= 0; i--) name_len = (name_len << 8) | head[i];
    /* The size field follows the name, not the name length. */
    unsigned char tail[8];
    read_prefix = name_len > 0 && name_len <= 200 &&
                  fseek(af, (long)name_len, SEEK_CUR) == 0 &&
                  fread(tail, 1, sizeof(tail), af) == sizeof(tail);
    for (int i = 7; read_prefix && i >= 0; i--)
      member_len = (member_len << 8) | tail[i];
  }
  fclose(af);
  long keep = read_prefix ? (long)(4 + name_len + 8 + member_len) : -1;
  if (keep <= 0) {
    fprintf(stderr, "FAIL: %s has no readable first member\n", archive);
    return 1;
  }
  FILE *src = fopen(archive, "rb");
  unsigned char *archive_bytes = src && keep > 0 ? malloc((size_t)keep) : NULL;
  bool kept = archive_bytes &&
              fread(archive_bytes, 1, (size_t)keep, src) == (size_t)keep;
  if (src) fclose(src);
  FILE *out = kept ? fopen(archive, "wb") : NULL;
  bool cut = out && fwrite(archive_bytes, 1, (size_t)keep, out) == (size_t)keep;
  if (out && fclose(out) != 0) cut = false;
  free(archive_bytes);
  if (!cut) {
    fprintf(stderr, "FAIL: cannot truncate %s\n", archive);
    return 1;
  }
  if (remove_tree(game_dir) != 0) {
    fprintf(stderr, "FAIL: cannot remove %s\n", game_dir);
    return 1;
  }
  s = run_session(core, savedir, content, 2);
  if (!s) return 1;
  ezcore_unload(s);
  if (read_save(srm) & (LOADED_BIT | NESTED_LOADED_BIT)) {
    fprintf(stderr,
            "FAIL: a truncated battery file was restored as if complete\n");
    return 1;
  }
  printf("ok: a truncated battery file restores nothing\n");

  printf("PASS\n");
  return 0;
}
