// Rasterise an SVG icon set to the 1-bit SIF1 table used by SupvanLabels.
//
//   node scripts/gen-icons.mjs lucide <lucide-static/package> <out.sif.z>
//   node scripts/gen-icons.mjs simple-icons <simple-icons/package> <out.sif.z>
//
// simple-icons: brand marks, filled shapes. Only icons with no per-icon licence
// (covered by the project's CC0) or an explicit CC0-1.0 are included; the rest
// carry their own terms (CC-BY-SA, custom) that don't fit an MIT repo. Tags are
// the brand title first, then its aliases.
//
// Uses the Chromium that Playwright drives, so anti-aliased coverage is the
// browser's; we threshold it at 50 % with no dithering. Strokes are widened at
// small sizes so no line is thinner than 2 dots (thermal heads lose hairlines).
//
// SIF1 layout (then raw-deflated, level 9):
//   "SIF1" | u8 nSizes | nSizes x u8 size | u32le nIcons
//   per icon: u8 nameLen | name | u16le tagsLen | tags (comma-separated) |
//             per size: ceil(size*size/8) bytes, row-major, MSB first
import { createRequire } from 'node:module';
const { chromium } = createRequire(import.meta.url)('playwright');   // global install; ESM import ignores NODE_PATH
import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';

const [kind, src, out] = process.argv.slice(2);
if (!['lucide', 'simple-icons'].includes(kind) || !src || !out) {
  console.error('usage: gen-icons.mjs lucide|simple-icons <package dir> <out.sif.z>'); process.exit(1);
}
const SIZES = [16, 24, 32, 48, 64, 88];
let tags = {}, names = [];
if (kind === 'lucide') {
  tags = JSON.parse(fs.readFileSync(path.join(src, 'tags.json'), 'utf8'));
  names = fs.readdirSync(path.join(src, 'icons')).filter(f => f.endsWith('.svg')).map(f => f.slice(0, -4)).sort();
} else {
  const data = JSON.parse(fs.readFileSync(path.join(src, 'data', 'simple-icons.json'), 'utf8'));
  const ok = data.filter(d => !d.license || d.license.type === 'CC0-1.0');
  console.error(`simple-icons: ${ok.length} of ${data.length} are CC0; skipping ${data.length - ok.length} with other licences`);
  for (const d of ok) {
    const a = d.aliases || {};
    const extra = [...(a.aka || []), ...Object.values(a.loc || {}), ...((a.dup || []).map(x => x.title))];
    tags[d.slug] = [d.title, ...extra].map(t => t.toLowerCase().replace(/,/g, ' '));
    names.push(d.slug);
  }
  names.sort();
}
const isLogo = kind === 'simple-icons';

const browser = await chromium.launch();
const page = await browser.newPage();
await page.setContent('<canvas id="c"></canvas>');

const chunks = [];
const head = Buffer.alloc(4 + 1 + SIZES.length + 4);
head.write('SIF1', 0, 'ascii'); head[4] = SIZES.length;
SIZES.forEach((s, i) => { head[5 + i] = s; });
head.writeUInt32LE(names.length, 5 + SIZES.length);
chunks.push(head);

for (let i = 0; i < names.length; i += 100) {
  const batch = names.slice(i, i + 100).map(n => [n, fs.readFileSync(path.join(src, 'icons', n + '.svg'), 'utf8')]);
  const result = await page.evaluate(async ({ batch, SIZES, isLogo }) => {
    const c = document.getElementById('c');
    const ctx = c.getContext('2d', { willReadFrequently: true });
    const out = [];
    for (const [name, svg] of batch) {
      const bitmaps = [];
      for (const size of SIZES) {
        const sw = Math.max(2, 48 / size);   // >= 2 dots on the head
        const s = isLogo ? svg.replace('<svg ', `<svg width="${size}" height="${size}" fill="#000" `) : svg.replace(/width="\d+"/, `width="${size}"`).replace(/height="\d+"/, `height="${size}"`)
                     .replace(/stroke-width="[\d.]+"/, `stroke-width="${sw}"`).replace(/currentColor/g, '#000');
        const img = new Image();
        img.src = 'data:image/svg+xml;base64,' + btoa(unescape(encodeURIComponent(s)));
        await img.decode();
        c.width = size; c.height = size;
        ctx.clearRect(0, 0, size, size);
        ctx.drawImage(img, 0, 0, size, size);
        const a = ctx.getImageData(0, 0, size, size).data;
        const bits = new Array(Math.ceil(size * size / 8)).fill(0);
        for (let p = 0; p < size * size; p++) if (a[p * 4 + 3] >= 128) bits[p >> 3] |= 0x80 >> (p & 7);
        bitmaps.push(bits);
      }
      out.push([name, bitmaps]);
    }
    return out;
  }, { batch, SIZES, isLogo });
  for (const [name, bitmaps] of result) {
    const n = Buffer.from(name, 'utf8');
    const t = Buffer.from((tags[name] || []).join(','), 'utf8');
    const h = Buffer.alloc(1 + n.length + 2 + t.length);
    h[0] = n.length; n.copy(h, 1); h.writeUInt16LE(t.length, 1 + n.length); t.copy(h, 3 + n.length);
    chunks.push(h, ...bitmaps.map(b => Buffer.from(b)));
  }
  process.stderr.write(`\r${Math.min(i + 100, names.length)}/${names.length}`);
}
await browser.close();
const raw = Buffer.concat(chunks);
fs.writeFileSync(out, zlib.deflateRawSync(raw, { level: 9 }));
console.error(`\n${names.length} icons, ${raw.length} bytes raw, ${fs.statSync(out).size} deflated -> ${out}`);
