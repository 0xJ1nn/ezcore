// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

#ifndef EZVIEW_PNG_WRITE_H
#define EZVIEW_PNG_WRITE_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Writes one truecolour PNG (8 bits per channel, no alpha, no interlace).
 *
 * Pixels are read as RGBA in host byte order, four bytes per pixel, tightly
 * packed: alpha is dropped because a screenshot has no use for it and a
 * three-byte colour type keeps the file smaller. The deflate stream inside
 * IDAT uses stored (uncompressed) blocks, so the encoder needs no zlib and the
 * output is still a valid PNG that any tool can read and inflate.
 *
 * Returns true when the whole file was written; on failure nothing is removed
 * beyond the partial file the caller can see on disk. */
bool ezview_png_write_rgba(const char *path, const unsigned char *rgba,
                          unsigned width, unsigned height);

#ifdef __cplusplus
}
#endif

#endif /* EZVIEW_PNG_WRITE_H */
