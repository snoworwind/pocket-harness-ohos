'use strict';

const path = require('node:path');

function resolveAddonPath() {
  const defaultPath = path.join(__dirname, 'harmony_image.node');
  const override = process.env.PH_HARMONY_IMAGE_ADDON;
  if (!override || override.length === 0) {
    return defaultPath;
  }
  const allowOverride =
    process.env.NODE_ENV === 'test' ||
    process.env.PH_ALLOW_CUSTOM_IMAGE_ADDON === '1';
  if (!allowOverride) {
    return defaultPath;
  }
  if (override.includes('\0') || override.split(/[\\/]/).includes('..')) {
    throw new Error('Invalid PH_HARMONY_IMAGE_ADDON path');
  }
  const resolved = path.resolve(override);
  if (path.extname(resolved).toLowerCase() !== '.node') {
    throw new Error('PH_HARMONY_IMAGE_ADDON must point to a .node binary');
  }
  return resolved;
}

module.exports = require(resolveAddonPath());
