// Writes the app icon, a pencil waveform in two speakers' colours, as an Icon Composer document: the paper as the
// document's fill and each speaker's bars as one SVG layer, wobbling from seeded noise as if drawn by hand.
// `node make-icon.mjs Transcribe/AppIcon.icon`; it replaces what Icon Composer changed in `icon.json`.
import { mkdirSync, writeFileSync } from 'node:fs';

const out = process.argv[2];

function mulberry32(seed) {
  return function () {
    seed |= 0; seed = (seed + 0x6D2B79F5) | 0;
    let t = Math.imul(seed ^ (seed >>> 15), 1 | seed);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function smoothNoise(seed) {
  const r = mulberry32(seed);
  const waves = [[0.011, 0.5], [0.027, 0.3], [0.063, 0.2]].map(([f, a]) => [f * (0.8 + 0.4 * r()), a, r() * Math.PI * 2]);
  return s => waves.reduce((sum, [f, a, p]) => sum + a * Math.sin(s * f + p), 0);
}

function resample(points, step) {
  const out = [points[0]];
  let carry = 0;
  for (let i = 1; i < points.length; i++) {
    const [x0, y0] = points[i - 1], [x1, y1] = points[i];
    const len = Math.hypot(x1 - x0, y1 - y0);
    let d = step - carry;
    while (d <= len) {
      const t = d / len;
      out.push([x0 + (x1 - x0) * t, y0 + (y1 - y0) * t]);
      d += step;
    }
    carry = len - (d - step);
  }
  const last = points[points.length - 1];
  if (Math.hypot(out[out.length - 1][0] - last[0], out[out.length - 1][1] - last[1]) > step * 0.3) out.push(last);
  return out;
}

function rotate(points, angle, cx = 512, cy = 512) {
  const c = Math.cos(angle), s = Math.sin(angle);
  return points.map(([x, y]) => [cx + (x - cx) * c - (y - cy) * s, cy + (x - cx) * s + (y - cy) * c]);
}

function wobble(points, amp, seed) {
  const pts = resample(points, 4);
  const n = smoothNoise(seed);
  let s = 0;
  return pts.map((p, i) => {
    const a = pts[Math.max(0, i - 1)], b = pts[Math.min(pts.length - 1, i + 1)];
    if (i) s += Math.hypot(p[0] - pts[i - 1][0], p[1] - pts[i - 1][1]);
    const len = Math.hypot(b[0] - a[0], b[1] - a[1]) || 1;
    const nx = -(b[1] - a[1]) / len, ny = (b[0] - a[0]) / len;
    const d = amp * n(s) * Math.min(1, s / 40);
    return [p[0] + nx * d, p[1] + ny * d];
  });
}

function slant(points, seed, degrees) {
  const r = mulberry32(seed);
  const cx = (points[0][0] + points[points.length - 1][0]) / 2, cy = (points[0][1] + points[points.length - 1][1]) / 2;
  return rotate(points, (r() * 2 - 1) * degrees * Math.PI / 180, cx, cy);
}

// A pencil line as one closed outline: a little heavier and lighter along the way, thinner and round at the ends.
function outline(points, { width, amp, seed, taper }) {
  const pts = wobble(points, amp, seed);
  const pressure = smoothNoise(seed + 101);
  const lengths = [0];
  for (let i = 1; i < pts.length; i++) lengths.push(lengths[i - 1] + Math.hypot(pts[i][0] - pts[i - 1][0], pts[i][1] - pts[i - 1][1]));
  const total = lengths[lengths.length - 1];
  const half = lengths.map((s, i) => {
    const t = Math.max(s, lengths[1]) / total, end = Math.min(1, t / 0.12, (1 - t) / 0.12);
    return width * (0.86 + 0.14 * pressure(i ? s : lengths[1])) * (1 - taper + taper * end) / 2;
  });
  const normal = i => {
    const a = pts[Math.max(0, i - 1)], b = pts[Math.min(pts.length - 1, i + 1)];
    const len = Math.hypot(b[0] - a[0], b[1] - a[1]);
    return [-(b[1] - a[1]) / len, (b[0] - a[0]) / len];
  };
  const left = pts.map((p, i) => { const [nx, ny] = normal(i); return [p[0] + nx * half[i], p[1] + ny * half[i]]; });
  const right = pts.map((p, i) => { const [nx, ny] = normal(i); return [p[0] - nx * half[i], p[1] - ny * half[i]]; });
  const cap = (i, from) => {
    const [nx, ny] = normal(i), a0 = Math.atan2(ny, nx) + from, out = [];
    for (let k = 1; k < 16; k++) { const a = a0 - (k / 16) * Math.PI; out.push([pts[i][0] + half[i] * Math.cos(a), pts[i][1] + half[i] * Math.sin(a)]); }
    return out;
  };
  const last = pts.length - 1;
  return [...left, ...cap(last, 0), ...right.reverse(), ...cap(0, Math.PI)];
}

// Seven bars between x 262 and 762 on the 1024-point canvas, the first three one speaker's, the rest the other's.
const r = mulberry32(95);
const bars = [];
for (let i = 0; i < 7; i++) {
  const x = 262 + i * (500 / 6);
  const envelope = 0.3 + 0.7 * Math.sin(Math.PI * (i + 0.5) / 7) ** 0.8;
  const h = 70 + (190 + r() * 250) * envelope;
  bars.push(outline(slant([[x, 512 - h / 2], [x, 512 + h / 2]], 95 + 29 + i, 2.5), { width: 58, amp: 3.5, seed: 96 + i, taper: 0.25 }));
}

const path = pts => 'M' + pts.map(([x, y]) => `${x.toFixed(1)} ${y.toFixed(1)}`).join('L') + 'Z';
const svg = (shapes, color) =>
  `<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">\n` +
  shapes.map(s => `  <path fill="${color}" d="${path(s)}"/>\n`).join('') + '</svg>\n';

const srgb = hex => 'srgb:' + [1, 3, 5].map(i => (parseInt(hex.slice(i, i + 2), 16) / 255).toFixed(5)).join(',') + ',1.00000';
const layer = (name, light, dark) => ({
  'fill-specializations': [{ value: { solid: srgb(light) } }, { appearance: 'dark', value: { solid: srgb(dark) } }],
  'image-name': `${name}.svg`,
  name,
});
const icon = {
  'fill-specializations': [
    { value: { 'automatic-gradient': srgb('#FAF9F6') } },
    { appearance: 'dark', value: { 'automatic-gradient': srgb('#2B2A26') } },
  ],
  groups: [{
    layers: [layer('first speaker', '#B5622B', '#E0925A'), layer('second speaker', '#4A8A63', '#7DBB8C')],
    shadow: { kind: 'neutral', opacity: 0.5 },
    translucency: { enabled: false, value: 0.5 },
  }],
  'supported-platforms': { squares: ['macOS'] },
};

mkdirSync(`${out}/Assets`, { recursive: true });
writeFileSync(`${out}/Assets/first speaker.svg`, svg(bars.slice(0, 3), '#B5622B'));
writeFileSync(`${out}/Assets/second speaker.svg`, svg(bars.slice(3), '#4A8A63'));
writeFileSync(`${out}/icon.json`, JSON.stringify(icon, null, 2) + '\n');
