// Original oesoll print. No edits to the vendored ascii.rest pieces or renderer.
import type { Frame, Meta } from "./ascii-rest/types.ts";

export const meta: Meta = {
  name: "oesoll ridge",
  category: "scenes",
  note: "a vermilion sun behind five printed ridges",
  cols: 256,
  rows: 64,
  fps: 0,
  ground: "#191919",
  palette: [
    "#676660",
    "#85847d",
    "#9f9d94",
    "#bbb9af",
    "#d3d1c5",
    "#eeebdd",
    "#fffbec",
    "#ff5126",
  ],
};

// Sample once per scene. The renderer reuses the print at every window size.
export default function ridge(): Frame {
  const clamp = (a: number) => Math.max(0, Math.min(1, a));
  const lerp = (a: number, b: number, u: number) => a + (b - a) * u;
  function hash(i: number, j: number) {
    let n = Math.imul(i, 374761393) + Math.imul(j, 668265263);
    n = Math.imul(n ^ (n >>> 13), 1274126177);
    return ((n ^ (n >>> 16)) >>> 0) / 4294967295;
  }
  function noise(x: number, y: number) {
    const a = Math.floor(x),
      b = Math.floor(y);
    const t = x - a,
      v = y - b;
    return lerp(
      lerp(hash(a, b), hash(a + 1, b), t),
      lerp(hash(a, b + 1), hash(a + 1, b + 1), t),
      v,
    );
  }
  function height(x: number, seed: number) {
    let amt = 0.09,
      freq = 8,
      h = 0;
    for (let i = 0; i < 7; i++) {
      h += amt * (noise(x * freq, seed + i) - 0.5);
      freq *= 2.12;
      amt *= 0.605;
    }
    return h;
  }
  // Outlines run from the far peaks to the nearest, nearly black ridge.
  const paths = [
    [
      0.49, 0.38, 0.49, 0.43, 0.4, 0.41, 0.36, 0.4, 0.42, 0.32, 0.5, 0.39, 0.46,
      0.46, 0.52, 0.44, 0.33, 0.32, 0.4, 0.32, 0.22,
    ],
    [
      0.6, 0.56, 0.44, 0.46, 0.33, 0.26, 0.17, 0.31, 0.42, 0.5, 0.55, 0.59,
      0.57, 0.52, 0.5, 0.49, 0.39, 0.45, 0.38, 0.43, 0.4,
    ],
    [
      0.18, 0.32, 0.35, 0.45, 0.47, 0.52, 0.61, 0.66, 0.67, 0.71, 0.64, 0.67,
      0.6, 0.65, 0.63, 0.58, 0.55, 0.46, 0.45, 0.34, 0.25,
    ],
    [
      0.39, 0.39, 0.51, 0.57, 0.55, 0.65, 0.69, 0.71, 0.78, 0.81, 0.82, 0.76,
      0.79, 0.68, 0.65, 0.55, 0.58, 0.59, 0.58, 0.49, 0.52,
    ],
    [
      0.55, 0.6, 0.63, 0.7, 0.69, 0.8, 0.79, 0.86, 0.91, 0.96, 0.89, 0.88, 0.83,
      0.82, 0.73, 0.71, 0.74, 0.69, 0.59, 0.56, 0.48,
    ],
  ];
  function mountain(path: number[], u: number, n: number) {
    const p = u * (path.length - 1);
    const i = Math.floor(p);
    return lerp(path[i], path[i + 1], p - i) + height(u, n * 14 + 31) * 1.5;
  }
  const terrain = Array.from({ length: 1001 }, (_, i) =>
    paths.map((p, n) => mountain(p, i / 1001, n)),
  );
  function ink(u: number, v: number, i: number, j: number) {
    const col = Math.round(u * 1000);
    const profile = terrain[col];
    let layer = profile.length - 1;
    while (layer >= 0 && profile[layer] > v) layer--;
    if (layer < 0) return 0;
    const depth = v - profile[layer];
    const x =
      u +
      0.022 * noise(u * 18, v * 12) -
      0.087 * depth +
      0.009 * noise(u * 54, v * 25);
    const r = Math.min(1000, col + 9),
      l = Math.max(0, col - 9);
    const slope = terrain[r][layer] - terrain[l][layer];
    const cut =
      (noise(x * 85, v * 6) - 0.5) * 0.36 +
      (noise(x * 165, v * 21) - 0.5) * 0.24;
    const grain = (hash(i, j) - 0.5) * 0.36;
    const fog = Math.max(0, 1 - depth * 4.3);
    let shade =
      [0.56, 0.76, 0.53, 0.34, 0.11][layer] + cut - slope * 2.8 + grain;
    if (layer < 3) shade += depth * 0.35;
    if (layer > 0) shade *= 0.26 + 0.74 * fog;
    if (layer === 4) shade *= Math.max(0, 0.8 - depth * 3.6);
    return clamp(shade);
  }
  const glyphs = "  .:;-~=+!*%$#@";

  // Keep the sun above the home greeting and taper the foothills before the composer.
  const band = 0.76;
  const { cols, rows } = meta;
  const colors = new Uint8Array(cols * rows);
  const lines: string[] = [];
  for (let j = 0; j < rows; ++j) {
    let line = "";
    for (let i = 0; i < cols; ++i) {
      const u = (i + 0.5) / cols,
        v = (j + 0.5) / (rows * band);
      const sky = v < Math.min(...terrain[Math.round(u * 1000)]);
      const sun = sky && ((u - 0.647) / band) ** 2 + ((v - 0.408) / 2) ** 2 < 0.142 ** 2;
      const value = sky ? 0 : ink(u, v, i, j);
      colors[j * cols + i] = sun
        ? 7
        : Math.round(6 * Math.min(1, 0.25 + value));
      line += sun ? "█" : glyphs[Math.round((glyphs.length - 1) * value)];
    }
    lines.push(line);
  }
  const print = lines.join("\n");
  return (_time, env) => {
    env?.color?.set(colors);
    return print;
  };
}
