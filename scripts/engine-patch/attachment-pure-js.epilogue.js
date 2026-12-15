/* pocket-harness-ohos: attachment pure-JS fallback v2 */
// 追加在 @deepseek-ai/dsh-attachment-local/lib/index.js 末尾，由
// scripts/engine-patch/attachment-pure-js.mjs 在打包时应用。
//
// 优先级：
//   1. 首选随包编译的纯 C N-API v9 原生插件 @pocket-harness/harmony-image
//      （libjpeg-turbo + libpng + libwebp + stb_image GIF + stb_image_resize2），
//      完整实现全解码校验、EXIF 自动旋转、8-bit sRGB 归一化、元数据剥离与
//      [85, 75, 60] 质量梯队预算压缩；
//   2. 若原生插件不可用（如宿主测试沙箱或未构建插件的环境），自动降级到
//      纯 JS 文件头解析 + 原字节透传，保证无回归。
//
// 以「重新赋值函数声明」的方式覆盖实现，不重写原文件：函数声明是模块级可变绑定，
// 模块内其它函数调用时读到的就是新实现。

let __phImageAddonCache = void 0;
function __phLoadImageAddon() {
	if (__phImageAddonCache !== void 0) return __phImageAddonCache;
	try {
		const envOverride = typeof process !== "undefined" && process.env &&
			(process.env.NODE_ENV === "test" || process.env.PH_ALLOW_CUSTOM_IMAGE_ADDON === "1") &&
			process.env.PH_HARMONY_IMAGE_ADDON
			? process.env.PH_HARMONY_IMAGE_ADDON
			: "";
		if (envOverride && (envOverride.includes("\0") || envOverride.split(/[\\/]/).includes(".."))) {
			__phImageAddonCache = null;
			return null;
		}
		const target = envOverride || "@pocket-harness/harmony-image";
		const loader = createLazyRequire(target, import.meta.url);
		const mod = loader();
		if (mod && typeof mod.probe === "function" && typeof mod.decodeVerify === "function" && typeof mod.transform === "function") {
			__phImageAddonCache = mod;
			return mod;
		}
	} catch (error) {
		// 原生插件未安装或平台不匹配时退回纯 JS 头解析 + 透传。
	}
	__phImageAddonCache = null;
	return null;
}

function __phMapAddonError(error, fallbackCode) {
	if (error instanceof AttachmentError) return error;
	const code = error && typeof error.code === "string" ? error.code : "";
	if (code === "IMAGE_TOO_MANY_PIXELS" || code === "IMAGE_DIMENSION_TOO_LARGE" || code === "INVALID_IMAGE" || code === "ATTACHMENT_WRITE_FAILED") {
		return new AttachmentError(error.message || "Image operation failed.", code, { cause: error });
	}
	return new AttachmentError(
		fallbackCode === "ATTACHMENT_WRITE_FAILED"
			? "Image could not be converted to the normalized 8-bit sRGB form."
			: "Unsupported or malformed image data.",
		fallbackCode,
		{ cause: error }
	);
}

function __phEncodedAlphaIsCompatible(sourceHasAlpha, output) {
	return sourceHasAlpha === void 0 || output.hasAlpha === sourceHasAlpha || sourceHasAlpha && !output.hasAlpha && output.mediaType === "image/webp";
}

function __phCanPassThroughNormalization(detected, bytes, policy) {
	return detected.mediaType !== "image/gif"
		&& !detected.animated
		&& !detected.carriesMetadata
		&& detected.depth === "uchar"
		&& detected.space === "srgb"
		&& bytes <= policy.maxBytes
		&& detected.width * detected.height <= policy.maxPixels
		&& Math.max(detected.width, detected.height) <= policy.maxDimension;
}

function __phInitialDimensions(detected, policy) {
	const budgeted = requestImageDimensions(detected.width, detected.height, policy.maxPixels);
	const longEdge = Math.max(budgeted.width, budgeted.height);
	if (longEdge <= policy.maxDimension) return budgeted;
	const scale = policy.maxDimension / longEdge;
	return {
		width: Math.max(1, Math.floor(budgeted.width * scale)),
		height: Math.max(1, Math.floor(budgeted.height * scale))
	};
}

function __phAscii(data, start, length) {
	let out = "";
	for (let i = 0; i < length; i += 1) {
		const code = data[start + i];
		if (code === void 0) return void 0;
		out += String.fromCharCode(code);
	}
	return out;
}

function __phU16LE(data, at) {
	return data[at] | data[at + 1] << 8;
}

function __phU24LE(data, at) {
	return (data[at] | data[at + 1] << 8 | data[at + 2] << 16) >>> 0;
}

function __phU32LE(data, at) {
	return (data[at] | data[at + 1] << 8 | data[at + 2] << 16 | data[at + 3] << 24) >>> 0;
}

function __phU32BE(data, at) {
	return (data[at] << 24 | data[at + 1] << 16 | data[at + 2] << 8 | data[at + 3]) >>> 0;
}

/** PNG: signature + 首块必须是 IHDR；metadata 由 iCCP/eXIf/tEXt/zTXt/iTXt 块声明。 */
function __phParsePng(data) {
	const signature = [137, 80, 78, 71, 13, 10, 26, 10];
	if (data.length < 33) return null;
	for (let i = 0; i < signature.length; i += 1) {
		if (data[i] !== signature[i]) return null;
	}
	if (__phU32BE(data, 8) !== 13 || __phAscii(data, 12, 4) !== "IHDR") return null;
	const width = __phU32BE(data, 16);
	const height = __phU32BE(data, 20);
	if (width === 0 || height === 0) return null;
	const bitDepth = data[24];
	const colourType = data[25];
	let hasAlpha = colourType === 4 || colourType === 6;
	let carriesMetadata = false;
	let sawIend = false;
	let at = 8;
	while (at + 12 <= data.length) {
		const length = __phU32BE(data, at);
		const type = __phAscii(data, at + 4, 4);
		if (type === void 0) return null;
		if (type === "IEND") {
			if (length !== 0 || at + 12 > data.length) return null;
			sawIend = true;
			break;
		}
		if (type === "iCCP" || type === "eXIf" || type === "tEXt" || type === "zTXt" || type === "iTXt") carriesMetadata = true;
		if (type === "tRNS") hasAlpha = true;
		if (length > data.length - at - 12) return null;
		at += 12 + length;
	}
	if (!sawIend) return null;
	return {
		mediaType: "image/png",
		width,
		height,
		animated: false,
		carriesMetadata,
		depth: bitDepth === 16 ? "ushort" : "uchar",
		space: "srgb",
		hasAlpha
	};
}

/** JPEG: 扫到 SOFn 取精度与宽高；APPn（EXIF/XMP/ICC）记作需要归一化的元数据。 */
function __phParseJpeg(data) {
	if (data.length < 4 || data[0] !== 0xff || data[1] !== 0xd8) return null;
	let at = 2;
	let carriesMetadata = false;
	while (at + 1 < data.length) {
		if (data[at] !== 0xff) return null;
		while (at + 1 < data.length && data[at + 1] === 0xff) at += 1;
		if (at + 1 >= data.length) return null;
		const marker = data[at + 1];
		at += 2;
		if (marker === 0xd8 || marker === 0x01 || marker >= 0xd0 && marker <= 0xd7) continue;
		if (marker === 0xd9 || marker === 0xda) break;
		if (at + 2 > data.length) return null;
		const size = data[at] << 8 | data[at + 1];
		if (size < 2 || at + size > data.length) return null;
		const isStartOfFrame = marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc;
		if (isStartOfFrame) {
			if (size < 7) return null;
			const precision = data[at + 2];
			const height = data[at + 3] << 8 | data[at + 4];
			const width = data[at + 5] << 8 | data[at + 6];
			if (width === 0 || height === 0) return null;
			return {
				mediaType: "image/jpeg",
				width,
				height,
				animated: false,
				carriesMetadata,
				depth: precision === 8 ? "uchar" : "ushort",
				space: "srgb",
				hasAlpha: false
			};
		}
		if (marker >= 0xe0 && marker <= 0xef) carriesMetadata = true;
		at += size;
	}
	return null;
}

/** WebP: 优先读 VP8X 画布；简单格式退回 VP8（有损）或 VP8L（无损）头。 */
function __phParseWebp(data) {
	if (data.length < 20 || __phAscii(data, 0, 4) !== "RIFF" || __phAscii(data, 8, 4) !== "WEBP") return null;
	let at = 12;
	while (at + 8 <= data.length) {
		const type = __phAscii(data, at, 4);
		const size = __phU32LE(data, at + 4);
		const body = at + 8;
		if (body + size > data.length) return null;
		if (type === "VP8X") {
			if (size < 10) return null;
			const flags = data[body];
			const width = __phU24LE(data, body + 4) + 1;
			const height = __phU24LE(data, body + 7) + 1;
			if (width === 0 || height === 0) return null;
			return {
				mediaType: "image/webp",
				width,
				height,
				animated: (flags & 0x02) !== 0,
				carriesMetadata: (flags & 0x2c) !== 0,
				depth: "uchar",
				space: "srgb",
				hasAlpha: (flags & 0x10) !== 0
			};
		}
		if (type === "VP8 ") {
			if (size < 10 || data[body + 3] !== 0x9d || data[body + 4] !== 0x01 || data[body + 5] !== 0x2a) return null;
			const width = (data[body + 6] | data[body + 7] << 8) & 0x3fff;
			const height = (data[body + 8] | data[body + 9] << 8) & 0x3fff;
			if (width === 0 || height === 0) return null;
			return {
				mediaType: "image/webp",
				width,
				height,
				animated: false,
				carriesMetadata: false,
				depth: "uchar",
				space: "srgb",
				hasAlpha: false
			};
		}
		if (type === "VP8L") {
			if (size < 5 || data[body] !== 0x2f) return null;
			const bits = __phU32LE(data, body + 1);
			const width = (bits & 0x3fff) + 1;
			const height = (bits >>> 14 & 0x3fff) + 1;
			return {
				mediaType: "image/webp",
				width,
				height,
				animated: false,
				carriesMetadata: false,
				depth: "uchar",
				space: "srgb",
				hasAlpha: (bits >>> 28 & 0x01) === 1
			};
		}
		at = body + size + (size & 1);
	}
	return null;
}

/** GIF: 逻辑屏幕宽高；数一数图形控制扩展判断是否多帧、是否有透明色。 */
function __phParseGif(data) {
	const signature = __phAscii(data, 0, 6);
	if (signature !== "GIF87a" && signature !== "GIF89a") return null;
	if (data.length < 13) return null;
	const width = __phU16LE(data, 6);
	const height = __phU16LE(data, 8);
	if (width === 0 || height === 0) return null;
	let at = 13;
	const gctFlag = (data[10] & 0x80) !== 0;
	if (gctFlag) {
		const gctSize = 3 * (1 << ((data[10] & 0x07) + 1));
		if (at + gctSize > data.length) return null;
		at += gctSize;
	}
	let frames = 0;
	let hasAlpha = false;
	while (at < data.length) {
		const intro = data[at++];
		if (intro === 0x3b) break;
		if (intro === 0x21) {
			if (at >= data.length) break;
			const label = data[at++];
			if (label === 0xf9 && at + 5 <= data.length && data[at] === 0x04) {
				if ((data[at + 1] & 0x01) !== 0) hasAlpha = true;
			}
			while (at < data.length) {
				const sub = data[at++];
				if (sub === 0) break;
				at += sub;
			}
		} else if (intro === 0x2c) {
			frames += 1;
			if (at + 9 > data.length) break;
			const packed = data[at + 8];
			at += 9;
			if ((packed & 0x80) !== 0) at += 3 * (1 << ((packed & 0x07) + 1));
			if (at >= data.length) break;
			at += 1; // LZW minimum code size
			while (at < data.length) {
				const sub = data[at++];
				if (sub === 0) break;
				at += sub;
			}
		} else {
			break;
		}
	}
	return {
		mediaType: "image/gif",
		width,
		height,
		animated: frames > 1,
		carriesMetadata: false,
		depth: "uchar",
		space: "srgb",
		hasAlpha
	};
}

// 鸿蒙应用沙箱不允许 open('/data/storage/el2')：附件落盘时 ensureDurableHome()
// 会从 DSH_HOME 一路 fsync 到文件系统根，碰到沙箱边界就 EACCES，导致所有附件
// （普通文件也一样）在真正写文件前就失败。到不可访问的边界即停止；边界以下仍逐级 fsync。
async function __phEnsureDurableDirectory(path, boundary) {
	const target = resolve(path);
	const stop = resolve(boundary);
	await mkdir(target, { recursive: true, mode: 448 });
	await chmod(target, 448);
	let level = target;
	while (level !== stop) {
		const parent = dirname(level);
		try {
			await syncDirectory(parent);
		} catch (error) {
			if (error?.code === "EACCES" || error?.code === "EPERM") return;
			throw error;
		}
		if (parent === level) return;
		level = parent;
	}
}

function __phParseImageHeader(data) {
	if (!(data instanceof Uint8Array) || data.byteLength === 0) return null;
	return __phParsePng(data) ?? __phParseJpeg(data) ?? __phParseWebp(data) ?? __phParseGif(data);
}

async function __phImageHeaderFacts(data, limits) {
	let detected = null;
	try {
		detected = __phParseImageHeader(data);
	} catch (error) {
		detected = null;
	}
	if (detected === null) throw new AttachmentError("Unsupported or malformed image data.", "INVALID_IMAGE");
	if (limits?.maxPixels !== void 0 && detected.width * detected.height > limits.maxPixels) throw new AttachmentError("Image exceeds the configured decoded-pixel limit.", "IMAGE_TOO_MANY_PIXELS");
	if (limits?.maxDimension !== void 0 && Math.max(detected.width, detected.height) > limits.maxDimension) throw new AttachmentError("Image exceeds the configured per-side pixel limit.", "IMAGE_DIMENSION_TOO_LARGE");
	return detected;
}

probeImage = async function probeImage(data) {
	const addon = __phLoadImageAddon();
	if (addon !== null) {
		try {
			return await addon.probe(data);
		} catch (error) {
			throw __phMapAddonError(error, "INVALID_IMAGE");
		}
	}
	return __phImageHeaderFacts(data);
};

detectImage = async function detectImage(data, limits) {
	const addon = __phLoadImageAddon();
	if (addon !== null) {
		try {
			return await addon.decodeVerify(data, limits);
		} catch (error) {
			throw __phMapAddonError(error, "INVALID_IMAGE");
		}
	}
	return __phImageHeaderFacts(data, limits);
};

normalizeImage = async function normalizeImage(data, detected, policy) {
	const addon = __phLoadImageAddon();
	if (addon !== null) {
		if (__phCanPassThroughNormalization(detected, data.byteLength, policy)) {
			return {
				data,
				mediaType: detected.mediaType,
				width: detected.width,
				height: detected.height
			};
		}
		try {
			const { width, height } = __phInitialDimensions(detected, policy);
			const transformed = await addon.transform(data, {
				maxWidth: width,
				maxHeight: height,
				rotateExif: true,
				hasAlpha: Boolean(detected.hasAlpha),
				qualities: [85, 75, 60],
				maxBytes: policy.maxBytes
			});
			const verified = await detectImage(transformed.data);
			const expectedAlpha = detected.mediaType === "image/gif" ? void 0 : detected.hasAlpha;
			if (
				verified.mediaType !== transformed.mediaType ||
				verified.width !== transformed.width ||
				verified.height !== transformed.height ||
				verified.animated ||
				verified.carriesMetadata ||
				verified.depth !== "uchar" ||
				verified.space !== "srgb" ||
				!__phEncodedAlphaIsCompatible(expectedAlpha, verified)
			) {
				throw new AttachmentError(
					"Image normalization did not produce a single-frame 8-bit sRGB image with matching metadata.",
					"ATTACHMENT_WRITE_FAILED"
				);
			}
			return transformed;
		} catch (error) {
			throw __phMapAddonError(error, "ATTACHMENT_WRITE_FAILED");
		}
	}
	if (policy) {
		if (policy.maxBytes !== void 0 && data.byteLength > policy.maxBytes) {
			throw new AttachmentError("Image exceeds byte limit and HarmonyOS encoder is unavailable.", "ATTACHMENT_WRITE_FAILED");
		}
		if (policy.maxPixels !== void 0 && detected.width * detected.height > policy.maxPixels) {
			throw new AttachmentError("Image exceeds pixel limit and HarmonyOS encoder is unavailable.", "IMAGE_TOO_MANY_PIXELS");
		}
		if (policy.maxDimension !== void 0 && Math.max(detected.width, detected.height) > policy.maxDimension) {
			throw new AttachmentError("Image exceeds dimension limit and HarmonyOS encoder is unavailable.", "IMAGE_DIMENSION_TOO_LARGE");
		}
	}
	return {
		data,
		mediaType: detected.mediaType,
		width: detected.width,
		height: detected.height
	};
};

async function __phEncodeRequest(attachment, dimensions, hasAlpha, target) {
	const addon = __phLoadImageAddon();
	if (addon !== null) {
		const byWidth = attachment.ref.width >= attachment.ref.height;
		try {
			return await addon.transform(attachment.data, {
				maxWidth: byWidth ? dimensions.width : 0,
				maxHeight: byWidth ? 0 : dimensions.height,
				rotateExif: false,
				hasAlpha: Boolean(hasAlpha),
				qualities: [85, 75, 60],
				maxBytes: target.imageTargetBytes
			});
		} catch (error) {
			throw __phMapAddonError(error, "ATTACHMENT_WRITE_FAILED");
		}
	}
	// Without an encoder the retry loop cannot shrink the source.
	if (attachment.data.byteLength > target.maxImageBytes ||
		attachment.ref.width > target.width || attachment.ref.height > target.height) {
		throw new AttachmentError("Image exceeds request limits and the HarmonyOS encoder is unavailable.", "IMAGE_REQUEST_TOO_LARGE");
	}
	return {
		data: attachment.data,
		mediaType: attachment.ref.mediaType,
		width: attachment.ref.width,
		height: attachment.ref.height
	};
}

ensureDurableDirectory = __phEnsureDurableDirectory;
