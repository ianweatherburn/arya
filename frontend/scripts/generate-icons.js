// scripts/generate-icons.js
//
// Rasterises public/favicon.svg into the PNG icons that iOS home-screen web
// apps and the web manifest require. SVG favicons are ignored by iOS for the
// home screen, so a real PNG (apple-touch-icon) is mandatory.
//
// Outputs into public/ so Vite copies them verbatim to the build root:
//   apple-touch-icon.png   180x180  (iOS home screen)
//   icon-192.png           192x192  (manifest / Android / Chrome)
//   icon-512.png           512x512  (manifest / PWA install)
//
// Run automatically before the Vite build (see package.json "build" script).

import sharp from 'sharp';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';

const here = dirname(fileURLToPath(import.meta.url));
const publicDir = join(here, '..', 'public');
const svgPath = join(publicDir, 'favicon.svg');

const targets = [
  { name: 'apple-touch-icon.png', size: 180 },
  { name: 'icon-192.png', size: 192 },
  { name: 'icon-512.png', size: 512 }
];

const svg = readFileSync(svgPath);

for (const { name, size } of targets) {
  // density high enough that the SVG renders crisply at the target size.
  await sharp(svg, { density: 384 })
    .resize(size, size)
    .png()
    .toFile(join(publicDir, name));
  console.log(`generated ${name} (${size}x${size})`);
}
