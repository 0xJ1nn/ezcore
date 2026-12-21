// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_utf8_paths.c - a folder named 日本語 works like any other.
 *
 * Every path the runtime takes from the frontend is UTF-8: the core library
 * path, the content path, and the system and save directories. On Windows the
 * ANSI CRT and Win32 calls read those bytes in the process's code page, so a
 * folder outside it (日本語, ж) could not be opened at all -- a game in such a
 * folder failed with "Invalid argument" while the same game one folder up
 * played.
 *
 * This test runs the path surface inside one non-ASCII folder:
 *   1. the core library itself is loaded from it (dlopen/LoadLibrary);
 *   2. content in it is loaded, and the core reads the bytes unchanged;
 *   3. the core is handed SAVE and SYSTEM directories inside it, and the file
 *      it writes there is found afterwards;
 *   4. the save folder is packed into the host's battery archive on unload
 *      (a directory scan and reads through the same paths) and restored into
 *      it before the next session's first frame, after the file is wiped.
 *
 * The folder name is built from UTF-8 bytes, spelled as escapes, so the test
 * does not depend on the source file's encoding or the terminal's.
 *
 * Exit: 0 pass, 1 fail, 9 usage.
 */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "ezcore_path.h"
#include "ezcore_runtime.h"

/* "u8-" then 日 (E6 97 A5) 本 (E6 9C AC) 語 (E8 AA 9E) and a Cyrillic
 * ж (D0 B6): two scripts no Western code page holds. */
#define UTF8_DIR "/u8-\xE6\x97\xA5\xE6\x9C\xAC\xE8\xAA\x9E-\xD0\xB6"

static char g_err[1024];

static int write_file(const char *path, const char *text) {
  FILE *f = ezcore_fopen(path, "wb");
  if (!f) return -1;
  int ok = fputs(text, f) >= 0 ? 0 : -1;
  if (fclose(f) != 0) ok = -1;
  return ok;
}

static bool file_exists(const char *path) {
  FILE *f = ezcore_fopen(path, "rb");
  if (!f) return false;
  fclose(f);
  return true;
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: test_utf8_paths <synth_utf8 core> <workroot>\n");
    return 9;
  }
  char work[1200], dir[1200];
  char content[1300], sysdir[1300], savedir[1300], corefile[1400];
  char savefile[1400], extra[1400];
  const char *base = strrchr(argv[1], '/') ? strrchr(argv[1], '/') + 1 : argv[1];
  if (snprintf(work, sizeof(work), "%s", argv[2]) >= (int)sizeof(work) ||
      snprintf(dir, sizeof(dir), "%s%s", work, UTF8_DIR) >= (int)sizeof(dir) ||
      snprintf(corefile, sizeof(corefile), "%s/%s", dir, base) >=
          (int)sizeof(corefile) ||
      snprintf(content, sizeof(content), "%s/game.synth", dir) >=
          (int)sizeof(content) ||
      snprintf(sysdir, sizeof(sysdir), "%s/system", dir) >= (int)sizeof(sysdir) ||
      snprintf(savedir, sizeof(savedir), "%s/save", dir) >=
          (int)sizeof(savedir) ||
      snprintf(savefile, sizeof(savefile), "%s/game/utf8-2a.txt", savedir) >=
          (int)sizeof(savefile) ||
      snprintf(extra, sizeof(extra), "%s/game/extra.dat", savedir) >=
          (int)sizeof(extra)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }
  {
    /* The folders are made with the platform's own call, like the other tests
     * do: this test's subject is the UTF-8 path reaching the runtime's file
     * calls, not the way a folder is created. */
#if defined(_WIN32)
    ezcore_mkdir(work);
    ezcore_mkdir(dir);
    ezcore_mkdir(sysdir);
    ezcore_mkdir(savedir);
#else
    ezcore_mkdir(work, 0755);
    ezcore_mkdir(dir, 0755);
    ezcore_mkdir(sysdir, 0755);
    ezcore_mkdir(savedir, 0755);
#endif
  }
  if (write_file(content, "marker=2a\n") != 0) {
    fprintf(stderr, "FAIL: cannot write %s\n", content);
    return 1;
  }

  /* The core library copied into the non-ASCII folder: loading it is the
   * dynamic-loader half of the path surface. */
  {
    FILE *in = ezcore_fopen(argv[1], "rb");
    FILE *out = in ? ezcore_fopen(corefile, "wb") : NULL;
    if (!in || !out) {
      fprintf(stderr, "FAIL: cannot copy the core into %s\n", dir);
      if (in) fclose(in);
      if (out) fclose(out);
      return 1;
    }
    unsigned char buf[8192];
    size_t got;
    while ((got = fread(buf, 1, sizeof(buf), in)) > 0) fwrite(buf, 1, got, out);
    fclose(in);
    fclose(out);
  }

  char data[64];
  size_t len = 0;
  FILE *cf = ezcore_fopen(content, "rb");
  if (cf) {
    len = fread(data, 1, sizeof(data), cf);
    fclose(cf);
  }
  if (len == 0) {
    fprintf(stderr, "FAIL: cannot read %s\n", content);
    return 1;
  }

  ezcore_set_dirs(sysdir, savedir);
  ezcore_session *s = ezcore_load(corefile, g_err, sizeof(g_err));
  if (!s) {
    fprintf(stderr, "FAIL: load %s: %s\n", corefile, g_err);
    return 1;
  }
  if (!ezcore_init(s)) {
    fprintf(stderr, "FAIL: init\n");
    ezcore_unload(s);
    return 1;
  }
  if (!ezcore_load_game(s, content, data, len)) {
    fprintf(stderr, "FAIL: load_game %s\n", content);
    ezcore_unload(s);
    return 1;
  }
  ezcore_run_frame(s);
  if (write_file(extra, "scanned") != 0) {
    fprintf(stderr, "FAIL: cannot write %s\n", extra);
    ezcore_unload(s);
    return 1;
  }
  ezcore_unload(s);
  printf("ok: core, content and save folder used from %s\n", dir);
  if (!file_exists(savefile)) {
    fprintf(stderr, "FAIL: the core's file never reached %s\n", savefile);
    return 1;
  }

  /* Wipe the files and load again. The first unload packed the save folder
   * into the battery archive (a directory scan, reads and a write through the
   * same paths), and load_game restores it before the core runs, so both
   * files are back before the core could have written them itself. */
  ezcore_remove(savefile);
  ezcore_remove(extra);
  s = ezcore_load(corefile, g_err, sizeof(g_err));
  if (!s || !ezcore_init(s)) {
    fprintf(stderr, "FAIL: second session: %s\n", g_err);
    if (s) ezcore_unload(s);
    return 1;
  }
  bool loaded = ezcore_load_game(s, content, data, len);
  bool restored = loaded && file_exists(savefile) && file_exists(extra);
  ezcore_unload(s);
  if (!loaded) {
    fprintf(stderr, "FAIL: second load_game\n");
    return 1;
  }
  if (!restored) {
    fprintf(stderr,
            "FAIL: the battery archive did not bring the folder back into %s\n",
            savedir);
    return 1;
  }
  printf("ok: the save folder round-tripped through the battery archive\n");

  printf("PASS\n");
  return 0;
}
