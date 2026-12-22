// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* The path seam for POSIX targets: paths are byte strings, and UTF-8 is
 * just one encoding of them, so every call is the plain libc one. */
#include "ezcore_path.h"

#include <dirent.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

FILE *ezcore_fopen(const char *utf8_path, const char *mode) {
  return utf8_path ? fopen(utf8_path, mode) : NULL;
}

int ezcore_stat(const char *utf8_path, struct stat *st) {
  return utf8_path ? stat(utf8_path, st) : -1;
}

int ezcore_remove(const char *utf8_path) {
  return utf8_path ? remove(utf8_path) : -1;
}

int ezcore_mkdir(const char *utf8_path, unsigned mode) {
  return utf8_path ? mkdir(utf8_path, (mode_t)mode) : -1;
}

char *ezcore_getcwd_abs(void) {
  char buf[PATH_MAX];
  if (!getcwd(buf, sizeof(buf))) buf[0] = '\0';
  if (!buf[0]) snprintf(buf, sizeof(buf), ".");
  size_t len = strlen(buf);
  char *out = (char *)malloc(len + 1);
  if (out) memcpy(out, buf, len + 1);
  return out;
}

struct ezcore_dir_iter {
  DIR *d;
  char dir[1200];
};

ezcore_dir_iter *ezcore_dir_open(const char *utf8_dir) {
  if (!utf8_dir) return NULL;
  DIR *d = opendir(utf8_dir);
  if (!d) return NULL;
  ezcore_dir_iter *it = (ezcore_dir_iter *)calloc(1, sizeof(*it));
  if (!it) {
    closedir(d);
    return NULL;
  }
  snprintf(it->dir, sizeof(it->dir), "%s", utf8_dir);
  it->d = d;
  return it;
}

bool ezcore_dir_next(ezcore_dir_iter *it, char *name, size_t name_len,
                     bool *is_dir, unsigned long long *size) {
  if (!it) return false;
  for (;;) {
    struct dirent *ent = readdir(it->d);
    if (!ent) return false;
    if (!strcmp(ent->d_name, ".") || !strcmp(ent->d_name, "..")) continue;
    snprintf(name, name_len, "%s", ent->d_name);
    *is_dir = false;
    *size = 0;
    char full[1300];
    struct stat st;
    snprintf(full, sizeof(full), "%s/%s", it->dir, ent->d_name);
    /* lstat, not stat: a symbolic link is reported as neither a folder nor
     * a file, because following one could read or write outside the folder
     * (a save folder is untrusted input). A caller that only walks regular
     * files and folders therefore skips links.
     * is_dir stays false and size stays 0 for a link, a device, a socket. */
    if (lstat(full, &st) != 0) continue;
    if (S_ISDIR(st.st_mode)) {
      *is_dir = true;
    } else if (S_ISREG(st.st_mode)) {
      *size = (unsigned long long)st.st_size;
    }
    return true;
  }
}

void ezcore_dir_close(ezcore_dir_iter *it) {
  if (!it) return;
  closedir(it->d);
  free(it);
}

void ezcore_path_join(char *out, size_t out_len, const char *dir,
                      const char *name) {
  snprintf(out, out_len, "%s/%s", dir, name);
}
