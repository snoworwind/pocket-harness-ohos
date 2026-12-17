#define NAPI_VERSION 9
#include <node_api.h>

#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* png.h includes setjmp.h internally; include it before setjmp-using headers. */
#include <png.h>
#include <jpeglib.h>
#include <jerror.h>
#include <webp/decode.h>
#include <webp/demux.h>
#include <webp/encode.h>

#define STB_IMAGE_IMPLEMENTATION
#define STBI_ONLY_GIF
#define STBI_NO_STDIO
#include "stb_image.h"

#define STB_IMAGE_RESIZE_IMPLEMENTATION
#include "stb_image_resize2.h"

#include "exif.h"

#define PH_MAX_IMAGE_PIXELS 100000000ULL
#define PH_MAX_GIF_FRAMES 1024
#define PH_MAX_GIF_TOTAL_PIXELS 100000000ULL
#define PH_MAX_WEBP_FRAMES 1024
#define PH_MAX_WEBP_TOTAL_PIXELS 100000000ULL

/* ── Error codes matching @deepseek-ai/dsh-attachment-local ─────────────────── */
typedef enum {
  PH_OK = 0,
  PH_ERR_INVALID_IMAGE = 1,
  PH_ERR_TOO_MANY_PIXELS = 2,
  PH_ERR_DIMENSION_TOO_LARGE = 3,
  PH_ERR_FAILED = 4
} ph_status_t;

typedef struct {
  char media_type[16];
  uint32_t width;
  uint32_t height;
  int animated;
  int carries_metadata;
  char depth[16];
  char space[16];
  int has_alpha;
  int orientation; /* 0 if absent, else 1..8 */
} ph_image_info_t;

static ph_status_t make_error(ph_status_t st, char *err_buf, size_t err_cap, const char *msg) {
  if (err_buf && err_cap > 0) {
    snprintf(err_buf, err_cap, "%s", msg ? msg : "Image operation failed.");
  }
  return st;
}

static const char *status_to_code(ph_status_t st) {
  switch (st) {
    case PH_ERR_TOO_MANY_PIXELS:
      return "IMAGE_TOO_MANY_PIXELS";
    case PH_ERR_DIMENSION_TOO_LARGE:
      return "IMAGE_DIMENSION_TOO_LARGE";
    case PH_ERR_FAILED:
      return "ATTACHMENT_WRITE_FAILED";
    case PH_ERR_INVALID_IMAGE:
    default:
      return "INVALID_IMAGE";
  }
}

/* ── Format detection ─────────────────────────────────────────────────────── */
typedef enum {
  PH_FMT_UNKNOWN = 0,
  PH_FMT_PNG,
  PH_FMT_JPEG,
  PH_FMT_WEBP,
  PH_FMT_GIF
} ph_format_t;

static ph_format_t detect_format(const uint8_t *data, size_t len) {
  static const uint8_t png_sig[8] = {137, 80, 78, 71, 13, 10, 26, 10};
  if (!data || len < 4) return PH_FMT_UNKNOWN;
  if (len >= 8 && memcmp(data, png_sig, 8) == 0) return PH_FMT_PNG;
  if (data[0] == 0xff && data[1] == 0xd8) return PH_FMT_JPEG;
  if (len >= 12 && memcmp(data, "RIFF", 4) == 0 && memcmp(data + 8, "WEBP", 4) == 0) {
    return PH_FMT_WEBP;
  }
  if (len >= 6 && (memcmp(data, "GIF87a", 6) == 0 || memcmp(data, "GIF89a", 6) == 0)) {
    return PH_FMT_GIF;
  }
  return PH_FMT_UNKNOWN;
}

static uint32_t read_u32_be(const uint8_t *p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
         ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static uint16_t read_u16_le(const uint8_t *p) {
  return (uint16_t)((uint16_t)p[0] | ((uint16_t)p[1] << 8));
}

static uint16_t read_u16_be(const uint8_t *p) {
  return (uint16_t)(((uint16_t)p[0] << 8) | p[1]);
}

/* ── PNG probe & decode ───────────────────────────────────────────────────── */
static ph_status_t probe_png(const uint8_t *data, size_t len, ph_image_info_t *info,
                             char *err_buf, size_t err_cap) {
  if (len < 33) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Truncated PNG header.");
  }
  if (read_u32_be(data + 8) != 13 || memcmp(data + 12, "IHDR", 4) != 0) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Missing PNG IHDR.");
  }
  uint32_t width = read_u32_be(data + 16);
  uint32_t height = read_u32_be(data + 20);
  if (width == 0 || height == 0) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Invalid PNG dimensions.");
  }
  uint8_t bit_depth = data[24];
  uint8_t colour_type = data[25];

  int has_alpha = (colour_type == 4 || colour_type == 6);
  int is_gray = (colour_type == 0 || colour_type == 4);
  int carries_metadata = 0;
  int animated = 0;
  int orientation = 0;

  size_t at = 8;
  while (at + 12 <= len) {
    uint32_t chunk_len = read_u32_be(data + at);
    const uint8_t *type = data + at + 4;
    if (chunk_len > len - at - 12) {
      return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Truncated PNG chunk.");
    }
    if (memcmp(type, "IEND", 4) == 0) break;
    if (memcmp(type, "eXIf", 4) == 0) {
      carries_metadata = 1;
      if (orientation == 0 && chunk_len >= 8) {
        orientation = ph_parse_exif_orientation(data + at + 8, chunk_len);
      }
    } else if (memcmp(type, "iCCP", 4) == 0 || memcmp(type, "tEXt", 4) == 0 ||
               memcmp(type, "zTXt", 4) == 0 || memcmp(type, "iTXt", 4) == 0) {
      carries_metadata = 1;
    } else if (memcmp(type, "tRNS", 4) == 0) {
      has_alpha = 1;
    } else if (memcmp(type, "acTL", 4) == 0) {
      animated = 1;
    }
    at += 12 + (size_t)chunk_len;
  }

  snprintf(info->media_type, sizeof(info->media_type), "image/png");
  info->orientation = orientation;
  if (orientation >= 5 && orientation <= 8) {
    info->width = height;
    info->height = width;
  } else {
    info->width = width;
    info->height = height;
  }
  info->animated = animated;
  info->carries_metadata = carries_metadata;
  snprintf(info->depth, sizeof(info->depth), "%s", bit_depth == 16 ? "ushort" : "uchar");
  snprintf(info->space, sizeof(info->space), "%s", is_gray ? "b-w" : "srgb");
  info->has_alpha = has_alpha;
  return PH_OK;
}

typedef struct {
  const uint8_t *data;
  size_t len;
  size_t pos;
} png_mem_reader_t;

static void png_read_from_mem(png_structp png_ptr, png_bytep out, png_size_t count) {
  png_mem_reader_t *r = (png_mem_reader_t *)png_get_io_ptr(png_ptr);
  if (!r || count > r->len - r->pos) {
    png_error(png_ptr, "Unexpected EOF in PNG stream.");
    return;
  }
  memcpy(out, r->data + r->pos, count);
  r->pos += count;
}

static void png_silent_error(png_structp png_ptr, png_const_charp msg) {
  (void)msg;
  png_longjmp(png_ptr, 1);
}

static void png_silent_warning(png_structp png_ptr, png_const_charp msg) {
  (void)png_ptr;
  (void)msg;
}

static ph_status_t decode_png_rgba_or_rgb(
    const uint8_t *data, size_t len, int want_alpha, int verify_only,
    uint8_t **out_pixels, int *out_w, int *out_h, char *err_buf, size_t err_cap) {
  png_structp png = png_create_read_struct(PNG_LIBPNG_VER_STRING, NULL, png_silent_error, png_silent_warning);
  if (!png) return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "png_create_read_struct failed.");
  png_infop info = png_create_info_struct(png);
  if (!info) {
    png_destroy_read_struct(&png, NULL, NULL);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "png_create_info_struct failed.");
  }

  uint8_t * volatile pixels = NULL;
  png_bytep * volatile rows = NULL;
  if (setjmp(png_jmpbuf(png))) {
    free(rows);
    free(pixels);
    png_destroy_read_struct(&png, &info, NULL);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Malformed or truncated PNG data.");
  }

  png_mem_reader_t reader = {data, len, 8};
  png_set_sig_bytes(png, 8);
  png_set_read_fn(png, &reader, png_read_from_mem);

  png_read_info(png, info);

  png_uint_32 w = 0, h = 0;
  int bit_depth = 0, color_type = 0;
  png_get_IHDR(png, info, &w, &h, &bit_depth, &color_type, NULL, NULL, NULL);
  if (w == 0 || h == 0) {
    png_error(png, "Invalid PNG dimensions.");
  }

  if (bit_depth == 16) png_set_strip_16(png);
  if (color_type == PNG_COLOR_TYPE_PALETTE) png_set_palette_to_rgb(png);
  if (color_type == PNG_COLOR_TYPE_GRAY && bit_depth < 8) png_set_expand_gray_1_2_4_to_8(png);
  if (png_get_valid(png, info, PNG_INFO_tRNS)) png_set_tRNS_to_alpha(png);
  if (color_type == PNG_COLOR_TYPE_GRAY || color_type == PNG_COLOR_TYPE_GRAY_ALPHA) {
    png_set_gray_to_rgb(png);
  }

  int target_channels = want_alpha ? 4 : 3;
  int has_tRNS = png_get_valid(png, info, PNG_INFO_tRNS) != 0;
  if (want_alpha) {
    if (!(color_type & PNG_COLOR_MASK_ALPHA) && !has_tRNS) {
      png_set_filler(png, 0xff, PNG_FILLER_AFTER);
    }
  } else {
    if ((color_type & PNG_COLOR_MASK_ALPHA) || has_tRNS) {
      png_set_strip_alpha(png);
    }
  }
  png_set_interlace_handling(png);

  png_read_update_info(png, info);
  png_size_t rowbytes = png_get_rowbytes(png, info);
  if (rowbytes == 0 ||
      (uint64_t)w * (uint64_t)target_channels != (uint64_t)rowbytes ||
      (uint64_t)w * (uint64_t)h > PH_MAX_IMAGE_PIXELS ||
      (uint64_t)h > SIZE_MAX / (uint64_t)rowbytes) {
    png_error(png, "PNG dimensions or allocation out of bounds.");
  }
  pixels = (uint8_t *)malloc((size_t)h * rowbytes);
  rows = (png_bytep *)malloc((size_t)h * sizeof(png_bytep));
  if (!pixels || !rows) {
    png_error(png, "Out of memory decoding PNG.");
  }
  for (png_uint_32 y = 0; y < h; y++) {
    rows[y] = pixels + (size_t)y * rowbytes;
  }

  png_read_image(png, rows);
  png_read_end(png, info);

  free(rows);
  png_destroy_read_struct(&png, &info, NULL);

  if (verify_only) {
    free(pixels);
    return PH_OK;
  }
  *out_pixels = pixels;
  *out_w = (int)w;
  *out_h = (int)h;
  return PH_OK;
}

/* ── JPEG probe & decode ──────────────────────────────────────────────────── */
typedef struct {
  struct jpeg_error_mgr pub;
  jmp_buf jmp;
  int fatal_warning;
} ph_jpeg_err_t;

static void ph_jpeg_error_exit(j_common_ptr cinfo) {
  ph_jpeg_err_t *err = (ph_jpeg_err_t *)cinfo->err;
  longjmp(err->jmp, 1);
}

static void ph_jpeg_emit_message(j_common_ptr cinfo, int msg_level) {
  ph_jpeg_err_t *err = (ph_jpeg_err_t *)cinfo->err;
  if (msg_level < 0) {
    int code = cinfo->err->msg_code;
    if (code == JWRN_JPEG_EOF || code == JWRN_HIT_MARKER ||
        code == JWRN_HUFF_BAD_CODE || code == JWRN_MUST_RESYNC ||
        code == JWRN_BOGUS_PROGRESSION || code == JWRN_ADOBE_XFORM) {
      err->fatal_warning = 1;
    }
  }
}

static void scan_jpeg_markers(const uint8_t *data, size_t len,
                              int *carries_metadata, int *orientation) {
  *carries_metadata = 0;
  *orientation = 0;
  if (!data || len < 4 || data[0] != 0xff || data[1] != 0xd8) return;
  size_t at = 2;
  while (at + 1 < len) {
    if (data[at] != 0xff) {
      at++;
      continue;
    }
    uint8_t marker = data[at + 1];
    if (marker == 0xff) {
      at++;
      continue;
    }
    at += 2;
    if (marker == 0xd8 || marker == 0x01 || (marker >= 0xd0 && marker <= 0xd7)) continue;
    if (marker == 0xd9 || marker == 0xda) break; /* EOI / SOS */
    if (at + 2 > len) break;
    uint16_t seg_len = read_u16_be(data + at);
    if (seg_len < 2 || at + seg_len > len) break;

    if (marker == 0xe1) { /* APP1: EXIF or XMP */
      *carries_metadata = 1;
      if (*orientation == 0 && seg_len > 2) {
        int ori = ph_parse_exif_orientation(data + at + 2, (size_t)seg_len - 2);
        if (ori > 0) *orientation = ori;
      }
    } else if ((marker >= 0xe2 && marker <= 0xef && marker != 0xee) || marker == 0xfe) {
      /* APP2..APP13, APP15, COM (ignore APP0 JFIF & APP14 Adobe transform) */
      *carries_metadata = 1;
    }
    at += seg_len;
  }
}

static ph_status_t probe_jpeg(const uint8_t *data, size_t len, ph_image_info_t *info,
                              char *err_buf, size_t err_cap) {
  volatile int carries_metadata = 0;
  volatile int orientation = 0;
  int cm = 0, ori = 0;
  scan_jpeg_markers(data, len, &cm, &ori);
  carries_metadata = cm;
  orientation = ori;

  struct jpeg_decompress_struct cinfo;
  ph_jpeg_err_t jerr;
  memset(&cinfo, 0, sizeof(cinfo));
  memset(&jerr, 0, sizeof(jerr));
  cinfo.err = jpeg_std_error(&jerr.pub);
  jerr.pub.error_exit = ph_jpeg_error_exit;
  jerr.pub.emit_message = ph_jpeg_emit_message;

  if (setjmp(jerr.jmp)) {
    jpeg_destroy_decompress(&cinfo);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Malformed JPEG header.");
  }

  jpeg_create_decompress(&cinfo);
  jpeg_mem_src(&cinfo, data, (unsigned long)len);
  if (jpeg_read_header(&cinfo, TRUE) != JPEG_HEADER_OK ||
      cinfo.image_width == 0 || cinfo.image_height == 0) {
    jpeg_destroy_decompress(&cinfo);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Invalid JPEG header.");
  }

  uint32_t w = (uint32_t)cinfo.image_width;
  uint32_t h = (uint32_t)cinfo.image_height;
  int prec = cinfo.data_precision;
  J_COLOR_SPACE cs = cinfo.jpeg_color_space;
  jpeg_destroy_decompress(&cinfo);

  snprintf(info->media_type, sizeof(info->media_type), "image/jpeg");
  info->orientation = orientation;
  if (orientation >= 5 && orientation <= 8) {
    info->width = h;
    info->height = w;
  } else {
    info->width = w;
    info->height = h;
  }
  info->animated = 0;
  info->carries_metadata = carries_metadata;
  snprintf(info->depth, sizeof(info->depth), "%s", prec > 8 ? "ushort" : "uchar");
  if (cs == JCS_GRAYSCALE) {
    snprintf(info->space, sizeof(info->space), "b-w");
  } else if (cs == JCS_CMYK || cs == JCS_YCCK) {
    snprintf(info->space, sizeof(info->space), "cmyk");
  } else {
    snprintf(info->space, sizeof(info->space), "srgb");
  }
  info->has_alpha = 0;
  return PH_OK;
}

static ph_status_t decode_jpeg_rgb_or_rgba(
    const uint8_t *data, size_t len, int want_alpha, int verify_only,
    uint8_t **out_pixels, int *out_w, int *out_h, char *err_buf, size_t err_cap) {
  struct jpeg_decompress_struct cinfo;
  ph_jpeg_err_t jerr;
  memset(&cinfo, 0, sizeof(cinfo));
  memset(&jerr, 0, sizeof(jerr));
  cinfo.err = jpeg_std_error(&jerr.pub);
  jerr.pub.error_exit = ph_jpeg_error_exit;
  jerr.pub.emit_message = ph_jpeg_emit_message;

  uint8_t * volatile pixels = NULL;
  uint8_t * volatile scanline = NULL;
  if (setjmp(jerr.jmp)) {
    free(scanline);
    free(pixels);
    jpeg_destroy_decompress(&cinfo);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Malformed or truncated JPEG data.");
  }

  jpeg_create_decompress(&cinfo);
  jpeg_mem_src(&cinfo, data, (unsigned long)len);
  if (jpeg_read_header(&cinfo, TRUE) != JPEG_HEADER_OK) {
    jpeg_destroy_decompress(&cinfo);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Invalid JPEG header.");
  }

  int is_cmyk = (cinfo.jpeg_color_space == JCS_CMYK || cinfo.jpeg_color_space == JCS_YCCK);
  cinfo.out_color_space = is_cmyk ? JCS_CMYK : JCS_RGB;
  jpeg_start_decompress(&cinfo);

  int w = (int)cinfo.output_width;
  int h = (int)cinfo.output_height;
  int out_comp = cinfo.output_components;
  if (w <= 0 || h <= 0 || (uint64_t)w * (uint64_t)h > 100000000ULL) {
    jpeg_destroy_decompress(&cinfo);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "JPEG dimensions out of bounds.");
  }

  int target_channels = want_alpha ? 4 : 3;
  size_t row_bytes = (size_t)w * (size_t)out_comp;
  scanline = (uint8_t *)malloc(row_bytes);
  if (!scanline) {
    jpeg_destroy_decompress(&cinfo);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Out of memory decoding JPEG.");
  }
  if (!verify_only) {
    pixels = (uint8_t *)malloc((size_t)w * (size_t)h * (size_t)target_channels);
    if (!pixels) {
      free(scanline);
      jpeg_destroy_decompress(&cinfo);
      return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Out of memory decoding JPEG.");
    }
  }

  while ((int)cinfo.output_scanline < h) {
    int y = (int)cinfo.output_scanline;
    JSAMPROW row_ptr = scanline;
    jpeg_read_scanlines(&cinfo, &row_ptr, 1);
    if (jerr.fatal_warning) {
      free(scanline);
      free(pixels);
      jpeg_destroy_decompress(&cinfo);
      return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Corrupt JPEG scanline.");
    }
    if (!verify_only) {
      uint8_t *dst = pixels + (size_t)y * (size_t)w * (size_t)target_channels;
      if (is_cmyk) {
        for (int x = 0; x < w; x++) {
          uint32_t c = scanline[x * 4 + 0];
          uint32_t m = scanline[x * 4 + 1];
          uint32_t yy = scanline[x * 4 + 2];
          uint32_t k = scanline[x * 4 + 3];
          dst[x * target_channels + 0] = (uint8_t)((c * k) / 255U);
          dst[x * target_channels + 1] = (uint8_t)((m * k) / 255U);
          dst[x * target_channels + 2] = (uint8_t)((yy * k) / 255U);
          if (target_channels == 4) dst[x * 4 + 3] = 255;
        }
      } else if (target_channels == 3) {
        memcpy(dst, scanline, (size_t)w * 3);
      } else {
        for (int x = 0; x < w; x++) {
          dst[x * 4 + 0] = scanline[x * 3 + 0];
          dst[x * 4 + 1] = scanline[x * 3 + 1];
          dst[x * 4 + 2] = scanline[x * 3 + 2];
          dst[x * 4 + 3] = 255;
        }
      }
    }
  }

  jpeg_finish_decompress(&cinfo);
  int bad = jerr.fatal_warning;
  jpeg_destroy_decompress(&cinfo);
  free(scanline);

  if (bad) {
    free(pixels);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Truncated or corrupt JPEG stream.");
  }

  if (verify_only) return PH_OK;
  *out_pixels = pixels;
  *out_w = w;
  *out_h = h;
  return PH_OK;
}

/* ── WebP probe & decode ──────────────────────────────────────────────────── */
static ph_status_t probe_webp(const uint8_t *data, size_t len, ph_image_info_t *info,
                              char *err_buf, size_t err_cap) {
  WebPData wdata = {data, len};
  WebPDemuxer *demux = WebPDemux(&wdata);
  if (!demux) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Malformed WebP container.");
  }
  uint32_t w = WebPDemuxGetI(demux, WEBP_FF_CANVAS_WIDTH);
  uint32_t h = WebPDemuxGetI(demux, WEBP_FF_CANVAS_HEIGHT);
  uint32_t frames = WebPDemuxGetI(demux, WEBP_FF_FRAME_COUNT);
  uint32_t flags = WebPDemuxGetI(demux, WEBP_FF_FORMAT_FLAGS);

  int orientation = 0;
  if (flags & EXIF_FLAG) {
    WebPChunkIterator iter;
    if (WebPDemuxGetChunk(demux, "EXIF", 1, &iter)) {
      orientation = ph_parse_exif_orientation(iter.chunk.bytes, iter.chunk.size);
      WebPDemuxReleaseChunkIterator(&iter);
    }
  }
  WebPDemuxDelete(demux);

  if (w == 0 || h == 0) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Invalid WebP dimensions.");
  }

  snprintf(info->media_type, sizeof(info->media_type), "image/webp");
  info->orientation = orientation;
  if (orientation >= 5 && orientation <= 8) {
    info->width = h;
    info->height = w;
  } else {
    info->width = w;
    info->height = h;
  }
  info->animated = (frames > 1) ? 1 : 0;
  info->carries_metadata = (flags & (ICCP_FLAG | EXIF_FLAG | XMP_FLAG)) ? 1 : 0;
  snprintf(info->depth, sizeof(info->depth), "uchar");
  snprintf(info->space, sizeof(info->space), "srgb");
  info->has_alpha = (flags & ALPHA_FLAG) ? 1 : 0;
  return PH_OK;
}

static ph_status_t decode_webp_rgb_or_rgba(
    const uint8_t *data, size_t len, int want_alpha, int verify_only,
    uint8_t **out_pixels, int *out_w, int *out_h, char *err_buf, size_t err_cap) {
  WebPData wdata = {data, len};
  WebPAnimDecoderOptions opt;
  WebPAnimDecoderOptionsInit(&opt);
  opt.color_mode = MODE_RGBA;
  WebPAnimDecoder *dec = WebPAnimDecoderNew(&wdata, &opt);
  if (!dec) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Failed to initialize WebP decoder.");
  }

  WebPAnimInfo ainfo;
  if (!WebPAnimDecoderGetInfo(dec, &ainfo) || ainfo.canvas_width == 0 || ainfo.canvas_height == 0) {
    WebPAnimDecoderDelete(dec);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Invalid WebP stream.");
  }

  int w = (int)ainfo.canvas_width;
  int h = (int)ainfo.canvas_height;
  if ((uint64_t)w * (uint64_t)h > 100000000ULL) {
    WebPAnimDecoderDelete(dec);
    return make_error(PH_ERR_TOO_MANY_PIXELS, err_buf, err_cap, "WebP dimensions out of bounds.");
  }
  uint8_t *frame_buf = NULL;
  int timestamp = 0;

  if (!WebPAnimDecoderGetNext(dec, &frame_buf, &timestamp) || !frame_buf) {
    WebPAnimDecoderDelete(dec);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Truncated or corrupt WebP frame.");
  }

  uint8_t *pixels = NULL;
  if (!verify_only) {
    int ch = want_alpha ? 4 : 3;
    pixels = (uint8_t *)malloc((size_t)w * (size_t)h * (size_t)ch);
    if (!pixels) {
      WebPAnimDecoderDelete(dec);
      return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Out of memory decoding WebP.");
    }
    if (want_alpha) {
      memcpy(pixels, frame_buf, (size_t)w * (size_t)h * 4);
    } else {
      size_t count = (size_t)w * (size_t)h;
      for (size_t i = 0; i < count; i++) {
        pixels[i * 3 + 0] = frame_buf[i * 4 + 0];
        pixels[i * 3 + 1] = frame_buf[i * 4 + 1];
        pixels[i * 3 + 2] = frame_buf[i * 4 + 2];
      }
    }
  } else {
    uint32_t frame_count = 1;
    uint64_t frame_pixels = (uint64_t)w * (uint64_t)h;
    uint64_t total_pixels = frame_pixels;
    while (WebPAnimDecoderHasMoreFrames(dec)) {
      if (frame_count >= PH_MAX_WEBP_FRAMES) {
        WebPAnimDecoderDelete(dec);
        return make_error(PH_ERR_TOO_MANY_PIXELS, err_buf, err_cap, "WebP animation exceeds frame limit.");
      }
      if (frame_pixels > PH_MAX_WEBP_TOTAL_PIXELS - total_pixels) {
        WebPAnimDecoderDelete(dec);
        return make_error(PH_ERR_TOO_MANY_PIXELS, err_buf, err_cap, "WebP animation exceeds total decoded pixel limit.");
      }
      if (!WebPAnimDecoderGetNext(dec, &frame_buf, &timestamp)) {
        WebPAnimDecoderDelete(dec);
        return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Corrupt WebP animation frame.");
      }
      frame_count++;
      total_pixels += frame_pixels;
    }
  }

  WebPAnimDecoderDelete(dec);
  if (!verify_only) {
    *out_pixels = pixels;
    *out_w = w;
    *out_h = h;
  }
  return PH_OK;
}

/* ── GIF probe & decode ───────────────────────────────────────────────────── */
static int skip_gif_subblocks(const uint8_t *data, size_t len, size_t *pos) {
  while (*pos < len) {
    uint8_t sz = data[(*pos)++];
    if (sz == 0) return 1;
    if (*pos + sz > len) return 0;
    *pos += sz;
  }
  return 0;
}

static ph_status_t probe_gif(const uint8_t *data, size_t len, ph_image_info_t *info,
                             char *err_buf, size_t err_cap) {
  if (len < 13) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Truncated GIF header.");
  }
  uint32_t w = read_u16_le(data + 6);
  uint32_t h = read_u16_le(data + 8);
  if (w == 0 || h == 0) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Invalid GIF dimensions.");
  }
  uint8_t packed = data[10];
  size_t pos = 13;
  if (packed & 0x80) {
    size_t gct_bytes = (size_t)3 * ((size_t)1 << ((packed & 0x07) + 1));
    if (pos + gct_bytes > len) {
      return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Truncated GIF global color table.");
    }
    pos += gct_bytes;
  }

  int frames = 0;
  int has_alpha = 0;
  int carries_metadata = 0;
  while (pos < len) {
    uint8_t intro = data[pos++];
    if (intro == 0x3b) { /* Trailer */
      break;
    } else if (intro == 0x21) { /* Extension */
      if (pos >= len) break;
      uint8_t label = data[pos++];
      if (label == 0xf9) { /* Graphic Control Extension */
        if (pos + 1 <= len && data[pos] >= 4 && pos + 5 <= len) {
          if (data[pos + 1] & 0x01) has_alpha = 1;
        }
      } else if (label == 0xfe) {
        carries_metadata = 1;
      } else if (label == 0xff) {
        if (pos + 12 <= len && data[pos] == 11 && memcmp(data + pos + 1, "XMP DataXMP", 11) == 0) {
          carries_metadata = 1;
        }
      }
      if (!skip_gif_subblocks(data, len, &pos)) break;
    } else if (intro == 0x2c) { /* Image Descriptor */
      if (pos + 9 > len) break;
      frames++;
      uint8_t lpacked = data[pos + 8];
      pos += 9;
      if (lpacked & 0x80) {
        size_t lct_bytes = (size_t)3 * ((size_t)1 << ((lpacked & 0x07) + 1));
        if (pos + lct_bytes > len) break;
        pos += lct_bytes;
      }
      if (pos >= len) break;
      pos++; /* LZW minimum code size */
      if (!skip_gif_subblocks(data, len, &pos)) break;
    } else {
      break;
    }
  }

  if (frames == 0) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "GIF contains no image frames.");
  }

  snprintf(info->media_type, sizeof(info->media_type), "image/gif");
  info->orientation = 0;
  info->width = w;
  info->height = h;
  info->animated = (frames > 1) ? 1 : 0;
  info->carries_metadata = carries_metadata;
  snprintf(info->depth, sizeof(info->depth), "uchar");
  snprintf(info->space, sizeof(info->space), "srgb");
  info->has_alpha = has_alpha;
  return PH_OK;
}

static int count_gif_frames(const uint8_t *data, size_t len, int max_frames, int *out_frames) {
  if (len < 13) return 0;
  uint8_t packed = data[10];
  size_t pos = 13;
  if (packed & 0x80) {
    size_t gct_bytes = (size_t)3 * ((size_t)1 << ((packed & 0x07) + 1));
    if (pos + gct_bytes > len) return 0;
    pos += gct_bytes;
  }
  int frames = 0;
  while (pos < len) {
    uint8_t intro = data[pos++];
    if (intro == 0x3b) {
      break;
    } else if (intro == 0x21) {
      if (pos >= len) break;
      pos++;
      if (!skip_gif_subblocks(data, len, &pos)) break;
    } else if (intro == 0x2c) {
      if (pos + 9 > len) break;
      frames++;
      if (frames > max_frames) {
        *out_frames = frames;
        return 1;
      }
      uint8_t lpacked = data[pos + 8];
      pos += 9;
      if (lpacked & 0x80) {
        size_t lct_bytes = (size_t)3 * ((size_t)1 << ((lpacked & 0x07) + 1));
        if (pos + lct_bytes > len) break;
        pos += lct_bytes;
      }
      if (pos >= len) break;
      pos++;
      if (!skip_gif_subblocks(data, len, &pos)) break;
    } else {
      break;
    }
  }
  *out_frames = frames;
  return 1;
}

static ph_status_t decode_gif_rgb_or_rgba(
    const uint8_t *data, size_t len, int want_alpha, int verify_only,
    uint8_t **out_pixels, int *out_w, int *out_h, char *err_buf, size_t err_cap) {
  if (len < 13 || len > (size_t)INT_MAX) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "GIF input invalid or too large.");
  }
  uint32_t hdr_w = read_u16_le(data + 6);
  uint32_t hdr_h = read_u16_le(data + 8);
  if (hdr_w == 0 || hdr_h == 0) {
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Invalid GIF dimensions.");
  }
  uint64_t frame_pixels = (uint64_t)hdr_w * (uint64_t)hdr_h;
  if (frame_pixels > PH_MAX_IMAGE_PIXELS) {
    return make_error(PH_ERR_TOO_MANY_PIXELS, err_buf, err_cap, "GIF dimensions exceed safety limit.");
  }

  int *delays = NULL;
  int w = 0, h = 0, frames = 0, comp = 0;
  int req_comp = want_alpha ? 4 : 3;
  if (verify_only) {
    int scanned_frames = 0;
    if (!count_gif_frames(data, len, PH_MAX_GIF_FRAMES, &scanned_frames) || scanned_frames <= 0) {
      return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Malformed or empty GIF data.");
    }
    if (scanned_frames > PH_MAX_GIF_FRAMES ||
        (uint64_t)scanned_frames > PH_MAX_GIF_TOTAL_PIXELS / frame_pixels) {
      return make_error(PH_ERR_TOO_MANY_PIXELS, err_buf, err_cap,
                        "GIF frame count or total decoded pixels exceed safety limit.");
    }
    stbi_uc *all = stbi_load_gif_from_memory(data, (int)len, &delays, &w, &h, &frames, &comp, 4);
    free(delays);
    if (!all || w <= 0 || h <= 0 || frames <= 0) {
      stbi_image_free(all);
      return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Malformed or truncated GIF data.");
    }
    stbi_image_free(all);
    return PH_OK;
  }

  stbi_uc *first = stbi_load_from_memory(data, (int)len, &w, &h, &comp, req_comp);
  if (!first || w <= 0 || h <= 0) {
    stbi_image_free(first);
    return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Malformed or truncated GIF data.");
  }
  *out_pixels = (uint8_t *)first;
  *out_w = w;
  *out_h = h;
  return PH_OK;
}

/* ── Unified probe / decode / encode ──────────────────────────────────────── */
static ph_status_t probe_any(const uint8_t *data, size_t len, ph_image_info_t *info,
                             char *err_buf, size_t err_cap) {
  memset(info, 0, sizeof(*info));
  ph_format_t fmt = detect_format(data, len);
  switch (fmt) {
    case PH_FMT_PNG:  return probe_png(data, len, info, err_buf, err_cap);
    case PH_FMT_JPEG: return probe_jpeg(data, len, info, err_buf, err_cap);
    case PH_FMT_WEBP: return probe_webp(data, len, info, err_buf, err_cap);
    case PH_FMT_GIF:  return probe_gif(data, len, info, err_buf, err_cap);
    default:
      return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Unsupported or malformed image data.");
  }
}

static ph_status_t decode_any(const uint8_t *data, size_t len, ph_format_t fmt,
                              int want_alpha, int verify_only,
                              uint8_t **out_pixels, int *out_w, int *out_h,
                              char *err_buf, size_t err_cap) {
  switch (fmt) {
    case PH_FMT_PNG:
      return decode_png_rgba_or_rgb(data, len, want_alpha, verify_only, out_pixels, out_w, out_h, err_buf, err_cap);
    case PH_FMT_JPEG:
      return decode_jpeg_rgb_or_rgba(data, len, want_alpha, verify_only, out_pixels, out_w, out_h, err_buf, err_cap);
    case PH_FMT_WEBP:
      return decode_webp_rgb_or_rgba(data, len, want_alpha, verify_only, out_pixels, out_w, out_h, err_buf, err_cap);
    case PH_FMT_GIF:
      return decode_gif_rgb_or_rgba(data, len, want_alpha, verify_only, out_pixels, out_w, out_h, err_buf, err_cap);
    default:
      return make_error(PH_ERR_INVALID_IMAGE, err_buf, err_cap, "Unsupported or malformed image data.");
  }
}

typedef struct {
  unsigned char *mem;
  unsigned long mem_size;
} ph_jpeg_mem_out_t;

static int encode_jpeg_rgb(const uint8_t *rgb, int w, int h, int quality,
                           uint8_t **out_buf, size_t *out_len) {
  struct jpeg_compress_struct cinfo;
  ph_jpeg_err_t jerr;
  memset(&cinfo, 0, sizeof(cinfo));
  memset(&jerr, 0, sizeof(jerr));
  cinfo.err = jpeg_std_error(&jerr.pub);
  jerr.pub.error_exit = ph_jpeg_error_exit;

  ph_jpeg_mem_out_t *dest = (ph_jpeg_mem_out_t *)calloc(1, sizeof(ph_jpeg_mem_out_t));
  if (!dest) return 0;

  if (setjmp(jerr.jmp)) {
    free(dest->mem);
    free(dest);
    jpeg_destroy_compress(&cinfo);
    return 0;
  }

  jpeg_create_compress(&cinfo);
  jpeg_mem_dest(&cinfo, &dest->mem, &dest->mem_size);
  cinfo.image_width = (JDIMENSION)w;
  cinfo.image_height = (JDIMENSION)h;
  cinfo.input_components = 3;
  cinfo.in_color_space = JCS_RGB;
  jpeg_set_defaults(&cinfo);
  jpeg_set_quality(&cinfo, quality, TRUE);
  jpeg_start_compress(&cinfo, TRUE);

  while ((int)cinfo.next_scanline < h) {
    JSAMPROW row = (JSAMPROW)(rgb + (size_t)cinfo.next_scanline * (size_t)w * 3);
    jpeg_write_scanlines(&cinfo, &row, 1);
  }

  jpeg_finish_compress(&cinfo);
  jpeg_destroy_compress(&cinfo);

  *out_buf = (uint8_t *)dest->mem;
  *out_len = (size_t)dest->mem_size;
  free(dest);
  return 1;
}

static int encode_webp_rgba(const uint8_t *rgba, int w, int h, int quality,
                            uint8_t **out_buf, size_t *out_len) {
  WebPConfig config;
  if (!WebPConfigPreset(&config, WEBP_PRESET_DEFAULT, (float)quality)) return 0;
  config.method = 0; /* aligns with sharp.webp({ quality, effort: 0 }) */
  if (!WebPValidateConfig(&config)) return 0;

  WebPPicture pic;
  if (!WebPPictureInit(&pic)) return 0;
  pic.width = w;
  pic.height = h;
  pic.use_argb = 1;

  WebPMemoryWriter writer;
  WebPMemoryWriterInit(&writer);
  pic.writer = WebPMemoryWrite;
  pic.custom_ptr = &writer;

  if (!WebPPictureImportRGBA(&pic, rgba, w * 4)) {
    WebPMemoryWriterClear(&writer);
    WebPPictureFree(&pic);
    return 0;
  }

  int ok = WebPEncode(&config, &pic);
  WebPPictureFree(&pic);
  if (!ok) {
    WebPMemoryWriterClear(&writer);
    return 0;
  }

  /* Copy out so caller can uniformly free() encoded buffers. */
  uint8_t *copy = (uint8_t *)malloc(writer.size);
  if (!copy) {
    WebPMemoryWriterClear(&writer);
    return 0;
  }
  memcpy(copy, writer.mem, writer.size);
  *out_len = writer.size;
  *out_buf = copy;
  WebPMemoryWriterClear(&writer);
  return 1;
}

/* ── JS conversion helpers ────────────────────────────────────────────────── */
static napi_value build_info_object(napi_env env, const ph_image_info_t *info) {
  napi_value obj, v;
  napi_create_object(env, &obj);

  napi_create_string_utf8(env, info->media_type, NAPI_AUTO_LENGTH, &v);
  napi_set_named_property(env, obj, "mediaType", v);

  napi_create_uint32(env, info->width, &v);
  napi_set_named_property(env, obj, "width", v);

  napi_create_uint32(env, info->height, &v);
  napi_set_named_property(env, obj, "height", v);

  napi_get_boolean(env, info->animated != 0, &v);
  napi_set_named_property(env, obj, "animated", v);

  napi_get_boolean(env, info->carries_metadata != 0, &v);
  napi_set_named_property(env, obj, "carriesMetadata", v);

  napi_create_string_utf8(env, info->depth, NAPI_AUTO_LENGTH, &v);
  napi_set_named_property(env, obj, "depth", v);

  napi_create_string_utf8(env, info->space, NAPI_AUTO_LENGTH, &v);
  napi_set_named_property(env, obj, "space", v);

  napi_get_boolean(env, info->has_alpha != 0, &v);
  napi_set_named_property(env, obj, "hasAlpha", v);

  return obj;
}

static napi_value build_coded_error(napi_env env, ph_status_t st, const char *msg) {
  napi_value msg_val, code_val, err;
  napi_create_string_utf8(env, msg && msg[0] ? msg : "Image operation failed.", NAPI_AUTO_LENGTH, &msg_val);
  napi_create_string_utf8(env, status_to_code(st), NAPI_AUTO_LENGTH, &code_val);
  napi_create_error(env, code_val, msg_val, &err);
  napi_set_named_property(env, err, "code", code_val);
  return err;
}

static int read_input_bytes(napi_env env, napi_value val, uint8_t **out_copy, size_t *out_len) {
  bool is_typed = false;
  bool is_buf = false;
  napi_is_typedarray(env, val, &is_typed);
  napi_is_buffer(env, val, &is_buf);

  void *src_ptr = NULL;
  size_t len = 0;
  if (is_buf) {
    if (napi_get_buffer_info(env, val, &src_ptr, &len) != napi_ok) return 0;
  } else if (is_typed) {
    napi_typedarray_type ttype;
    napi_value ab;
    size_t offset = 0;
    if (napi_get_typedarray_info(env, val, &ttype, &len, &src_ptr, &ab, &offset) != napi_ok) return 0;
    size_t elem_size = 1;
    switch (ttype) {
      case napi_int16_array:
      case napi_uint16_array: elem_size = 2; break;
      case napi_int32_array:
      case napi_uint32_array:
      case napi_float32_array: elem_size = 4; break;
      case napi_float64_array:
      case napi_bigint64_array:
      case napi_biguint64_array: elem_size = 8; break;
      default: elem_size = 1; break;
    }
    len *= elem_size;
  } else {
    return 0;
  }

  *out_len = len;
  if (len == 0) {
    *out_copy = NULL;
    return 1;
  }
  uint8_t *copy = (uint8_t *)malloc(len);
  if (!copy) return 0;
  memcpy(copy, src_ptr, len);
  *out_copy = copy;
  return 1;
}

/* ── Async work: probe / decodeVerify ─────────────────────────────────────── */
typedef struct {
  napi_async_work work;
  napi_deferred deferred;
  uint8_t *input;
  size_t input_len;
  int verify_decode;
  int has_max_pixels;
  uint64_t max_pixels;
  int has_max_dimension;
  uint32_t max_dimension;
  ph_status_t status;
  ph_image_info_t info;
  char err_msg[256];
} probe_job_t;

static void probe_execute(napi_env env, void *data) {
  (void)env;
  probe_job_t *job = (probe_job_t *)data;
  if (!job->input || job->input_len == 0) {
    job->status = make_error(PH_ERR_INVALID_IMAGE, job->err_msg, sizeof(job->err_msg), "Image is empty.");
    return;
  }

  job->status = probe_any(job->input, job->input_len, &job->info, job->err_msg, sizeof(job->err_msg));
  if (job->status != PH_OK) return;

  uint64_t pixels = (uint64_t)job->info.width * (uint64_t)job->info.height;
  uint32_t long_edge = job->info.width > job->info.height ? job->info.width : job->info.height;
  if (job->has_max_pixels && pixels > job->max_pixels) {
    job->status = make_error(PH_ERR_TOO_MANY_PIXELS, job->err_msg, sizeof(job->err_msg),
                             "Image exceeds the configured decoded-pixel limit.");
    return;
  }
  if (job->has_max_dimension && long_edge > job->max_dimension) {
    job->status = make_error(PH_ERR_DIMENSION_TOO_LARGE, job->err_msg, sizeof(job->err_msg),
                             "Image exceeds the configured per-side pixel limit.");
    return;
  }

  if (job->verify_decode) {
    if (pixels > 100000000ULL) {
      job->status = make_error(PH_ERR_TOO_MANY_PIXELS, job->err_msg, sizeof(job->err_msg),
                               "Image exceeds internal decode safety limit.");
      return;
    }
    ph_format_t fmt = detect_format(job->input, job->input_len);
    job->status = decode_any(job->input, job->input_len, fmt, 1, 1, NULL, NULL, NULL,
                             job->err_msg, sizeof(job->err_msg));
  }
}

static void probe_complete(napi_env env, napi_status status, void *data) {
  probe_job_t *job = (probe_job_t *)data;
  if (status != napi_ok) {
    napi_reject_deferred(env, job->deferred, build_coded_error(env, PH_ERR_INVALID_IMAGE, "Async work failed."));
  } else if (job->status != PH_OK) {
    napi_reject_deferred(env, job->deferred, build_coded_error(env, job->status, job->err_msg));
  } else {
    napi_resolve_deferred(env, job->deferred, build_info_object(env, &job->info));
  }
  napi_delete_async_work(env, job->work);
  free(job->input);
  free(job);
}

static napi_value start_probe_job(napi_env env, napi_callback_info cb_info, int verify_decode) {
  size_t argc = 2;
  napi_value argv[2];
  napi_get_cb_info(env, cb_info, &argc, argv, NULL, NULL);

  napi_value promise = NULL;
  napi_deferred deferred = NULL;
  if (napi_create_promise(env, &deferred, &promise) != napi_ok) {
    return NULL;
  }

  if (argc < 1) {
    napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_INVALID_IMAGE, "Expected image buffer."));
    return promise;
  }

  probe_job_t *job = (probe_job_t *)calloc(1, sizeof(probe_job_t));
  if (!job) {
    napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_INVALID_IMAGE, "Out of memory."));
    return promise;
  }
  job->deferred = deferred;
  job->verify_decode = verify_decode;

  if (!read_input_bytes(env, argv[0], &job->input, &job->input_len)) {
    free(job);
    napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_INVALID_IMAGE, "Expected Uint8Array image input."));
    return promise;
  }

  if (verify_decode && argc >= 2) {
    napi_valuetype lt;
    napi_typeof(env, argv[1], &lt);
    if (lt == napi_object) {
      napi_value prop;
      napi_valuetype pt;
      if (napi_get_named_property(env, argv[1], "maxPixels", &prop) == napi_ok &&
          napi_typeof(env, prop, &pt) == napi_ok && pt == napi_number) {
        double v = 0;
        if (napi_get_value_double(env, prop, &v) == napi_ok &&
            isfinite(v) && v >= 0.0 && v < 18446744073709551616.0) {
          job->has_max_pixels = 1;
          job->max_pixels = (uint64_t)v;
        }
      }
      if (napi_get_named_property(env, argv[1], "maxDimension", &prop) == napi_ok &&
          napi_typeof(env, prop, &pt) == napi_ok && pt == napi_number) {
        double v = 0;
        if (napi_get_value_double(env, prop, &v) == napi_ok &&
            isfinite(v) && v >= 0.0 && v <= (double)UINT32_MAX) {
          job->has_max_dimension = 1;
          job->max_dimension = (uint32_t)v;
        }
      }
    }
    bool pending = false;
    if (napi_is_exception_pending(env, &pending) == napi_ok && pending) {
      free(job->input);
      free(job);
      napi_value exc = NULL;
      if (napi_get_and_clear_last_exception(env, &exc) == napi_ok && exc) {
        napi_reject_deferred(env, deferred, exc);
      } else {
        napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_INVALID_IMAGE, "Invalid options."));
      }
      return promise;
    }
  }

  napi_value work_name;
  napi_create_string_utf8(env, verify_decode ? "harmony_image:decodeVerify" : "harmony_image:probe",
                          NAPI_AUTO_LENGTH, &work_name);
  if (napi_create_async_work(env, NULL, work_name, probe_execute, probe_complete, job, &job->work) != napi_ok ||
      napi_queue_async_work(env, job->work) != napi_ok) {
    if (job->work) napi_delete_async_work(env, job->work);
    free(job->input);
    free(job);
    napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_INVALID_IMAGE, "Failed to queue image task."));
    return promise;
  }

  return promise;
}

static napi_value js_probe(napi_env env, napi_callback_info info) {
  return start_probe_job(env, info, 0);
}

static napi_value js_decode_verify(napi_env env, napi_callback_info info) {
  return start_probe_job(env, info, 1);
}

/* ── Async work: transform ────────────────────────────────────────────────── */
#define MAX_QUALITIES 8

typedef struct {
  napi_async_work work;
  napi_deferred deferred;
  uint8_t *input;
  size_t input_len;
  int max_width;
  int max_height;
  int rotate_exif;
  int has_alpha;
  int qualities[MAX_QUALITIES];
  int quality_count;
  size_t max_bytes;
  ph_status_t status;
  uint8_t *out_data;
  size_t out_len;
  char out_media_type[16];
  int out_width;
  int out_height;
  char err_msg[256];
} transform_job_t;

static void transform_execute(napi_env env, void *data) {
  (void)env;
  transform_job_t *job = (transform_job_t *)data;
  if (!job->input || job->input_len == 0) {
    job->status = make_error(PH_ERR_INVALID_IMAGE, job->err_msg, sizeof(job->err_msg), "Image is empty.");
    return;
  }

  ph_image_info_t info;
  job->status = probe_any(job->input, job->input_len, &info, job->err_msg, sizeof(job->err_msg));
  if (job->status != PH_OK) return;

  if ((uint64_t)info.width * (uint64_t)info.height > PH_MAX_IMAGE_PIXELS) {
    job->status = make_error(PH_ERR_TOO_MANY_PIXELS, job->err_msg, sizeof(job->err_msg),
                             "Image exceeds internal decode safety limit.");
    return;
  }

  ph_format_t fmt = detect_format(job->input, job->input_len);
  int channels = job->has_alpha ? 4 : 3;

  uint8_t *pixels = NULL;
  int w = 0, h = 0;
  job->status = decode_any(job->input, job->input_len, fmt, job->has_alpha, 0,
                           &pixels, &w, &h, job->err_msg, sizeof(job->err_msg));
  if (job->status != PH_OK) return;

  if (job->rotate_exif && info.orientation >= 2 && info.orientation <= 8) {
    int rw = 0, rh = 0;
    uint8_t *rotated = ph_apply_orientation(pixels, w, h, channels, info.orientation, &rw, &rh);
    free(pixels);
    if (!rotated) {
      job->status = make_error(PH_ERR_FAILED, job->err_msg, sizeof(job->err_msg), "Out of memory rotating image.");
      return;
    }
    pixels = rotated;
    w = rw;
    h = rh;
  }

  /* Resize with fit: "inside" + withoutEnlargement: true */
  int need_resize = 0;
  double scale = 1.0;
  if (job->max_width > 0 && w > job->max_width) {
    double sx = (double)job->max_width / (double)w;
    if (sx < scale) scale = sx;
    need_resize = 1;
  }
  if (job->max_height > 0 && h > job->max_height) {
    double sy = (double)job->max_height / (double)h;
    if (sy < scale) scale = sy;
    need_resize = 1;
  }

  if (need_resize) {
    int tw = (int)llround((double)w * scale);
    int th = (int)llround((double)h * scale);
    if (tw < 1) tw = 1;
    if (th < 1) th = 1;
    if (job->max_width > 0 && tw > job->max_width) tw = job->max_width;
    if (job->max_height > 0 && th > job->max_height) th = job->max_height;

    uint8_t *resized = (uint8_t *)malloc((size_t)tw * (size_t)th * (size_t)channels);
    if (!resized) {
      free(pixels);
      job->status = make_error(PH_ERR_FAILED, job->err_msg, sizeof(job->err_msg), "Out of memory resizing image.");
      return;
    }
    uint8_t *res = stbir_resize_uint8_srgb(
        pixels, w, h, w * channels,
        resized, tw, th, tw * channels,
        channels == 4 ? STBIR_RGBA : STBIR_RGB);
    free(pixels);
    if (!res) {
      free(resized);
      job->status = make_error(PH_ERR_FAILED, job->err_msg, sizeof(job->err_msg), "Failed to resize image.");
      return;
    }
    pixels = resized;
    w = tw;
    h = th;
  }

  /* Encode quality ladder: stop on first <= maxBytes, else keep smallest. */
  uint8_t *best_buf = NULL;
  size_t best_len = 0;
  for (int i = 0; i < job->quality_count; i++) {
    int q = job->qualities[i];
    uint8_t *cand_buf = NULL;
    size_t cand_len = 0;
    int ok = job->has_alpha
                 ? encode_webp_rgba(pixels, w, h, q, &cand_buf, &cand_len)
                 : encode_jpeg_rgb(pixels, w, h, q, &cand_buf, &cand_len);
    if (!ok || !cand_buf) {
      free(cand_buf);
      continue;
    }
    if (!best_buf || cand_len < best_len) {
      free(best_buf);
      best_buf = cand_buf;
      best_len = cand_len;
    } else {
      free(cand_buf);
    }
    if (job->max_bytes > 0 && best_len <= job->max_bytes) {
      break;
    }
  }

  free(pixels);

  if (!best_buf) {
    job->status = make_error(PH_ERR_FAILED, job->err_msg, sizeof(job->err_msg), "Image encoder produced no output.");
    return;
  }

  job->out_data = best_buf;
  job->out_len = best_len;
  job->out_width = w;
  job->out_height = h;
  snprintf(job->out_media_type, sizeof(job->out_media_type), "%s",
           job->has_alpha ? "image/webp" : "image/jpeg");
  job->status = PH_OK;
}

static void transform_complete(napi_env env, napi_status status, void *data) {
  transform_job_t *job = (transform_job_t *)data;
  if (status != napi_ok) {
    napi_reject_deferred(env, job->deferred, build_coded_error(env, PH_ERR_FAILED, "Async transform failed."));
  } else if (job->status != PH_OK) {
    napi_reject_deferred(env, job->deferred, build_coded_error(env, job->status, job->err_msg));
  } else {
    void *ab_ptr = NULL;
    napi_value ab, u8, obj, v;
    if (napi_create_arraybuffer(env, job->out_len, &ab_ptr, &ab) != napi_ok ||
        (job->out_len > 0 && !ab_ptr)) {
      napi_reject_deferred(env, job->deferred, build_coded_error(env, PH_ERR_FAILED, "Failed to allocate output ArrayBuffer."));
    } else {
      if (job->out_len > 0) {
        memcpy(ab_ptr, job->out_data, job->out_len);
      }
      if (napi_create_typedarray(env, napi_uint8_array, job->out_len, ab, 0, &u8) != napi_ok) {
        napi_reject_deferred(env, job->deferred, build_coded_error(env, PH_ERR_FAILED, "Failed to create output Uint8Array."));
      } else {
        napi_create_object(env, &obj);
        napi_set_named_property(env, obj, "data", u8);

        napi_create_string_utf8(env, job->out_media_type, NAPI_AUTO_LENGTH, &v);
        napi_set_named_property(env, obj, "mediaType", v);

        napi_create_int32(env, job->out_width, &v);
        napi_set_named_property(env, obj, "width", v);

        napi_create_int32(env, job->out_height, &v);
        napi_set_named_property(env, obj, "height", v);

        napi_resolve_deferred(env, job->deferred, obj);
      }
    }
  }

  napi_delete_async_work(env, job->work);
  free(job->out_data);
  free(job->input);
  free(job);
}

static int get_opt_int(napi_env env, napi_value obj, const char *name, int def_val) {
  bool pending = false;
  if (napi_is_exception_pending(env, &pending) == napi_ok && pending) return def_val;
  napi_value prop;
  napi_valuetype pt;
  if (napi_get_named_property(env, obj, name, &prop) == napi_ok &&
      napi_typeof(env, prop, &pt) == napi_ok && pt == napi_number) {
    double dv = 0;
    if (napi_get_value_double(env, prop, &dv) == napi_ok &&
        isfinite(dv) && dv >= (double)INT32_MIN && dv <= (double)INT32_MAX) {
      return (int)dv;
    }
  }
  return def_val;
}

static int get_opt_bool(napi_env env, napi_value obj, const char *name, int def_val) {
  bool pending = false;
  if (napi_is_exception_pending(env, &pending) == napi_ok && pending) return def_val;
  napi_value prop;
  napi_valuetype pt;
  if (napi_get_named_property(env, obj, name, &prop) == napi_ok &&
      napi_typeof(env, prop, &pt) == napi_ok && pt == napi_boolean) {
    bool v = false;
    if (napi_get_value_bool(env, prop, &v) == napi_ok) return v ? 1 : 0;
  }
  return def_val;
}

static napi_value js_transform(napi_env env, napi_callback_info cb_info) {
  size_t argc = 2;
  napi_value argv[2];
  napi_get_cb_info(env, cb_info, &argc, argv, NULL, NULL);

  napi_value promise = NULL;
  napi_deferred deferred = NULL;
  if (napi_create_promise(env, &deferred, &promise) != napi_ok) {
    return NULL;
  }

  if (argc < 1) {
    napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_INVALID_IMAGE, "Expected image buffer."));
    return promise;
  }

  transform_job_t *job = (transform_job_t *)calloc(1, sizeof(transform_job_t));
  if (!job) {
    napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_FAILED, "Out of memory."));
    return promise;
  }
  job->deferred = deferred;
  job->rotate_exif = 1;
  job->qualities[0] = 85;
  job->qualities[1] = 75;
  job->qualities[2] = 60;
  job->quality_count = 3;

  if (!read_input_bytes(env, argv[0], &job->input, &job->input_len)) {
    free(job);
    napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_INVALID_IMAGE, "Expected Uint8Array image input."));
    return promise;
  }

  if (argc >= 2) {
    napi_valuetype ot;
    napi_typeof(env, argv[1], &ot);
    if (ot == napi_object) {
      job->max_width = get_opt_int(env, argv[1], "maxWidth", 0);
      job->max_height = get_opt_int(env, argv[1], "maxHeight", 0);
      job->rotate_exif = get_opt_bool(env, argv[1], "rotateExif", 1);
      job->has_alpha = get_opt_bool(env, argv[1], "hasAlpha", 0);

      napi_value mb_prop;
      napi_valuetype mbt;
      if (napi_get_named_property(env, argv[1], "maxBytes", &mb_prop) == napi_ok &&
          napi_typeof(env, mb_prop, &mbt) == napi_ok && mbt == napi_number) {
        double mb = 0;
        if (napi_get_value_double(env, mb_prop, &mb) == napi_ok &&
            isfinite(mb) && mb > 0.0 && mb < (double)SIZE_MAX) {
          job->max_bytes = (size_t)mb;
        }
      }

      napi_value q_prop;
      bool is_arr = false;
      if (napi_get_named_property(env, argv[1], "qualities", &q_prop) == napi_ok &&
          napi_is_array(env, q_prop, &is_arr) == napi_ok && is_arr) {
        uint32_t arr_len = 0;
        napi_get_array_length(env, q_prop, &arr_len);
        if (arr_len > 0) {
          int count = 0;
          for (uint32_t i = 0; i < arr_len && count < MAX_QUALITIES; i++) {
            napi_value elem;
            if (napi_get_element(env, q_prop, i, &elem) == napi_ok) {
              double qd = 0;
              if (napi_get_value_double(env, elem, &qd) == napi_ok && isfinite(qd)) {
                int q = (qd < 1.0) ? 1 : (qd > 100.0 ? 100 : (int)qd);
                job->qualities[count++] = q;
              }
            }
          }
          if (count > 0) job->quality_count = count;
        }
      }
    }
    bool pending = false;
    if (napi_is_exception_pending(env, &pending) == napi_ok && pending) {
      free(job->input);
      free(job);
      napi_value exc = NULL;
      if (napi_get_and_clear_last_exception(env, &exc) == napi_ok && exc) {
        napi_reject_deferred(env, deferred, exc);
      } else {
        napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_INVALID_IMAGE, "Invalid options."));
      }
      return promise;
    }
  }

  napi_value work_name;
  napi_create_string_utf8(env, "harmony_image:transform", NAPI_AUTO_LENGTH, &work_name);
  if (napi_create_async_work(env, NULL, work_name, transform_execute, transform_complete, job, &job->work) != napi_ok ||
      napi_queue_async_work(env, job->work) != napi_ok) {
    if (job->work) napi_delete_async_work(env, job->work);
    free(job->input);
    free(job);
    napi_reject_deferred(env, deferred, build_coded_error(env, PH_ERR_FAILED, "Failed to queue transform task."));
    return promise;
  }

  return promise;
}

static napi_value js_info(napi_env env, napi_callback_info cb_info) {
  (void)cb_info;
  napi_value obj, v;
  napi_create_object(env, &obj);
  napi_create_string_utf8(env, "0.1.0", NAPI_AUTO_LENGTH, &v);
  napi_set_named_property(env, obj, "version", v);
  napi_create_string_utf8(env, PNG_LIBPNG_VER_STRING, NAPI_AUTO_LENGTH, &v);
  napi_set_named_property(env, obj, "libpng", v);
  napi_create_uint32(env, (uint32_t)WebPGetEncoderVersion(), &v);
  napi_set_named_property(env, obj, "libwebp", v);
  return obj;
}

static napi_value init(napi_env env, napi_value exports) {
  napi_property_descriptor props[] = {
      {"probe", NULL, js_probe, NULL, NULL, NULL, napi_default, NULL},
      {"decodeVerify", NULL, js_decode_verify, NULL, NULL, NULL, napi_default, NULL},
      {"transform", NULL, js_transform, NULL, NULL, NULL, napi_default, NULL},
      {"info", NULL, js_info, NULL, NULL, NULL, napi_default, NULL},
  };
  napi_define_properties(env, exports, sizeof(props) / sizeof(props[0]), props);
  return exports;
}

NAPI_MODULE(harmony_image, init)
