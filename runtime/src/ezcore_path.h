// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* One path seam for every file the runtime touches.
 *
 * The runtime speaks UTF-8 everywhere: the embedding app hands it UTF-8
 * strings (Dart encodes with utf8.encode), a core gets UTF-8 back, and the
 * test harness builds UTF-8 itself. POSIX already treats a path as bytes, so
 * there the seam is a plain stdio call.
 *
 * Windows is the reason this exists. Its C runtime and its ANSI Win32 calls
 * (fopen, FindFirstFileA, LoadLibraryA, ...) read the path in the process's
 * ANSI code page -- 1252 on an English install -- so a folder named 日本語 or ж
 * cannot be opened there at all ("Invalid argument"). The only calls that
 * take the real path are the wide ones, so on Windows every path is converted
 * to UTF-16 once, here, and the wide call is used. Callers keep one code path:
 * they never see a wchar_t.
 */
#ifndef EZCORE_PATH_H
#define EZCORE_PATH_H

#include <stdbool.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

/* UTF-8 to UTF-16, allocated with malloc. NULL on failure. Windows only:
 * every other target passes the path straight through. */
#if defined(_WIN32)
wchar_t *ezcore_path_wide(const char *utf8);
#define EZCORE_PATH_WIDE_FREE(p) free(p)
#else
#define EZCORE_PATH_WIDE_FREE(p) ((void)(p))
#endif

/* fopen with the same mode strings as fopen ("rb", "wb", ...). */
FILE *ezcore_fopen(const char *utf8_path, const char *mode);

/* stat into a caller's struct, 0 on success like stat(). The struct is the
 * platform's own (struct stat on POSIX, struct _stat on Windows), which is
 * what every caller here already used. */
#if defined(_WIN32)
#include <sys/stat.h>
int ezcore_stat(const char *utf8_path, struct _stat *st);
#else
#include <sys/stat.h>
int ezcore_stat(const char *utf8_path, struct stat *st);
#endif

/* remove() and mkdir(), 0 on success. mkdir takes no mode on Windows. */
int ezcore_remove(const char *utf8_path);
#if defined(_WIN32)
int ezcore_mkdir(const char *utf8_path);
#else
int ezcore_mkdir(const char *utf8_path, unsigned mode);
#endif

/* The current directory as an absolute UTF-8 path, NULL on failure. */
char *ezcore_getcwd_abs(void);

/* The entries of `dir` one at a time, UTF-8 names, without "." and "..".
 * A directory entry is reported with is_dir set and size 0; a regular file
 * with its size. Returns an opaque handle, or NULL when the folder cannot be
 * read. */
typedef struct ezcore_dir_iter ezcore_dir_iter;
ezcore_dir_iter *ezcore_dir_open(const char *utf8_dir);
/* Fills name (at least 260 bytes) and the entry's kind. False at the end. */
bool ezcore_dir_next(ezcore_dir_iter *it, char *name, size_t name_len,
                     bool *is_dir, unsigned long long *size);
void ezcore_dir_close(ezcore_dir_iter *it);

/* Joins a folder and a name with the platform's separator. */
void ezcore_path_join(char *out, size_t out_len, const char *dir,
                      const char *name);

#ifdef __cplusplus
}  /* extern "C" */
#endif

#endif  /* EZCORE_PATH_H */
