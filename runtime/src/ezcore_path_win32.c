// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* The path seam for Windows: every UTF-8 path is converted to UTF-16 and the
 * wide CRT/Win32 call is used, because the ANSI ones read the path in the
 * process's code page and cannot open a folder named 日本語 or ж. */
#include "ezcore_path.h"

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <stdlib.h>
#include <string.h>
#include <wchar.h>

wchar_t *ezcore_path_wide(const char *utf8) {
  if (!utf8) return NULL;
  int n = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
  if (n <= 0) return NULL;
  wchar_t *wide = (wchar_t *)malloc((size_t)n * sizeof(wchar_t));
  if (!wide) return NULL;
  if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, n) <= 0) {
    free(wide);
    return NULL;
  }
  return wide;
}

FILE *ezcore_fopen(const char *utf8_path, const char *mode) {
  wchar_t *path = ezcore_path_wide(utf8_path);
  wchar_t wmode[16];
  if (!path) return NULL;
  if (mbstowcs(wmode, mode, sizeof(wmode) / sizeof(wmode[0])) == (size_t)-1) {
    free(path);
    return NULL;
  }
  FILE *f = _wfopen(path, wmode);
  free(path);
  return f;
}

int ezcore_stat(const char *utf8_path, struct _stat *st) {
  wchar_t *path = ezcore_path_wide(utf8_path);
  if (!path) return -1;
  int rc = _wstat(path, st);
  free(path);
  return rc;
}

int ezcore_remove(const char *utf8_path) {
  wchar_t *path = ezcore_path_wide(utf8_path);
  if (!path) return -1;
  int rc = _wremove(path);
  free(path);
  return rc;
}

int ezcore_mkdir(const char *utf8_path) {
  wchar_t *path = ezcore_path_wide(utf8_path);
  if (!path) return -1;
  BOOL created = CreateDirectoryW(path, NULL);
  DWORD last = GetLastError();
  free(path);
  if (!created && last != ERROR_ALREADY_EXISTS) return -1;
  return 0;
}

char *ezcore_getcwd_abs(void) {
  DWORD len = GetFullPathNameW(L".", 0, NULL, NULL);
  if (len == 0) return NULL;
  wchar_t *wide = (wchar_t *)malloc((size_t)len * sizeof(wchar_t));
  if (!wide) return NULL;
  if (GetFullPathNameW(L".", len, wide, NULL) == 0) {
    free(wide);
    return NULL;
  }
  int n = WideCharToMultiByte(CP_UTF8, 0, wide, -1, NULL, 0, NULL, NULL);
  if (n <= 0) {
    free(wide);
    return NULL;
  }
  char *out = (char *)malloc((size_t)n);
  if (out) WideCharToMultiByte(CP_UTF8, 0, wide, -1, out, n, NULL, NULL);
  free(wide);
  return out;
}

struct ezcore_dir_iter {
  HANDLE h;
  WIN32_FIND_DATAW fd;
  bool pending;
  char dir[1200];
};

ezcore_dir_iter *ezcore_dir_open(const char *utf8_dir) {
  if (!utf8_dir) return NULL;
  char pattern[1300];
  snprintf(pattern, sizeof(pattern), "%s\\*", utf8_dir);
  wchar_t *wide = ezcore_path_wide(pattern);
  if (!wide) return NULL;
  ezcore_dir_iter *it = (ezcore_dir_iter *)calloc(1, sizeof(*it));
  if (!it) {
    free(wide);
    return NULL;
  }
  snprintf(it->dir, sizeof(it->dir), "%s", utf8_dir);
  it->h = FindFirstFileW(wide, &it->fd);
  free(wide);
  if (it->h == INVALID_HANDLE_VALUE) {
    free(it);
    return NULL;
  }
  it->pending = true;
  return it;
}

bool ezcore_dir_next(ezcore_dir_iter *it, char *name, size_t name_len,
                     bool *is_dir, unsigned long long *size) {
  if (!it) return false;
  for (;;) {
    if (!it->pending) {
      if (!FindNextFileW(it->h, &it->fd)) return false;
    }
    it->pending = false;
    const wchar_t *wname = it->fd.cFileName;
    if (!wcscmp(wname, L".") || !wcscmp(wname, L"..")) continue;
    int n = WideCharToMultiByte(CP_UTF8, 0, wname, -1, name, (int)name_len,
                               NULL, NULL);
    if (n <= 0) name[0] = '\0';
    /* A reparse point (a junction or a symbolic link) is reported as
     * neither a folder nor a file: following it could read or write outside
     * the folder. A caller that only walks regular files and folders skips
     * it, the same rule the POSIX iterator follows with lstat. */
    bool link = (it->fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
    *is_dir = !link && (it->fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
    *size = link ? 0 : ((unsigned long long)it->fd.nFileSizeHigh << 32) |
                        it->fd.nFileSizeLow;
    if (*is_dir) *size = 0;
    return true;
  }
}

void ezcore_dir_close(ezcore_dir_iter *it) {
  if (!it) return;
  FindClose(it->h);
  free(it);
}

void ezcore_path_join(char *out, size_t out_len, const char *dir,
                      const char *name) {
  snprintf(out, out_len, "%s\\%s", dir, name);
}
