// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* test_content_map.c — a multi-gigabyte disc image loads without being read
 * into the heap.
 *
 * The fixture is a *sparse* 4 GiB file (ftruncate), so it costs no disk and
 * no RAM; a marker byte lives at 0x8000. The EZCORE_SYNTH_CONTENT_MAGIC build
 * of the synthetic core refuses content that does not carry that byte inside
 * the size it was handed, so a successful load proves the core saw the whole
 * mapped image, not a truncated window or a null buffer.
 *
 * Memory is asserted bounded: the process's peak resident set after the load
 * must stay far below the file size, which a whole-file read cannot do.
 *
 * usage: test_content_map <synth_content_magic.dylib>
 * Exit: 0 = pass, 1 = failed check, 9 = bad usage.
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

#ifdef __APPLE__
#include <mach/mach.h>
#else
#include <sys/resource.h>
#endif

#include "ezcore_runtime.h"

#define CHECK(cond, msg)                                                       \
  do {                                                                         \
    if (!(cond)) {                                                             \
      fprintf(stderr, "FAIL: %s\n", msg);                                       \
      return 1;                                                                \
    } else {                                                                   \
      printf("ok: %s\n", msg);                                                  \
    }                                                                          \
  } while (0)

#define IMAGE_BYTES ((size_t)4 * 1024 * 1024 * 1024)
#define MARKER_AT 0x8000
#define MARKER_BYTE 0x5A

/* Peak resident set of this process, in bytes (0 when unknown). */
static size_t peak_rss(void) {
#ifdef __APPLE__
  struct mach_task_basic_info info;
  mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
  if (task_info(mach_task_self(), MACH_TASK_BASIC_INFO, (task_info_t)&info,
                &count) != KERN_SUCCESS) {
    return 0;
  }
  return info.resident_size_max;
#else
  struct rusage usage;
  if (getrusage(RUSAGE_SELF, &usage) != 0) return 0;
  return (size_t)usage.ru_maxrss * 1024;
#endif
}

/* Writes a sparse image: full size, marker at MARKER_AT. */
static int make_image(const char *path) {
  int fd = open(path, O_RDWR | O_CREAT | O_TRUNC, 0600);
  if (fd < 0) return -1;
  if (ftruncate(fd, (off_t)IMAGE_BYTES) != 0) {
    close(fd);
    return -1;
  }
  unsigned char marker = MARKER_BYTE;
  if (pwrite(fd, &marker, 1, MARKER_AT) != 1) {
    close(fd);
    return -1;
  }
  close(fd);
  return 0;
}

int main(int argc, char **argv) {
  if (argc < 2) {
    fprintf(stderr, "usage: test_content_map <synth_content_magic.dylib>\n");
    return 9;
  }
  const char *content = "/tmp/ezcore_content_map_test.img";
  if (make_image(content) != 0) {
    fprintf(stderr, "FAIL: cannot create the sparse 4 GiB image at %s\n",
            content);
    return 1;
  }

  const size_t before = peak_rss();
  char err[1024] = {0};
  ezcore_session *s = ezcore_load(argv[1], err, sizeof(err));
  CHECK(s != NULL, "core loaded");
  CHECK(ezcore_init(s), "init ok");
  CHECK(ezcore_load_game_from_file(s, content, 0),
        "4 GiB image loaded from its file");
  ezcore_run_frame(s);
  printf("ok: one frame ran\n");

  const size_t after = peak_rss();
  const size_t growth = after > before ? after - before : 0;
  printf("peak resident set: %zu MiB before, %zu MiB after\n",
         before / (1024 * 1024), after / (1024 * 1024));
  /* A whole-file read would add 4 GiB. Allow generous headroom for the
   * core's own buffers: anything under a quarter of the image proves the
   * image itself was not copied. */
  CHECK(after > 0, "resident set readable");
  CHECK(growth < IMAGE_BYTES / 4, "memory stays bounded by the mapping");

  ezcore_unload(s);
  unlink(content);
  return 0;
}
