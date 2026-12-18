// SPDX-License-Identifier: GPL-3.0-only WITH LicenseRef-ezCORE-core-module-exception

/* png_write.c — a small, original PNG writer.
 *
 * A screenshot has to be a real PNG so any viewer or agent can open it, and the
 * player has no compression library to lean on. The deflate stream inside IDAT
 * therefore uses stored (uncompressed) blocks: a valid, spec-conforming zlib
 * stream whose payload is copied verbatim, with the Adler-32 checksum zlib
 * requires. Filters are all zero (None), so decoding needs nothing else.
 * Chunks are CRC-32 protected as the format demands. No third-party code: the
 * CRC and Adler tables are computed here.
 */
#include "png_write.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t g_crc_table[256];
static int g_crc_ready = 0;

static void crc_init(void) {
  for (uint32_t n = 0; n < 256; n++) {
    uint32_t c = n;
    for (int k = 0; k < 8; k++) c = (c & 1u) ? 0xEDB88320u ^ (c >> 1) : c >> 1;
    g_crc_table[n] = c;
  }
  g_crc_ready = 1;
}

/* CRC over [type || data], starting and ending with the algorithm's usual
 * register state so the caller only concatenates the two parts. */
static uint32_t crc32_update(uint32_t crc, const unsigned char *buf, size_t len) {
  if (!g_crc_ready) crc_init();
  for (size_t i = 0; i < len; i++)
    crc = g_crc_table[(crc ^ buf[i]) & 0xFFu] ^ (crc >> 8);
  return crc;
}

static uint32_t adler32_bytes(const unsigned char *buf, size_t len) {
  uint32_t a = 1, b = 0;
  for (size_t i = 0; i < len; i++) {
    a = (a + buf[i]) % 65521u;
    b = (b + a) % 65521u;
  }
  return (b << 16) | a;
}

static bool write_chunk(FILE *f, const char type[4], const unsigned char *data,
                        size_t len) {
  unsigned char head[4];
  head[0] = (unsigned char)((len >> 24) & 0xFF);
  head[1] = (unsigned char)((len >> 16) & 0xFF);
  head[2] = (unsigned char)((len >> 8) & 0xFF);
  head[3] = (unsigned char)(len & 0xFF);
  if (fwrite(head, 1, 4, f) != 4) return false;
  if (fwrite(type, 1, 4, f) != 4) return false;
  if (len && fwrite(data, 1, len, f) != len) return false;

  uint32_t crc = 0xFFFFFFFFu;
  crc = crc32_update(crc, (const unsigned char *)type, 4);
  if (len) crc = crc32_update(crc, data, len);
  crc ^= 0xFFFFFFFFu;
  /* PNG stores every integer, the CRC included, most significant byte first. */
  unsigned char tail[4];
  tail[0] = (unsigned char)((crc >> 24) & 0xFF);
  tail[1] = (unsigned char)((crc >> 16) & 0xFF);
  tail[2] = (unsigned char)((crc >> 8) & 0xFF);
  tail[3] = (unsigned char)(crc & 0xFF);
  return fwrite(tail, 1, 4, f) == 4;
}

bool ezview_png_write_rgba(const char *path, const unsigned char *rgba,
                          unsigned width, unsigned height) {
  if (!path || !path[0] || !rgba || width == 0 || height == 0) return false;

  /* Filtered scanlines: one filter byte (None) then three bytes per pixel. */
  size_t stride = 1 + (size_t)width * 3;
  size_t raw_len = stride * (size_t)height;
  unsigned char *raw = (unsigned char *)malloc(raw_len);
  if (!raw) return false;
  for (unsigned y = 0; y < height; y++) {
    unsigned char *row = raw + (size_t)y * stride;
    row[0] = 0; /* filter: None */
    for (unsigned x = 0; x < width; x++) {
      const unsigned char *src = rgba + ((size_t)y * width + x) * 4;
      row[1 + x * 3] = src[0];
      row[2 + x * 3] = src[1];
      row[3 + x * 3] = src[2];
    }
  }

  /* zlib stream: 2-byte header, stored blocks, 4-byte Adler-32. A stored block
   * carries 5 bytes of framing around at most 65535 payload bytes. */
  size_t blocks = raw_len == 0 ? 1 : (raw_len + 65534u) / 65535u;
  size_t zlib_len = 2 + raw_len + blocks * 5 + 4;
  unsigned char *zlib = (unsigned char *)malloc(zlib_len);
  if (!zlib) {
    free(raw);
    return false;
  }
  zlib[0] = 0x78; /* CM=8 (deflate), CINFO=7 (32 KiB window) */
  zlib[1] = 0x01; /* FCHECK makes 0x7801 a multiple of 31 */
  size_t pos = 2, off = 0;
  while (off < raw_len || off == 0) {
    size_t n = raw_len - off < 65535u ? raw_len - off : 65535u;
    int final = (off + n == raw_len);
    zlib[pos++] = (unsigned char)(final ? 1 : 0); /* BFINAL, BTYPE=00 stored */
    zlib[pos++] = (unsigned char)(n & 0xFF);
    zlib[pos++] = (unsigned char)((n >> 8) & 0xFF);
    zlib[pos++] = (unsigned char)((~n) & 0xFF);
    zlib[pos++] = (unsigned char)(((~n) >> 8) & 0xFF);
    memcpy(zlib + pos, raw + off, n);
    pos += n;
    off += n;
  }
  uint32_t adler = adler32_bytes(raw, raw_len);
  zlib[pos++] = (unsigned char)((adler >> 24) & 0xFF);
  zlib[pos++] = (unsigned char)((adler >> 16) & 0xFF);
  zlib[pos++] = (unsigned char)((adler >> 8) & 0xFF);
  zlib[pos++] = (unsigned char)(adler & 0xFF);

  FILE *f = fopen(path, "wb");
  if (!f) {
    free(zlib);
    free(raw);
    return false;
  }
  bool ok = true;
  static const unsigned char signature[8] = {0x89, 'P', 'N', 'G', 0x0D, 0x0A,
                                             0x1A, 0x0A};
  ok = ok && fwrite(signature, 1, 8, f) == 8;

  unsigned char ihdr[13];
  ihdr[0] = (unsigned char)((width >> 24) & 0xFF);
  ihdr[1] = (unsigned char)((width >> 16) & 0xFF);
  ihdr[2] = (unsigned char)((width >> 8) & 0xFF);
  ihdr[3] = (unsigned char)(width & 0xFF);
  ihdr[4] = (unsigned char)((height >> 24) & 0xFF);
  ihdr[5] = (unsigned char)((height >> 16) & 0xFF);
  ihdr[6] = (unsigned char)((height >> 8) & 0xFF);
  ihdr[7] = (unsigned char)(height & 0xFF);
  ihdr[8] = 8;  /* bit depth */
  ihdr[9] = 2;  /* colour type: truecolour RGB */
  ihdr[10] = 0; /* compression: deflate */
  ihdr[11] = 0; /* filter method: adaptive (all rows use None here) */
  ihdr[12] = 0; /* interlace: none */
  ok = ok && write_chunk(f, "IHDR", ihdr, sizeof(ihdr));
  ok = ok && write_chunk(f, "IDAT", zlib, pos);
  ok = ok && write_chunk(f, "IEND", NULL, 0);
  if (fclose(f) != 0) ok = false;

  free(zlib);
  free(raw);
  return ok;
}
