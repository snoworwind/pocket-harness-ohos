const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');

const root = path.join(__dirname, '..');

function resolveHostAddonPath() {
  const candidates = [
    process.env.PH_HARMONY_IMAGE_ADDON,
    '/var/tmp/deepseek-harmony-native/image-addon-host/harmony_image.node',
    path.join(root, 'native/image-addon/harmony_image.node'),
  ].filter(Boolean);
  for (const candidate of candidates) {
    if (fs.existsSync(candidate)) return candidate;
  }
  return null;
}

const hostAddonPath = resolveHostAddonPath();
const addonSkip = hostAddonPath
  ? false
  : '缺少宿主机版 harmony_image.node（WSL 下运行 bash native/image-addon/build.sh --host 可生成）';

function loadEpilogueWithAddon(addonPath) {
  const epilogue = fs.readFileSync(
    path.join(root, 'scripts/engine-patch/attachment-pure-js.epilogue.js'),
    'utf8'
  ).replace(/import\.meta\.url/g, '"file:///attachment-local/lib/index.js"');
  const factory = new Function('require', 'addonPath', `
    const { dirname, resolve } = require('node:path');
    const { constants } = require('node:fs');
    const { chmod, mkdir, open } = require('node:fs/promises');
    class AttachmentError extends Error {
      constructor(message, code, options) {
        super(message);
        this.name = 'AttachmentError';
        this.code = code;
        if (options && options.cause) this.cause = options.cause;
      }
    }
    const requestImageDimensions = (width, height, maxPixels) => {
      const total = width * height;
      if (total <= maxPixels) return { width, height };
      const scale = Math.sqrt(maxPixels / total);
      return { width: Math.max(1, Math.floor(width * scale)), height: Math.max(1, Math.floor(height * scale)) };
    };
    const createLazyRequire = (id) => () => {
      if (id === '@pocket-harness/harmony-image' || id === addonPath) {
        return require(addonPath);
      }
      throw new Error('unexpected module: ' + id);
    };
    async function syncDirectory() {}
    let probeImage, detectImage, normalizeImage, createRequestImage, ensureDurableDirectory;
    ${epilogue}
    return { probeImage, detectImage, normalizeImage, createRequestImage, addon: __phLoadImageAddon() };
  `);
  return factory(require, addonPath);
}

// ── Minimal valid test image generators ──────────────────────────────────────
const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n += 1) {
    let c = n;
    for (let k = 0; k < 8; k += 1) c = (c & 1) ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
    t[n] = c >>> 0;
  }
  return t;
})();

function crc32(buf) {
  let c = 0xffffffff;
  for (let i = 0; i < buf.length; i += 1) c = CRC_TABLE[(c ^ buf[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const len = Buffer.alloc(4);
  len.writeUInt32BE(data.length, 0);
  const tb = Buffer.from(type, 'ascii');
  const crcBuf = Buffer.alloc(4);
  crcBuf.writeUInt32BE(crc32(Buffer.concat([tb, data])), 0);
  return Buffer.concat([len, tb, data, crcBuf]);
}

function makePng(width, height, { bitDepth = 8, colorType = 2, text = null } = {}) {
  const sig = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = bitDepth;
  ihdr[9] = colorType;
  const channels = colorType === 0 ? 1 : colorType === 2 ? 3 : colorType === 6 ? 4 : 3;
  const bpp = channels * (bitDepth === 16 ? 2 : 1);
  const raw = Buffer.alloc(height * (1 + width * bpp));
  for (let y = 0; y < height; y += 1) {
    const rowStart = y * (1 + width * bpp);
    raw[rowStart] = 0;
    for (let x = 0; x < width; x += 1) {
      const px = rowStart + 1 + x * bpp;
      if (bitDepth === 16) {
        raw.writeUInt16BE(((x * 257) & 0xffff), px);
        if (channels >= 3) {
          raw.writeUInt16BE(((y * 257) & 0xffff), px + 2);
          raw.writeUInt16BE(0x8080, px + 4);
        }
      } else {
        raw[px] = (x * 17 + y * 5) & 0xff;
        if (channels >= 3) {
          raw[px + 1] = (y * 19 + 40) & 0xff;
          raw[px + 2] = ((x ^ y) * 11) & 0xff;
        }
        if (channels === 4) raw[px + 3] = (x % 2 === 0) ? 128 : 255;
      }
    }
  }
  const chunks = [sig, pngChunk('IHDR', ihdr)];
  if (text) chunks.push(pngChunk('tEXt', Buffer.from(`Comment\0${text}`, 'latin1')));
  chunks.push(pngChunk('IDAT', zlib.deflateSync(raw)));
  chunks.push(pngChunk('IEND', Buffer.alloc(0)));
  return new Uint8Array(Buffer.concat(chunks));
}

function injectJpegExifOrientation(jpegBytes, orientation) {
  // Build minimal TIFF II header + 1 IFD0 entry (tag 0x0112 Orientation)
  const payload = Buffer.alloc(6 + 8 + 2 + 12 + 4);
  payload.write('Exif\0\0', 0, 'ascii');
  payload.write('II', 6, 'ascii');
  payload.writeUInt16LE(42, 8);
  payload.writeUInt32LE(8, 10);
  payload.writeUInt16LE(1, 14);
  payload.writeUInt16LE(0x0112, 16);
  payload.writeUInt16LE(3, 18); // SHORT
  payload.writeUInt32LE(1, 20);
  payload.writeUInt16LE(orientation, 24);

  const app1 = Buffer.alloc(4 + payload.length);
  app1[0] = 0xff;
  app1[1] = 0xe1;
  app1.writeUInt16BE(2 + payload.length, 2);
  payload.copy(app1, 4);

  return new Uint8Array(Buffer.concat([
    Buffer.from(jpegBytes.subarray(0, 2)),
    app1,
    Buffer.from(jpegBytes.subarray(2)),
  ]));
}

// 1x1 transparent GIF89a
const GIF_1X1_ALPHA = new Uint8Array(Buffer.from(
  'R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7',
  'base64'
));

function makeTwoFrameGif() {
  // Take valid single-frame 2x2 GIF and duplicate GCE + Image Descriptor before trailer (0x3b)
  const single = Buffer.from('R0lGODlhAgACAPAAAP8AAAAAACH5BAUKAAAALAAAAAACAAIAAAIDhI9WADs=', 'base64');
  // Header(6) + LSD(7) + GCT(6) = 19; GCE+Image starts at 19 up to len-1 (trailer 0x3b)
  const body = single.subarray(19, single.length - 1);
  return new Uint8Array(Buffer.concat([single.subarray(0, single.length - 1), body, Buffer.from([0x3b])]));
}

const POLICY = { maxPixels: 16_000, maxDimension: 120, maxBytes: 64 * 1024 };

test('harmony_image addon loads and probes/decodes PNG, JPEG, WebP, GIF', { skip: addonSkip }, async () => {
  const api = loadEpilogueWithAddon(hostAddonPath);
  assert.ok(api.addon, 'native addon should load');

  // Clean 8-bit sRGB PNG
  const pngClean = makePng(40, 30);
  const pClean = await api.detectImage(pngClean);
  assert.equal(pClean.mediaType, 'image/png');
  assert.equal(pClean.width, 40);
  assert.equal(pClean.height, 30);
  assert.equal(pClean.depth, 'uchar');
  assert.equal(pClean.space, 'srgb');
  assert.equal(pClean.hasAlpha, false);
  assert.equal(pClean.carriesMetadata, false);
  assert.equal(pClean.animated, false);

  // 16-bit PNG & PNG with tEXt metadata & grayscale PNG
  const png16 = makePng(12, 10, { bitDepth: 16 });
  const p16 = await api.detectImage(png16);
  assert.equal(p16.depth, 'ushort');

  const pngText = makePng(16, 12, { text: 'secret-comment' });
  const pText = await api.detectImage(pngText);
  assert.equal(pText.carriesMetadata, true);

  const pngGray = makePng(10, 10, { colorType: 0 });
  const pGray = await api.detectImage(pngGray);
  assert.equal(pGray.space, 'b-w');

  // RGBA PNG -> encode WebP with alpha and verify probe
  const pngAlpha = makePng(32, 24, { colorType: 6 });
  const pAlpha = await api.detectImage(pngAlpha);
  assert.equal(pAlpha.hasAlpha, true);
  const webpRes = await api.addon.transform(pngAlpha, { maxWidth: 0, maxHeight: 0, rotateExif: false, hasAlpha: true, qualities: [85], maxBytes: 100000 });
  assert.equal(webpRes.mediaType, 'image/webp');
  const pWebp = await api.detectImage(webpRes.data);
  assert.equal(pWebp.mediaType, 'image/webp');
  assert.equal(pWebp.hasAlpha, true);
  assert.equal(pWebp.carriesMetadata, false);

  // JPEG with EXIF orientation 6 (80x40 -> transposed 40x80)
  const jpgBase = await api.addon.transform(makePng(80, 40), { maxWidth: 0, maxHeight: 0, rotateExif: false, hasAlpha: false, qualities: [85], maxBytes: 100000 });
  const jpgExif = injectJpegExifOrientation(jpgBase.data, 6);
  const pJpg = await api.detectImage(jpgExif);
  assert.equal(pJpg.mediaType, 'image/jpeg');
  assert.equal(pJpg.width, 40);
  assert.equal(pJpg.height, 80);
  assert.equal(pJpg.carriesMetadata, true);

  // GIF transparent & animated
  const pGifAlpha = await api.detectImage(GIF_1X1_ALPHA);
  assert.equal(pGifAlpha.mediaType, 'image/gif');
  assert.equal(pGifAlpha.hasAlpha, true);
  assert.equal(pGifAlpha.animated, false);

  const pGifAnim = await api.detectImage(makeTwoFrameGif());
  assert.equal(pGifAnim.mediaType, 'image/gif');
  assert.equal(pGifAnim.animated, true);
});

test('harmony_image rejects truncated/corrupt streams and limit violations', { skip: addonSkip }, async () => {
  const api = loadEpilogueWithAddon(hostAddonPath);

  const validPng = makePng(20, 20);
  const truncatedPng = validPng.subarray(0, validPng.length - 12);
  await assert.rejects(api.detectImage(truncatedPng), (e) => e.code === 'INVALID_IMAGE');

  const jpg = await api.addon.transform(validPng, { maxWidth: 0, maxHeight: 0, rotateExif: false, hasAlpha: false, qualities: [85], maxBytes: 100000 });
  const truncatedJpg = jpg.data.subarray(0, Math.floor(jpg.data.length / 2));
  await assert.rejects(api.detectImage(truncatedJpg), (e) => e.code === 'INVALID_IMAGE');

  await assert.rejects(api.detectImage(new Uint8Array(64)), (e) => e.code === 'INVALID_IMAGE');
  await assert.rejects(api.detectImage(validPng, { maxPixels: 100 }), (e) => e.code === 'IMAGE_TOO_MANY_PIXELS');
  await assert.rejects(api.detectImage(validPng, { maxDimension: 10 }), (e) => e.code === 'IMAGE_DIMENSION_TOO_LARGE');
});

test('normalizeImage handles passthrough, downscaling, EXIF rotation, metadata stripping, 16-bit, alpha WebP, and GIF', { skip: addonSkip }, async () => {
  const api = loadEpilogueWithAddon(hostAddonPath);

  // 1. Clean small sRGB PNG passes through byte-identically
  const clean = makePng(40, 30);
  const cleanDet = await api.detectImage(clean);
  const cleanNorm = await api.normalizeImage(clean, cleanDet, POLICY);
  assert.equal(cleanNorm.data, clean);

  // 2. Oversized PNG (300x200) -> downscaled within maxDimension=120 & maxPixels=16000, stripped to JPEG
  const big = makePng(300, 200);
  const bigDet = await api.detectImage(big);
  const bigNorm = await api.normalizeImage(big, bigDet, POLICY);
  assert.equal(bigNorm.mediaType, 'image/jpeg');
  assert.ok(bigNorm.width <= 120 && bigNorm.height <= 120);
  assert.ok(bigNorm.width * bigNorm.height <= 16_000);
  const bigCheck = await api.detectImage(bigNorm.data);
  assert.equal(bigCheck.carriesMetadata, false);
  assert.equal(bigCheck.depth, 'uchar');
  assert.equal(bigCheck.space, 'srgb');

  // 3. EXIF Orientation=6 JPEG (80x40 -> 40x80) rotated & stripped
  const jpgBase = await api.addon.transform(makePng(80, 40), { maxWidth: 0, maxHeight: 0, rotateExif: false, hasAlpha: false, qualities: [85], maxBytes: 100000 });
  const jpgExif = injectJpegExifOrientation(jpgBase.data, 6);
  const jpgDet = await api.detectImage(jpgExif);
  const jpgNorm = await api.normalizeImage(jpgExif, jpgDet, POLICY);
  assert.equal(jpgNorm.width, 40);
  assert.equal(jpgNorm.height, 80);
  const jpgCheck = await api.detectImage(jpgNorm.data);
  assert.equal(jpgCheck.carriesMetadata, false);
  assert.equal(jpgCheck.width, 40);
  assert.equal(jpgCheck.height, 80);

  // 4. Transparent RGBA PNG with tEXt metadata -> WebP with alpha preserved & metadata stripped
  const rgbaMeta = makePng(48, 32, { colorType: 6, text: 'strip-me' });
  const rgbaDet = await api.detectImage(rgbaMeta);
  const rgbaNorm = await api.normalizeImage(rgbaMeta, rgbaDet, POLICY);
  assert.equal(rgbaNorm.mediaType, 'image/webp');
  const rgbaCheck = await api.detectImage(rgbaNorm.data);
  assert.equal(rgbaCheck.hasAlpha, true);
  assert.equal(rgbaCheck.carriesMetadata, false);

  // 5. 16-bit PNG & animated GIF -> 8-bit sRGB single-frame
  const p16 = makePng(24, 16, { bitDepth: 16 });
  const p16Norm = await api.normalizeImage(p16, await api.detectImage(p16), POLICY);
  const p16Check = await api.detectImage(p16Norm.data);
  assert.equal(p16Check.depth, 'uchar');
  assert.equal(p16Check.space, 'srgb');

  const gifAnim = makeTwoFrameGif();
  const gifNorm = await api.normalizeImage(gifAnim, await api.detectImage(gifAnim), POLICY);
  const gifCheck = await api.detectImage(gifNorm.data);
  assert.equal(gifCheck.animated, false);
  assert.equal(gifCheck.mediaType, gifAnimDetMedia(gifAnim));
});

function gifAnimDetMedia(gifAnim) {
  // makeTwoFrameGif() carries GCE transparent-color flag -> normalized as single-frame image/webp
  return (gifAnim[19 + 3] & 0x01) !== 0 ? 'image/webp' : 'image/jpeg';
}

test('createRequestImage downscales and compresses along quality ladder', { skip: addonSkip }, async () => {
  const api = loadEpilogueWithAddon(hostAddonPath);
  const big = makePng(320, 160);
  const norm = await api.normalizeImage(big, await api.detectImage(big), { maxPixels: 1_000_000, maxDimension: 1000, maxBytes: 1_000_000 });
  const attachment = {
    data: norm.data,
    ref: { mediaType: norm.mediaType, width: norm.width, height: norm.height },
  };

  // Fits within target -> passthrough
  const fit = await api.createRequestImage(attachment, { width: 400, height: 400, maxBytes: 1_000_000 }, false);
  assert.equal(fit.data, norm.data);

  // Exceeds target dimensions -> resizes along long edge
  const shrunk = await api.createRequestImage(attachment, { width: 100, height: 100, maxBytes: 64 * 1024 }, false);
  assert.equal(shrunk.width, 100);
  assert.equal(shrunk.height, 50);
  assert.equal(shrunk.mediaType, 'image/jpeg');
  assert.ok(shrunk.data.byteLength <= 64 * 1024);

  // Tight byte budget forces re-encode even without resizing
  const tight = await api.createRequestImage(attachment, { width: 400, height: 400, maxBytes: 100 }, false);
  assert.equal(tight.width, 320);
  assert.equal(tight.height, 160);
  assert.ok(tight.data.byteLength < norm.data.byteLength || tight.data.byteLength <= 100 || tight.mediaType === 'image/jpeg');
});
