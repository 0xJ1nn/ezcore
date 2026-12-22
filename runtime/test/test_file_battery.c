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
#include <io.h>
#include <psapi.h>
#define MAKE_DIR(p) _mkdir(p)
#define FILE_EXISTS(p) (_access(p, 0) == 0)
#else
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>
#define MAKE_DIR(p) mkdir(p, 0755)
#define FILE_EXISTS(p) (access(p, F_OK) == 0)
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

/* Peak resident memory in KiB, 0 where the platform cannot say. */
static long long peak_rss_kb(void) {
#if defined(_WIN32)
  PROCESS_MEMORY_COUNTERS counters;
  if (GetProcessMemoryInfo(GetCurrentProcess(), &counters, sizeof(counters)))
    return (long long)counters.PeakWorkingSetSize / 1024;
  return 0;
#else
  struct rusage usage;
  if (getrusage(RUSAGE_SELF, &usage) != 0) return 0;
  long long value = (long long)usage.ru_maxrss;
#if defined(__APPLE__) || defined(__FreeBSD__)
  value /= 1024; /* bytes there, KiB on Linux */
#endif
  return value;
#endif
}

/* Writes exactly len bytes, 0 on success. */
static int write_bytes(const char *path, const unsigned char *data, size_t len) {
  FILE *f = fopen(path, "wb");
  if (!f) return 1;
  bool ok = fwrite(data, 1, len, f) == len;
  if (fclose(f) != 0) ok = false;
  return ok ? 0 : 1;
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

  /* 6. Many files: a memory card folder holds far more than the old 64-member
   * ceiling, and every one of them is part of the save. The fixture's own
   * file goes first, then 70 filler files a real card would also hold. */
  s = run_session(core, savedir, content, 5);
  if (!s) return 1;
  ezcore_unload(s);
  for (int i = 0; i < 70; i++) {
    char filler[1300];
    if (snprintf(filler, sizeof(filler), "%s/many/entry-%02d.bin", game_dir, i) >=
        (int)sizeof(filler)) {
      fprintf(stderr, "FAIL: work path too long\n");
      return 1;
    }
    char folder[1200];
    snprintf(folder, sizeof(folder), "%s/many", game_dir);
    MAKE_DIR(folder);
    if (write_bytes(filler, (const unsigned char *)"card entry", 10) != 0) {
      fprintf(stderr, "FAIL: cannot write %s\n", filler);
      return 1;
    }
  }
  s = run_session(core, savedir, content, 1);  /* packs 71 files on unload */
  if (!s) return 1;
  ezcore_unload(s);
  if (remove_tree(game_dir) != 0) {
    fprintf(stderr, "FAIL: cannot remove %s\n", game_dir);
    return 1;
  }
  s = run_session(core, savedir, content, 2);
  if (!s) return 1;
  ezcore_unload(s);
  char last_filler[1300];
  snprintf(last_filler, sizeof(last_filler), "%s/many/entry-69.bin", game_dir);
  if (!(read_save(srm) & LOADED_BIT) || !FILE_EXISTS(last_filler)) {
    fprintf(stderr,
            "FAIL: a save folder with more than 64 files was not kept whole\n");
    return 1;
  }
  printf("ok: a save folder with more than 64 files is kept whole\n");

  /* 7. A member name with ':' is never restored: on Windows it is a drive or
   * stream name, so "card:1" would not be a file inside the save folder. The
   * archive is written by hand here -- this check owns it -- and the session
   * after it must not find the file. */
  char colon_archive[1200], colon_path[1300];
  if (snprintf(colon_archive, sizeof(colon_archive), "%s/fixture.srm", savedir) >=
          (int)sizeof(colon_archive) ||
      snprintf(colon_path, sizeof(colon_path), "%s/card:1", game_dir) >=
          (int)sizeof(colon_path)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }
  {
    const char member[] = "card:1";
    const char payload[4] = {'E', 'Z', 'F', 'S'};
    FILE *cf = fopen(colon_archive, "wb");
    bool wrote = cf != NULL;
    unsigned char word[4] = {(unsigned char)sizeof(member) - 1, 0, 0, 0};
    if (wrote) wrote = fwrite(word, 1, 4, cf) == 4;
    if (wrote) wrote = fwrite(member, 1, 4, cf) == 4;
    unsigned char size_word[8] = {sizeof(payload), 0, 0, 0, 0, 0, 0, 0};
    if (wrote) wrote = fwrite(size_word, 1, 8, cf) == 8;
    if (wrote) wrote = fwrite(payload, 1, sizeof(payload), cf) == sizeof(payload);
    unsigned char end_word[4] = {0xFF, 0xFF, 0xFF, 0xFF};
    if (wrote) wrote = fwrite(end_word, 1, 4, cf) == 4;
    if (cf && fclose(cf) != 0) wrote = false;
    if (!wrote) {
      fprintf(stderr, "FAIL: cannot write %s\n", colon_archive);
      return 1;
    }
  }
  s = run_session(core, savedir, content, 1);
  if (!s) return 1;
  ezcore_unload(s);
  if (FILE_EXISTS(colon_path)) {
    fprintf(stderr, "FAIL: a member name with ':' was restored\n");
    return 1;
  }
  printf("ok: a member name with ':' is not restored\n");

#if !defined(_WIN32)
  /* 8. A symbolic link in the save folder is neither kept nor followed: the
   * file it points at is somebody else's. The iterator reports a link as
   * neither a file nor a folder, so the walk skips it. */
  char outside[1200], link_path[1300];
  if (snprintf(outside, sizeof(outside), "%s/outside.txt", work) >=
          (int)sizeof(outside) ||
      snprintf(link_path, sizeof(link_path), "%s/escape", game_dir) >=
          (int)sizeof(link_path)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }
  if (write_bytes(outside, (const unsigned char *)"not a save", 10) != 0 ||
      symlink(outside, link_path) != 0) {
    fprintf(stderr, "FAIL: cannot make a symbolic link\n");
    return 1;
  }
  s = run_session(core, savedir, content, 3);
  if (!s) return 1;
  ezcore_unload(s);
  if (remove_tree(game_dir) != 0) {
    fprintf(stderr, "FAIL: cannot remove %s\n", game_dir);
    return 1;
  }
  s = run_session(core, savedir, content, 1);
  if (!s) return 1;
  ezcore_unload(s);
  if (FILE_EXISTS(link_path)) {
    fprintf(stderr, "FAIL: a symbolic link was kept as a save file\n");
    return 1;
  }
  printf("ok: a symbolic link in the save folder is not kept\n");
#endif

  /* 9. A big save: two files of 8256 KiB (a PlayStation 2 memory card is
   * 8 MiB plus its spare area) are kept whole, and keeping them costs no
   * more memory than the files themselves -- the archive holds one copy of
   * the bytes, never a second. The files are written by this check, so they
   * are its own; the fixture's save rides along. */
  {
    enum { BIG_FILE = 8650752, BIG_COUNT = 2 };
    unsigned char *big = malloc(BIG_FILE);
    if (!big) {
      fprintf(stderr, "FAIL: out of memory for the big-save check\n");
      return 1;
    }
    char big_dir[1200];
    snprintf(big_dir, sizeof(big_dir), "%s/big", game_dir);
    MAKE_DIR(big_dir);
    for (int k = 0; k < BIG_COUNT; k++) {
      for (int i = 0; i < BIG_FILE; i++) big[i] = (unsigned char)(i * 7 + k * 31);
      char big_path[1300];
      snprintf(big_path, sizeof(big_path), "%s/card-%d.bin", big_dir, k);
      if (write_bytes(big_path, big, BIG_FILE) != 0) {
        free(big);
        fprintf(stderr, "FAIL: cannot write %s\n", big_path);
        return 1;
      }
    }
    free(big);
    /* A session packs the folder (16.5 MiB of files), the folder is wiped,
     * and the next session restores it before its first frame. */
    s = run_session(core, savedir, content, 1);
    if (!s) return 1;
    ezcore_unload(s);
    long long before_peak_kb = peak_rss_kb();
    if (remove_tree(game_dir) != 0) {
      fprintf(stderr, "FAIL: cannot remove %s\n", game_dir);
      return 1;
    }
    s = run_session(core, savedir, content, 1);
    if (!s) return 1;
    ezcore_unload(s);
    long long after_peak_kb = peak_rss_kb();
    for (int k = 0; k < BIG_COUNT; k++) {
      char big_path[1300];
      snprintf(big_path, sizeof(big_path), "%s/card-%d.bin", big_dir, k);
      FILE *bf = fopen(big_path, "rb");
      if (!bf) {
        fprintf(stderr, "FAIL: the big save file %d was not restored\n", k);
        return 1;
      }
      unsigned char *check = malloc(BIG_FILE);
      bool same = check && fread(check, 1, BIG_FILE, bf) == BIG_FILE &&
                  fgetc(bf) == EOF;
      fclose(bf);
      for (int i = 0; same && i < BIG_FILE; i++)
        if (check[i] != (unsigned char)(i * 7 + k * 31)) same = false;
      free(check);
      if (!same) {
        fprintf(stderr, "FAIL: the big save file %d came back changed\n", k);
        return 1;
      }
    }
    /* The peak resident size is a high-water mark, so the difference is what
     * packing and restoring the files cost at most. Allow the files' own size
     * plus 8 MiB of allocator slack: a second full copy would exceed that. */
    long long delta = after_peak_kb - before_peak_kb;
    long long allowed_kb = (long long)BIG_FILE * BIG_COUNT / 1024 + 8192;
    if (delta > allowed_kb) {
      fprintf(stderr,
              "FAIL: keeping the big save raised peak memory by %lld KiB, "
              "more than the %lld KiB the files allow\n", delta, allowed_kb);
      return 1;
    }
    printf("ok: two 8256 KiB save files survive a restart (peak +%lld KiB)\n", delta);
  }

  printf("PASS\n");
  return 0;
}
