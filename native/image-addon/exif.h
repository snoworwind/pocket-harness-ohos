#ifndef HARMONY_IMAGE_EXIF_H
#define HARMONY_IMAGE_EXIF_H

#include <stdint.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

static inline uint16_t ph_read_u16(const uint8_t *p, int big_endian) {
  if (big_endian) {
    return (uint16_t)(((uint16_t)p[0] << 8) | p[1]);
  }
  return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static inline uint32_t ph_read_u32(const uint8_t *p, int big_endian) {
  if (big_endian) {
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
  }
  return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
         ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

/*
 * Parse TIFF header (starting at "II" or "MM") and return EXIF orientation 1..8,
 * or 0 if not present / malformed.
 */
static inline int ph_parse_tiff_orientation(const uint8_t *tiff, size_t len) {
  if (!tiff || len < 10) return 0;
  int big_endian = 0;
  if (tiff[0] == 'I' && tiff[1] == 'I') {
    big_endian = 0;
  } else if (tiff[0] == 'M' && tiff[1] == 'M') {
    big_endian = 1;
  } else {
    return 0;
  }
  if (ph_read_u16(tiff + 2, big_endian) != 42) return 0;
  uint32_t ifd0_offset = ph_read_u32(tiff + 4, big_endian);
  if (ifd0_offset < 8 || (size_t)ifd0_offset > len - 2) return 0;

  uint16_t entry_count = ph_read_u16(tiff + ifd0_offset, big_endian);
  size_t entries_start = (size_t)ifd0_offset + 2;
  size_t remaining = len - entries_start;
  for (uint16_t i = 0; i < entry_count; i++) {
    size_t rel = (size_t)i * 12;
    if (rel > remaining || remaining - rel < 12) break;
    size_t pos = entries_start + rel;
    uint16_t tag = ph_read_u16(tiff + pos, big_endian);
    if (tag == 0x0112) { /* Orientation */
      uint16_t type = ph_read_u16(tiff + pos + 2, big_endian);
      uint32_t count = ph_read_u32(tiff + pos + 4, big_endian);
      if (type == 3 && count == 1) { /* SHORT */
        uint16_t val = ph_read_u16(tiff + pos + 8, big_endian);
        if (val >= 1 && val <= 8) return (int)val;
      }
      return 0;
    }
  }
  return 0;
}

/*
 * Parse EXIF payload (either starting with "Exif\0\0" or raw TIFF "II"/"MM").
 */
static inline int ph_parse_exif_orientation(const uint8_t *data, size_t len) {
  if (!data || len < 8) return 0;
  if (len >= 14 && memcmp(data, "Exif\0\0", 6) == 0) {
    return ph_parse_tiff_orientation(data + 6, len - 6);
  }
  return ph_parse_tiff_orientation(data, len);
}

/*
 * Apply EXIF orientation (1..8) to a tightly packed 8-bit RGB/RGBA buffer.
 * Returns a newly malloc'd buffer (caller frees), or NULL on OOM/invalid args.
 * On orientation <= 1, still allocates a copy only if force_copy != 0, else
 * callers can skip calling this function for orientation <= 1.
 */
static inline uint8_t *ph_apply_orientation(
    const uint8_t *src, int w, int h, int channels, int orientation,
    int *out_w, int *out_h) {
  if (!src || w <= 0 || h <= 0 || (channels != 3 && channels != 4)) return NULL;
  if ((size_t)w > SIZE_MAX / (size_t)channels ||
      (size_t)h > SIZE_MAX / ((size_t)w * (size_t)channels)) {
    return NULL;
  }
  if (orientation < 2 || orientation > 8) {
    size_t total = (size_t)w * (size_t)h * (size_t)channels;
    uint8_t *dst = (uint8_t *)malloc(total);
    if (!dst) return NULL;
    memcpy(dst, src, total);
    *out_w = w;
    *out_h = h;
    return dst;
  }

  int dw = (orientation >= 5) ? h : w;
  int dh = (orientation >= 5) ? w : h;
  size_t total = (size_t)dw * (size_t)dh * (size_t)channels;
  uint8_t *dst = (uint8_t *)malloc(total);
  if (!dst) return NULL;

  for (int y = 0; y < h; y++) {
    const uint8_t *src_row = src + (size_t)y * (size_t)w * (size_t)channels;
    for (int x = 0; x < w; x++) {
      int dx = x;
      int dy = y;
      switch (orientation) {
        case 2: /* flip horizontal */
          dx = w - 1 - x;
          dy = y;
          break;
        case 3: /* rotate 180 */
          dx = w - 1 - x;
          dy = h - 1 - y;
          break;
        case 4: /* flip vertical */
          dx = x;
          dy = h - 1 - y;
          break;
        case 5: /* transpose */
          dx = y;
          dy = x;
          break;
        case 6: /* rotate 90 CW */
          dx = h - 1 - y;
          dy = x;
          break;
        case 7: /* transverse */
          dx = h - 1 - y;
          dy = w - 1 - x;
          break;
        case 8: /* rotate 270 CW (90 CCW) */
          dx = y;
          dy = w - 1 - x;
          break;
        default:
          break;
      }
      const uint8_t *sp = src_row + (size_t)x * (size_t)channels;
      uint8_t *dp = dst + ((size_t)dy * (size_t)dw + (size_t)dx) * (size_t)channels;
      dp[0] = sp[0];
      dp[1] = sp[1];
      dp[2] = sp[2];
      if (channels == 4) dp[3] = sp[3];
    }
  }

  *out_w = dw;
  *out_h = dh;
  return dst;
}

#endif /* HARMONY_IMAGE_EXIF_H */
