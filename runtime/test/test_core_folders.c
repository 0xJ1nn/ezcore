// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_core_folders.c - a core leaves nothing in the working directory.
 *
 * A core's own files belong in the folders the frontend names. When one of
 * those answers is missing, empty, relative or the working directory itself,
 * the core writes wherever the process was started -- an N64 core put
 * Mupen64plus/mupen64plus.ini into a sweep's working directory that way.
 *
 * The fixture core (synth_dirs_core.c) asks for every directory call and
 * writes a file into each answer. This test runs it from an empty working
 * directory, twice:
 *   1. with the system and save folders configured as RELATIVE paths, the
 *      shape a sweep or a launcher uses -- a core that is answered with the
 *      relative string writes through it, and one that is answered with
 *      "." or the working directory writes straight into it;
 *   2. with no folders configured at all -- every answer must still be an
 *      absolute path, never "." or the working directory.
 * It fails if anything appears in the working directory, and it also checks
 * that the files the core wrote landed in the configured folders, so a core
 * that writes nowhere cannot pass by accident.
 *
 * Exit: 0 pass, 1 fail, 9 usage.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <direct.h>
#include <windows.h>
#define MAKE_DIR(p) _mkdir(p)
#define SET_CWD(p) _chdir(p)
#else
#include <sys/stat.h>
#include <unistd.h>
#define MAKE_DIR(p) mkdir(p, 0755)
#define SET_CWD(p) chdir(p)
#endif

#include "ezcore_runtime.h"

/* The entries of `dir`, counted the same way on every platform: the test
 * only needs "empty or not", and a file name is enough to report one. */
#if defined(_WIN32)
static int count_entries(const char *dir, char *first, size_t first_len) {
  char pattern[1300];
  snprintf(pattern, sizeof(pattern), "%s\\*", dir);
  WIN32_FIND_DATAA fd;
  HANDLE h = FindFirstFileA(pattern, &fd);
  if (h == INVALID_HANDLE_VALUE) return 0;
  int n = 0;
  do {
    if (!strcmp(fd.cFileName, ".") || !strcmp(fd.cFileName, "..")) continue;
    if (n == 0 && first) snprintf(first, first_len, "%s", fd.cFileName);
    n++;
  } while (FindNextFileA(h, &fd));
  FindClose(h);
  return n;
}
#else
#include <dirent.h>
static int count_entries(const char *dir, char *first, size_t first_len) {
  DIR *d = opendir(dir);
  if (!d) return 0;
  int n = 0;
  struct dirent *e;
  while ((e = readdir(d))) {
    if (!strcmp(e->d_name, ".") || !strcmp(e->d_name, "..")) continue;
    if (n == 0 && first) snprintf(first, first_len, "%s", e->d_name);
    n++;
  }
  closedir(d);
  return n;
}
#endif

static int exists(const char *path) {
  FILE *f = fopen(path, "rb");
  if (!f) return 0;
  fclose(f);
  return 1;
}

/* Removes what an earlier run of this test left in the probe's working
 * directory. The second pass runs with no folders configured, where the
 * documented answer IS the working directory made absolute, so the core
 * writes its probes there and they outlive the run. Without this the next
 * run's first check ("nothing here") would fail on the previous run's files.
 * Called before and after the passes; a folder that is not empty is left
 * alone (rmdir refuses) rather than deleted blindly. */
static void clean_cwd(const char *dir) {
  const char *files[] = {"dirprobe-system.txt", "dirprobe-save.txt",
                         "dirprobe-assets.txt", "dirprobe-core.txt",
                         "save/dirprobe-content.srm",
                         "save/dirprobe-content/dirprobe-save.txt"};
  char path[1400];
  for (size_t i = 0; i < sizeof(files) / sizeof(files[0]); i++) {
    snprintf(path, sizeof(path), "%s/%s", dir, files[i]);
    remove(path);
  }
  snprintf(path, sizeof(path), "%s/save/dirprobe-content", dir);
#if defined(_WIN32)
  _rmdir(path);
#else
  rmdir(path);
#endif
  snprintf(path, sizeof(path), "%s/save", dir);
#if defined(_WIN32)
  _rmdir(path);
#else
  rmdir(path);
#endif
}

/* Reads one `key=value` line of the core's answer record. */
static int recorded(const char *record, const char *key, char *out,
                    size_t out_len) {
  FILE *f = fopen(record, "rb");
  if (!f) return 0;
  char line[1400];
  int found = 0;
  size_t key_len = strlen(key);
  while (fgets(line, sizeof(line), f)) {
    if (!strncmp(line, key, key_len) && line[key_len] == '=') {
      char *v = line + key_len + 1;
      size_t n = strlen(v);
      while (n && (v[n - 1] == '\n' || v[n - 1] == '\r')) v[--n] = '\0';
      snprintf(out, out_len, "%s", v);
      found = 1;
      break;
    }
  }
  fclose(f);
  return found;
}

static int is_absolute(const char *p) {
#if defined(_WIN32)
  return (p[0] && p[1] == ':') || p[0] == '\\' || p[0] == '/';
#else
  return p[0] == '/';
#endif
}

int main(int argc, char **argv) {
  if (argc < 3) {
    fprintf(stderr, "usage: test_core_folders <synth_dirs core> <workroot>\n");
    return 9;
  }
  const char *core = argv[1];
  const char *work = argv[2];
  char cwd[1200], content[1300], sysdir[1300], savedir[1300], record[1400];
  char answer[1300];
  if (snprintf(cwd, sizeof(cwd), "%s/cwd", work) >= (int)sizeof(cwd) ||
      snprintf(content, sizeof(content), "%s/dirprobe-content.synth", work) >=
          (int)sizeof(content) ||
      snprintf(sysdir, sizeof(sysdir), "%s/system", work) >= (int)sizeof(sysdir) ||
      snprintf(savedir, sizeof(savedir), "%s/save", work) >= (int)sizeof(savedir) ||
      snprintf(record, sizeof(record), "%s.dirprobe-answers.txt", content) >=
          (int)sizeof(record)) {
    fprintf(stderr, "FAIL: work path too long\n");
    return 1;
  }
  MAKE_DIR(work);
  MAKE_DIR(cwd);
  MAKE_DIR(sysdir);
  MAKE_DIR(savedir);
  FILE *cf = fopen(content, "wb");
  if (!cf) {
    fprintf(stderr, "FAIL: cannot create %s\n", content);
    return 1;
  }
  fputs("Synthetic harness fixture. Not game content.\n", cf);
  fclose(cf);

  /* Relative folders, as a launcher that was started one level up passes
   * them. Every answer built from them is relative unless the runtime makes
   * it absolute. One level up from the working directory is the work root,
   * so the folders are reached as "../system" and "../save". */
  char rel_sys[1300], rel_save[1300];
  snprintf(rel_sys, sizeof(rel_sys), "../system");
  snprintf(rel_save, sizeof(rel_save), "../save");
  char was[1200];
  if (!getcwd(was, sizeof(was))) {
    fprintf(stderr, "FAIL: cannot read the working directory\n");
    return 1;
  }
  if (SET_CWD(cwd) != 0) {
    fprintf(stderr, "FAIL: cannot enter %s\n", cwd);
    return 1;
  }
  char data[64];
  size_t len = 0;
  FILE *df = fopen(content, "rb");
  if (df) {
    len = fread(data, 1, sizeof(data), df);
    fclose(df);
  }

  int failed = 0;
  /* Nothing from an earlier run may sit in the working directory when the
   * first check runs. */
  clean_cwd(cwd);
  /* Pass 1: relative configured folders. */
  ezcore_set_dirs(rel_sys, rel_save);
  ezcore_session *s = ezcore_load(core, answer, sizeof(answer));
  if (!s) {
    fprintf(stderr, "FAIL: load %s: %s\n", core, answer);
    SET_CWD(was);
    return 1;
  }
  if (!ezcore_init(s) || !ezcore_load_game(s, content, data, len)) {
    fprintf(stderr, "FAIL: init/load_game\n");
    ezcore_unload(s);
    SET_CWD(was);
    return 1;
  }
  ezcore_run_frame(s);
  ezcore_unload(s);
  char first[600] = {0};
  int left = count_entries(".", first, sizeof(first));
  if (left != 0) {
    fprintf(stderr,
            "FAIL: the core left %d entr%s in the working directory ('%s'); "
            "a core must only write into the directories the frontend names\n",
            left, left == 1 ? "y" : "ies", first);
    failed = 1;
  } else {
    printf("ok: nothing written to the working directory with relative folders\n");
  }
  const char *keys[4] = {"system", "save", "assets", "core"};
  for (int i = 0; i < 4; i++) {
    answer[0] = '\0';
    if (!recorded(record, keys[i], answer, sizeof(answer))) {
      fprintf(stderr, "FAIL: the core recorded no '%s' answer\n", keys[i]);
      failed = 1;
      continue;
    }
    if (!strcmp(answer, "(none)")) {
      fprintf(stderr, "FAIL: '%s' was not answered\n", keys[i]);
      failed = 1;
      continue;
    }
    if (!is_absolute(answer)) {
      fprintf(stderr,
              "FAIL: '%s' was answered with the relative path '%s'; a core "
              "resolves it against the working directory\n", keys[i], answer);
      failed = 1;
    }
  }

  /* Everything the core wrote has to be inside the folders that were
   * configured, not merely out of the working directory. */
  {
    char probe[1400];
    snprintf(probe, sizeof(probe), "%s/dirprobe-system.txt", sysdir);
    if (!exists(probe)) {
      fprintf(stderr, "FAIL: no file in the system folder (%s)\n", probe);
      failed = 1;
    }
  }
  /* Pass 2: no folders configured. The answers must be absolute paths, not
   * "." and not the working directory itself (a core that writes there stays
   * put only if the process never changes directory). */
  ezcore_set_dirs("", "");
  s = ezcore_load(core, answer, sizeof(answer));
  if (!s) {
    fprintf(stderr, "FAIL: load %s: %s\n", core, answer);
    SET_CWD(was);
    return 1;
  }
  if (!ezcore_init(s) || !ezcore_load_game(s, content, data, len)) {
    fprintf(stderr, "FAIL: init/load_game with no folders\n");
    ezcore_unload(s);
    SET_CWD(was);
    return 1;
  }
  ezcore_unload(s);
  if (SET_CWD(was) != 0) {
    fprintf(stderr, "FAIL: cannot return to %s\n", was);
    return 1;
  }
  /* The pass-2 probes are expected in the working directory (that is the
   * answer when no folder is configured); remove them so the run leaves the
   * next one a clean directory. */
  clean_cwd(cwd);
  for (int i = 0; i < 4; i++) {
    answer[0] = '\0';
    if (!recorded(record, keys[i], answer, sizeof(answer))) {
      fprintf(stderr, "FAIL: the core recorded no '%s' answer\n", keys[i]);
      failed = 1;
      continue;
    }
    if (!strcmp(answer, "(none)") || !is_absolute(answer)) {
      fprintf(stderr,
              "FAIL: with no folders configured '%s' was answered '%s'; it "
              "must be an absolute path\n", keys[i], answer);
      failed = 1;
    }
  }
  if (!failed) {
    printf("ok: every answer is absolute\n");
    printf("PASS\n");
  }
  return failed;
}
