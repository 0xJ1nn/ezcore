// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* ezcore_content_map.c — content mapped from disk instead of read into the
 * heap.
 *
 * A disc image is gigabytes. Reading it whole (File.readAsBytes, malloc +
 * fread) costs its size in RAM, which no phone has for a Wii or PS2 image.
 * Mapping it read-only costs only the pages the core touches, and the
 * operating system can drop clean pages under pressure and fault them back
 * in on demand.
 *
 * The mapping is opened here and closed by the session that owns it
 * (runtime.c), after the core is done with the content.
 */
#include <stdlib.h>
#include <string.h>

#include "ezcore_content_map.h"

#ifdef _WIN32
#include <windows.h>

#include "ezcore_path.h"
#else
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

struct ezcore_content_map {
  const uint8_t *data; /* content start (after the alignment shift) */
  size_t size;        /* content length */
  size_t map_size;    /* bytes actually mapped */
  size_t shift;       /* offset - page-aligned start */
#ifdef _WIN32
  void *base;
  HANDLE view;
  HANDLE file;
#else
  void *base;
  int fd;
#endif
};

const uint8_t *ezcore_content_map_data(const struct ezcore_content_map *map) {
  return map ? map->data : NULL;
}

size_t ezcore_content_map_size(const struct ezcore_content_map *map) {
  return map ? map->size : 0;
}

#ifdef _WIN32

struct ezcore_content_map *ezcore_content_map_open(const char *path,
                                                   size_t offset) {
  if (!path) return NULL;
  wchar_t *wide = ezcore_path_wide(path);
  if (!wide) return NULL;
  HANDLE file = CreateFileW(wide, GENERIC_READ, FILE_SHARE_READ, NULL,
                            OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
  free(wide);
  if (file == INVALID_HANDLE_VALUE) return NULL;
  LARGE_INTEGER size;
  if (!GetFileSizeEx(file, &size) || (uint64_t)size.QuadPart <= offset) {
    CloseHandle(file);
    return NULL;
  }
  SYSTEM_INFO info;
  GetSystemInfo(&info);
  const size_t granule = info.dwAllocationGranularity;
  const size_t aligned = offset - (offset % granule);
  const uint64_t map64 = (uint64_t)size.QuadPart - aligned;
  if (map64 > SIZE_MAX) {
    CloseHandle(file);
    return NULL;
  }
  HANDLE view = CreateFileMappingA(file, NULL, PAGE_WRITECOPY, 0, 0, NULL);
  if (!view) {
    CloseHandle(file);
    return NULL;
  }
  void *base = MapViewOfFile(view, FILE_MAP_COPY, (DWORD)(aligned >> 32),
                            (DWORD)(aligned & 0xFFFFFFFF), (SIZE_T)map64);
  if (!base) {
    CloseHandle(view);
    CloseHandle(file);
    return NULL;
  }
  struct ezcore_content_map *map = calloc(1, sizeof(*map));
  if (!map) {
    UnmapViewOfFile(base);
    CloseHandle(view);
    CloseHandle(file);
    return NULL;
  }
  map->base = base;
  map->shift = offset - aligned;
  map->data = (const uint8_t *)base + map->shift;
  map->size = (size_t)((uint64_t)size.QuadPart - offset);
  map->map_size = (size_t)map64;
  map->file = file;
  map->view = view;
  return map;
}

void ezcore_content_map_close(struct ezcore_content_map *map) {
  if (!map) return;
  UnmapViewOfFile(map->base);
  CloseHandle(map->view);
  CloseHandle(map->file);
  free(map);
}

#else

struct ezcore_content_map *ezcore_content_map_open(const char *path,
                                                   size_t offset) {
  if (!path) return NULL;
  int fd = open(path, O_RDONLY);
  if (fd < 0) return NULL;
  struct stat st;
  if (fstat(fd, &st) != 0 || (uint64_t)st.st_size <= offset) {
    close(fd);
    return NULL;
  }
  const size_t page = (size_t)sysconf(_SC_PAGESIZE);
  const size_t aligned = offset - (offset % page);
  const uint64_t map64 = (uint64_t)st.st_size - aligned;
  if (map64 > SIZE_MAX) {
    close(fd);
    return NULL;
  }
  void *base = mmap(NULL, (size_t)map64, PROT_READ | PROT_WRITE, MAP_PRIVATE,
                    fd, (off_t)aligned);
  if (base == MAP_FAILED) {
    close(fd);
    return NULL;
  }
  struct ezcore_content_map *map = calloc(1, sizeof(*map));
  if (!map) {
    munmap(base, (size_t)map64);
    close(fd);
    return NULL;
  }
  map->base = base;
  map->shift = offset - aligned;
  map->data = (const uint8_t *)base + map->shift;
  map->size = (size_t)((uint64_t)st.st_size - offset);
  map->map_size = (size_t)map64;
  map->fd = fd;
  return map;
}

void ezcore_content_map_close(struct ezcore_content_map *map) {
  if (!map) return;
  munmap(map->base, map->map_size);
  close(map->fd);
  free(map);
}

#endif
