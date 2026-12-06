'use strict';

const path = require('node:path');

const override = process.env.PH_HARMONY_IMAGE_ADDON;
const binaryPath = override && override.length > 0
  ? override
  : path.join(__dirname, 'harmony_image.node');

module.exports = require(binaryPath);
