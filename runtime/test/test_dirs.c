// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_dirs.c - a core's system and save files land in the directories the
 * frontend names.
 *
 * libretro gives a core two places for files it keeps itself:
 * GET_SYSTEM_DIRECTORY for game-agnostic data (BIOS-adjacent configs, ini
 * files) and GET_SAVE_DIRECTORY for save data. A frontend that declines either
 * query, or answers ".", leaves the core to write into the process's working
 * directory: an N64 core wrote Mupen64plus/mupen64plus.ini there during a
 * sweep, which put a core's file in the repository root.
 *
 * The fixture core here writes one file into each directory it is given and
 * records the answers it received next to the content file, which this test
 * creates inside its own work directory. The test runs it from an empty
 * working directory and checks three things:
 *   1. both files appear inside the directories passed to ezcore_set_dirs();
 *   2. the working directory is still empty afterwards;
 *   3. with no directories configured the answers are absolute paths (the
 *      current directory made absolute), not ".", so they do not follow the
 *      process if it changes directory.
 *
 * Exit: 0 pass, 1 fail, 9 usage.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <direct.h>
#define MAKE_DIR(p) _mkdir(p)
#define SET_CWD(p) _chdir(p)
#else
#include <sys/stat.h>
#include <unistd.h>
#define MAKE_DIR(p) mkdir(p, 0755)
#define SET_CWD(p) chdir(p)
#endif

#include "ezcore_runtime.h"

static int count_entries(const char *dir) {
  char cmd[1200];
#if defined(_WIN32)
  snprintf(cmd, sizeof(cmd), "dir /b \"%s\" 2>nul | find /c /v \"\"", dir);
#else
  snprintf(cmd, sizeof(cmd), "ls -A '%s' 2>/dev/null | wc -l", dir);
#endif
  FILE *p = popen(cmd, "r");
  if (!p) return -1;
  int n = -1;
  if (fscanf(p, "%d", &n) != 1) n = -1;
  pclose(p);
  return n;
}

static int exists(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f) return 0;
  fclose(f);
  return 1;
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: test_dirs <synth_write_dirs core> <workroot>\n");
    return 9;
  }
  const char *core = argv[1];
  const char *work = argv[2];
  char content[1200];
  char sysdir[1200], savedir[1200], cwd[1200], sysfile[1200], savefile[1200];
  if (snprintf(content, sizeof(content), "%s/synth-content.bin", work) >= (int)sizeof(content) ||
      snprintf(sysdir, sizeof(sysdir), "%s/system", work) >= (int)sizeof(sysdir) ||
      snprintf(savedir, sizeof(savedir), "%s/save", work) >= (int)sizeof(savedir) ||
      snprintf(cwd, sizeof(cwd), "%s/cwd", work) >= (int)sizeof(cwd)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }
  MAKE_DIR(work);
  MAKE_DIR(sysdir);
  MAKE_DIR(savedir);
  MAKE_DIR(cwd);
  /* The content lives in the work directory, so the fixture's record of the
   * directory answers lands there too instead of in the checkout. */
  FILE *cf = fopen(content, "wb");
  if (!cf) {
    fprintf(stderr, "FAIL: cannot create %s\n", content);
    return 1;
  }
  fputs("Synthetic harness fixture. Not game content.\n", cf);
  fclose(cf);
  snprintf(sysfile, sizeof(sysfile), "%s/synth-system.cfg", sysdir);
  /* One folder per game inside the save location: a core's files are named
   * by the core, so two games must never share a folder. The content is
   * synth-content.bin, so its folder is synth-content. */
  snprintf(savefile, sizeof(savefile), "%s/synth-content/synth-save.dat", savedir);
  remove(sysfile);
  remove(savefile);

  char err[512] = {0};
  ezcore_set_dirs(sysdir, savedir);
  ezcore_session *s = ezcore_load(core, err, sizeof(err));
  if (!s) {
    fprintf(stderr, "FAIL: load %s: %s\n", core, err);
    return 1;
  }
  if (!ezcore_init(s)) {
    fprintf(stderr, "FAIL: init %s\n", core);
    ezcore_unload(s);
    return 1;
  }
  FILE *f = fopen(content, "rb");
  if (!f) {
    fprintf(stderr, "FAIL: cannot open %s\n", content);
    ezcore_unload(s);
    return 1;
  }
  char data[256];
  size_t n = fread(data, 1, sizeof(data), f);
  fclose(f);

  /* Run the core from an empty directory, as a sweep or a launcher would. */
  char was[1200];
  if (!getcwd(was, sizeof(was))) {
    fprintf(stderr, "FAIL: cannot read the working directory\n");
    ezcore_unload(s);
    return 1;
  }
  if (SET_CWD(cwd) != 0) {
    fprintf(stderr, "FAIL: cannot enter %s\n", cwd);
    ezcore_unload(s);
    return 1;
  }
  int ok = ezcore_load_game(s, content, data, n);
  if (ok) ezcore_run_frame(s);
  ezcore_unload(s);
  int entries = count_entries(".");
  if (SET_CWD(was) != 0) {
    fprintf(stderr, "FAIL: cannot return to %s\n", was);
    return 1;
  }
  if (!ok) {
    fprintf(stderr, "FAIL: load_game %s\n", content);
    return 1;
  }
  if (entries != 0) {
    fprintf(stderr,
            "FAIL: the core left %d entr%s in the working directory; a core "
            "must only write into the directories the frontend names\n",
            entries, entries == 1 ? "y" : "ies");
    return 1;
  }
  printf("ok: the working directory stays empty\n");
  if (!exists(sysfile)) {
    fprintf(stderr, "FAIL: no system file at %s\n", sysfile);
    return 1;
  }
  if (!exists(savefile)) {
    fprintf(stderr, "FAIL: no save file at %s\n", savefile);
    return 1;
  }
  printf("ok: the core wrote into the system and save directories\n");

  /* 3. No directories configured: the answers must be the current directory
   * as an absolute path, not ".", so a core that writes there keeps writing
   * to the same place if the process changes directory. The fixture records
   * what it was told next to the content, inside the work directory. */
  ezcore_set_dirs("", "");
  char answer_path[1200], line_sys[1200] = {0}, line_save[1200] = {0};
  const char *slash = strrchr(content, '/');
  int dir_len = slash ? (int)(slash - content) : 0;
  snprintf(answer_path, sizeof(answer_path), "%.*s/synth-dir-answer.txt",
           dir_len, content);
  remove(answer_path);
  ezcore_session *bare = ezcore_load(core, err, sizeof(err));
  if (!bare) {
    fprintf(stderr, "FAIL: load %s: %s\n", core, err);
    return 1;
  }
  if (!ezcore_init(bare)) {
    fprintf(stderr, "FAIL: init %s\n", core);
    ezcore_unload(bare);
    return 1;
  }
  if (!ezcore_load_game(bare, content, data, n)) {
    fprintf(stderr, "FAIL: load_game %s with no directories\n", content);
    ezcore_unload(bare);
    return 1;
  }
  ezcore_run_frame(bare);
  ezcore_unload(bare);
  FILE *af = fopen(answer_path, "rb");
  if (!af) {
    fprintf(stderr, "FAIL: the fixture recorded no directory answers\n");
    return 1;
  }
  if (fscanf(af, "system=%1199s\n", line_sys) != 1 ||
      fscanf(af, "save=%1199s\n", line_save) != 1) {
    fclose(af);
    fprintf(stderr, "FAIL: the fixture's directory answers are unreadable\n");
    return 1;
  }
  fclose(af);
#if defined(_WIN32)
  const int absolute_sys = line_sys[1] == ':' || line_sys[0] == '\\';
  const int absolute_save = line_save[1] == ':' || line_save[0] == '\\';
#else
  const int absolute_sys = line_sys[0] == '/';
  const int absolute_save = line_save[0] == '/';
#endif
  if (!absolute_sys || !absolute_save) {
    fprintf(stderr,
            "FAIL: with no directories configured the runtime answered "
            "'%s' and '%s'; a relative answer lets a core write into wherever "
            "it was started\n", line_sys, line_save);
    return 1;
  }
  printf("ok: unset directories are answered as absolute paths\n");
  printf("PASS\n");
  return 0;
}
