#!/usr/bin/env node
// Generates assets/watermark.svg and assets/watermark.png from one vector definition.
// Usage: node scripts/make_watermark.mjs [--check]
//   --check  verify committed assets match the generator output (no writes)
import { deflateSync } from 'node:zlib';
import { readFileSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const ASSETS = resolve(ROOT, 'assets');
const STROKE_WEIGHT = 0.072; // stroke radius as a fraction of cap height
const COLOR = '#ffffff';

function arc(cx, cy, rx, ry, a0, a1, steps = 20) {
  const pts = [];
  for (let i = 0; i <= steps; i++) {
    const t = ((a0 + ((a1 - a0) * i) / steps) * Math.PI) / 180;
    pts.push([cx + rx * Math.cos(t), cy + ry * Math.sin(t)]);
  }
  return pts;
}

function chain(...points) {
  const strokes = [];
  for (let i = 0; i < points.length - 1; i++) strokes.push([points[i], points[i + 1]]);
  return strokes;
}

// Glyph coordinates: x from 0..advance width, y from 0 (cap top) to 1 (baseline),
// measured in cap-height units. Lowercase letters live between ~0.26 and 1.
const GLYPHS = {
  K: { w: 0.66, strokes: [[[0.1, 0], [0.1, 1]], [[0.1, 0.52], [0.56, 0]], [[0.17, 0.45], [0.6, 1]]] },
  a: {
    w: 0.66,
    strokes: [
      ...chain(...arc(0.32, 0.63, 0.25, 0.37, 0, 360, 28)),
      [[0.57, 0.26], [0.57, 1]],
    ],
  },
  F: { w: 0.56, strokes: [[[0.1, 0], [0.1, 1]], [[0.1, 0], [0.52, 0]], [[0.1, 0.48], [0.45, 0.48]]] },
  i: { w: 0.2, strokes: [[[0.09, 0.26], [0.09, 1]], [[0.09, 0.08], [0.09, 0.081]]] },
  T: { w: 0.62, strokes: [[[0.02, 0], [0.6, 0]], [[0.31, 0], [0.31, 1]]] },
  V: { w: 0.66, strokes: [[[0.04, 0], [0.33, 1]], [[0.33, 1], [0.62, 0]]] },
  N: { w: 0.68, strokes: [[[0.09, 0], [0.09, 1]], [[0.09, 0], [0.59, 1]], [[0.59, 0], [0.59, 1]]] },
  A: { w: 0.66, strokes: [[[0.03, 1], [0.33, 0]], [[0.33, 0], [0.63, 1]], [[0.15, 0.68], [0.51, 0.68]]] },
  U: {
    w: 0.69,
    strokes: [
      [[0.09, 0], [0.09, 0.66]],
      ...chain(...arc(0.345, 0.66, 0.255, 0.255, 180, 0, 20)),
      [[0.6, 0.66], [0.6, 0]],
    ],
  },
  R: {
    w: 0.66,
    strokes: [
      [[0.09, 0], [0.09, 1]],
      [[0.09, 0], [0.34, 0]],
      ...chain(...arc(0.34, 0.26, 0.22, 0.26, -90, 90, 16)),
      [[0.34, 0.52], [0.09, 0.52]],
      [[0.33, 0.52], [0.6, 1]],
    ],
  },
  E: { w: 0.56, strokes: [[[0.09, 0], [0.09, 1]], [[0.09, 0], [0.5, 0]], [[0.09, 0.49], [0.43, 0.49]], [[0.09, 1], [0.52, 1]]] },
  ' ': { w: 0.28, strokes: [] },
};

function measure(text, size, tracking) {
  let w = 0;
  for (const ch of text) {
    if (!GLYPHS[ch]) throw new Error(`No glyph for character: ${JSON.stringify(ch)}`);
    w += (GLYPHS[ch].w + tracking) * size;
  }
  return w - tracking * size;
}

function buildLayout() {
  const mainText = 'KaFi TV';
  const subText = 'NATURE';
  const mainSize = 140;
  const mainTracking = 0.015;
  const subSize = 50;
  const subTracking = 0.2;
  const padX = 40;
  const padTop = 28;
  const gap = 40;
  const padBottom = 30;

  const mainW = measure(mainText, mainSize, mainTracking);
  const subW = measure(subText, subSize, subTracking);
  const width = Math.ceil(Math.max(mainW, subW) + padX * 2);
  const mainBaseline = padTop + mainSize;
  const subBaseline = mainBaseline + gap + subSize;
  const height = Math.ceil(subBaseline + padBottom);

  const all = [];
  const collect = (text, x, baseline, size, tracking, radius) => {
    let cursor = x;
    for (const ch of text) {
      const g = GLYPHS[ch];
      for (const [a, b] of g.strokes) {
        all.push({
          x1: cursor + a[0] * size,
          y1: baseline - size + a[1] * size,
          x2: cursor + b[0] * size,
          y2: baseline - size + b[1] * size,
          r: radius,
        });
      }
      cursor += (g.w + tracking) * size;
    }
  };
  collect(mainText, (width - mainW) / 2, mainBaseline, mainSize, mainTracking, STROKE_WEIGHT * mainSize);
  collect(subText, (width - subW) / 2, subBaseline, subSize, subTracking, STROKE_WEIGHT * subSize * 1.12);

  return { width, height, strokes: all };
}

function renderSvg({ width, height, strokes }) {
  const paths = strokes.map(({ x1, y1, x2, y2, r }) => {
    const pts = `M${x1.toFixed(2)} ${y1.toFixed(2)}L${x2.toFixed(2)} ${y2.toFixed(2)}`;
    return `  <path d="${pts}" stroke-width="${(r * 2).toFixed(2)}"/>`;
  });
  return [
    `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="0 0 ${width} ${height}" role="img" aria-label="KaFi TV NATURE">`,
    `  <g fill="none" stroke="${COLOR}" stroke-linecap="round" stroke-linejoin="round">`,
    ...paths,
    '  </g>',
    '</svg>',
    '',
  ].join('\n');
}

function distToSegment(px, py, s) {
  const dx = s.x2 - s.x1;
  const dy = s.y2 - s.y1;
  const len2 = dx * dx + dy * dy;
  let t = len2 === 0 ? 0 : ((px - s.x1) * dx + (py - s.y1) * dy) / len2;
  if (t < 0) t = 0;
  else if (t > 1) t = 1;
  const cx = s.x1 + t * dx;
  const cy = s.y1 + t * dy;
  return Math.hypot(px - cx, py - cy);
}

function renderPng({ width, height, strokes }) {
  const alpha = new Float32Array(width * height);
  const SS = 4;
  for (const s of strokes) {
    const r = s.r;
    const x0 = Math.max(0, Math.floor(Math.min(s.x1, s.x2) - r - 1));
    const x1 = Math.min(width - 1, Math.ceil(Math.max(s.x1, s.x2) + r + 1));
    const y0 = Math.max(0, Math.floor(Math.min(s.y1, s.y2) - r - 1));
    const y1 = Math.min(height - 1, Math.ceil(Math.max(s.y1, s.y2) + r + 1));
    for (let y = y0; y <= y1; y++) {
      for (let x = x0; x <= x1; x++) {
        let hits = 0;
        for (let sy = 0; sy < SS; sy++) {
          for (let sx = 0; sx < SS; sx++) {
            const px = x + (sx + 0.5) / SS;
            const py = y + (sy + 0.5) / SS;
            if (distToSegment(px, py, s) <= r) hits++;
          }
        }
        if (hits) {
          const cov = hits / (SS * SS);
          const idx = y * width + x;
          if (cov > alpha[idx]) alpha[idx] = cov;
        }
      }
    }
  }

  const raw = Buffer.alloc(height * (1 + width * 4));
  for (let y = 0; y < height; y++) {
    const row = y * (1 + width * 4);
    raw[row] = 0; // filter: none
    for (let x = 0; x < width; x++) {
      const o = row + 1 + x * 4;
      const a = Math.round(alpha[y * width + x] * 255);
      raw[o] = 255;
      raw[o + 1] = 255;
      raw[o + 2] = 255;
      raw[o + 3] = a;
    }
  }

  const crcTable = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    crcTable[n] = c >>> 0;
  }
  const crc32 = (buf) => {
    let c = 0xffffffff;
    for (const b of buf) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
    return (c ^ 0xffffffff) >>> 0;
  };
  const chunk = (type, data) => {
    const len = Buffer.alloc(4);
    len.writeUInt32BE(data.length);
    const body = Buffer.concat([Buffer.from(type, 'ascii'), data]);
    const crc = Buffer.alloc(4);
    crc.writeUInt32BE(crc32(body));
    return Buffer.concat([len, body, crc]);
  };

  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8; // bit depth
  ihdr[9] = 6; // RGBA
  ihdr[10] = 0;
  ihdr[11] = 0;
  ihdr[12] = 0;

  const signature = Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
  const idat = deflateSync(raw, { level: 9 });
  return Buffer.concat([
    signature,
    chunk('IHDR', ihdr),
    chunk('IDAT', idat),
    chunk('IEND', Buffer.alloc(0)),
  ]);
}

const layout = buildLayout();
const svg = renderSvg(layout);
const png = renderPng(layout);
const outputs = [
  [resolve(ASSETS, 'watermark.svg'), Buffer.from(svg, 'utf8')],
  [resolve(ASSETS, 'watermark.png'), png],
];

if (process.argv.includes('--check')) {
  let ok = true;
  for (const [file, expected] of outputs) {
    if (!existsSync(file)) {
      console.error(`missing: ${file}`);
      ok = false;
      continue;
    }
    if (!readFileSync(file).equals(expected)) {
      console.error(`out of date: ${file} (run: node scripts/make_watermark.mjs)`);
      ok = false;
    }
  }
  if (!ok) process.exit(1);
  console.log(`watermark assets match generator (${layout.width}x${layout.height})`);
} else {
  mkdirSync(ASSETS, { recursive: true });
  for (const [file, data] of outputs) writeFileSync(file, data);
  console.log(`wrote ${outputs.map(([f]) => f).join(', ')} (${layout.width}x${layout.height})`);
}
