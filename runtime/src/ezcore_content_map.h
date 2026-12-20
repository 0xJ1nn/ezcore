/* SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception */

/* ezcore_content_map.h — a read-only mapping of one file, used to hand a
 * core gigabytes of disc image without holding them in the heap. Internal
 * to the runtime: the public ABI reaches it through
 * ezcore_load_game_from_file. */
#ifndef EZCORE_CONTENT_MAP_H
#define EZCORE_CONTENT_MAP_H

#include <stddef.h>
#include <stdint.h>

struct ezcore_content_map;

/* Maps the file at [path] read-only, starting at [offset] (0 = whole file).
 * Returns NULL when the file cannot be opened, mapped, or is not longer
 * than [offset]. */
struct ezcore_content_map *ezcore_content_map_open(const char *path,
                                                   size_t offset);

/* First content byte and content length. */
const uint8_t *ezcore_content_map_data(const struct ezcore_content_map *map);
size_t ezcore_content_map_size(const struct ezcore_content_map *map);

/* Releases the mapping. Safe on NULL. */
void ezcore_content_map_close(struct ezcore_content_map *map);

#endif
