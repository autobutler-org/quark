// The parts of the mobile latency benchmark that need no browser and no
// Quark: argument parsing, the network profiles, the seed plan, the run
// statistics and the report. bench.mjs drives Playwright with them, and
// lib.test.mjs tests them in CI without installing anything.

import { parseArgs } from "node:util";

// The network profiles #4215 measured, as Toxiproxy reproduces them: half the
// round trip is added in each direction, and a bandwidth cap of N Mbps is a
// rate of N * 125 KB/s (Toxiproxy's unit is KB/s, with 1 KB = 1000 bytes).
export const PROFILES = {
  lan: { label: "LAN (2 ms)", rttMs: 2 },
  wifi: {
    label: "CA to Ohio Wi-Fi (70 ms, 25/20 Mbps)",
    rttMs: 70,
    downMbps: 25,
    upMbps: 20,
  },
  lte: {
    label: "CA to Ohio LTE (120 ms, 9/3 Mbps)",
    rttMs: 120,
    downMbps: 9,
    upMbps: 3,
  },
  weak: {
    label: "weak cell (300 ms, 1.6 Mbps)",
    rttMs: 300,
    downMbps: 1.6,
    upMbps: 1.6,
  },
};

// The library #4215 measured: 150 phone-sized JPEGs, 40 notes and one 25 MB
// file, all under one folder so a run never touches anything else.
export const SEED = {
  folder: "mobile-bench",
  photoCount: 150,
  photoWidth: 4032,
  photoHeight: 3024,
  noteCount: 40,
  bigFileBytes: 25 * 1000 * 1000,
};

export const DEFAULTS = {
  targetUrl: "http://127.0.0.1:8080",
  toxiproxyUrl: "http://127.0.0.1:8474",
  proxyListen: "127.0.0.1:28080",
  runs: 3,
  out: "test-results/performance/mobile",
  username: "perf",
  // The fixed key test/performance/test.sh sets a fresh Quark up with.
  authKey: "cGVyZi1hdXRoLWtleS1wZXJmLWF1dGgta2V5LXBlcmY=",
  device: "Pixel 7",
  // How long the network must stay quiet before a screen counts as loaded.
  quietMs: 2000,
};

export const USAGE = `Usage:
  node bench.mjs [options]              run the benchmark, write JSON and Markdown
  node bench.mjs report <result.json>…  print one Markdown table for several runs

Options:
  --target-url <url>     Quark to measure (default ${DEFAULTS.targetUrl}).
                         A remote URL works too: a Droplet, or a home Quark over tailnet.
  --profile <name>       Put Toxiproxy between the phone and the Quark with a #4215
                         profile: ${Object.keys(PROFILES).join(", ")}. Needs toxiproxy-server.
  --toxiproxy-url <url>  Toxiproxy's API (default ${DEFAULTS.toxiproxyUrl}).
  --proxy-listen <addr>  Where the proxy listens (default ${DEFAULTS.proxyListen}).
  --runs <n>             Measured runs, each in a fresh browser; the report takes the
                         median (default ${DEFAULTS.runs}).
  --out <dir>            Where results go (default ${DEFAULTS.out}).
  --username <name>      Account to sign in as (default $QUARK_USERNAME or ${DEFAULTS.username}).
  --auth-key <key>       Its auth key (default $QUARK_AUTH_KEY, or the key a fresh local
                         Quark is set up with). \`quark auth-key\` turns a password into one.
  --skip-seed            Measure what the Quark already holds; upload nothing.
  --storage-state <file> Playwright storage state of a signed-in browser, used instead
                         of signing in through the API.
  --photo-tap <x,y>      Where to tap to open a photo, in CSS pixels (default: the
                         first grid cell).
  -h, --help             Show this help.
`;

/**
 * Parses the command line. Returns { command: "help" | "run" | "report", … }
 * and throws an Error whose message says what to fix.
 */
export function parseCli(argv, env = {}) {
  const { values, positionals } = parseArgs({
    args: argv,
    allowPositionals: true,
    options: {
      "target-url": { type: "string" },
      profile: { type: "string" },
      "toxiproxy-url": { type: "string" },
      "proxy-listen": { type: "string" },
      runs: { type: "string" },
      out: { type: "string" },
      username: { type: "string" },
      "auth-key": { type: "string" },
      "skip-seed": { type: "boolean" },
      "storage-state": { type: "string" },
      "photo-tap": { type: "string" },
      help: { type: "boolean", short: "h" },
    },
  });
  if (values.help) return { command: "help" };
  if (positionals[0] === "report") {
    if (positionals.length < 2) {
      throw new Error("report needs at least one result JSON file: node bench.mjs report <result.json>…");
    }
    return { command: "report", files: positionals.slice(1) };
  }
  if (positionals.length > 0) {
    throw new Error(`unknown argument "${positionals[0]}"; run with --help for usage`);
  }

  const targetUrl = normalizeUrl(values["target-url"] ?? env.QUARK_BASE_URL ?? DEFAULTS.targetUrl, "--target-url");
  const profile = values.profile;
  if (profile !== undefined && !(profile in PROFILES)) {
    throw new Error(`unknown --profile "${profile}"; pick one of ${Object.keys(PROFILES).join(", ")}`);
  }
  const runs = Number(values.runs ?? DEFAULTS.runs);
  if (!Number.isInteger(runs) || runs < 1) {
    throw new Error(`--runs must be a whole number of at least 1, not "${values.runs}"`);
  }
  let photoTap = null;
  if (values["photo-tap"] !== undefined) {
    const parts = values["photo-tap"].split(",").map(Number);
    if (parts.length !== 2 || parts.some((n) => !Number.isFinite(n))) {
      throw new Error(`--photo-tap takes x,y in CSS pixels, e.g. 60,200, not "${values["photo-tap"]}"`);
    }
    photoTap = { x: parts[0], y: parts[1] };
  }
  return {
    command: "run",
    targetUrl,
    profile: profile ?? null,
    toxiproxyUrl: normalizeUrl(values["toxiproxy-url"] ?? DEFAULTS.toxiproxyUrl, "--toxiproxy-url"),
    proxyListen: values["proxy-listen"] ?? DEFAULTS.proxyListen,
    runs,
    out: values.out ?? DEFAULTS.out,
    username: values.username ?? env.QUARK_USERNAME ?? DEFAULTS.username,
    authKey: values["auth-key"] ?? env.QUARK_AUTH_KEY ?? DEFAULTS.authKey,
    skipSeed: values["skip-seed"] ?? false,
    storageState: values["storage-state"] ?? null,
    photoTap,
  };
}

function normalizeUrl(raw, flag) {
  let url;
  try {
    url = new URL(raw);
  } catch {
    throw new Error(`${flag} must be a full URL such as https://quark.example:443, not "${raw}"`);
  }
  if (url.protocol !== "http:" && url.protocol !== "https:") {
    throw new Error(`${flag} must be http or https, not ${url.protocol}`);
  }
  return url.origin;
}

/** The Toxiproxy toxics that reproduce [profile]: latency, then bandwidth. */
export function toxicsFor(profile) {
  const p = PROFILES[profile];
  const half = p.rttMs / 2;
  const toxics = [
    { name: "latency_down", type: "latency", stream: "downstream", attributes: { latency: half, jitter: 0 } },
    { name: "latency_up", type: "latency", stream: "upstream", attributes: { latency: half, jitter: 0 } },
  ];
  if (p.downMbps) {
    toxics.push({ name: "bandwidth_down", type: "bandwidth", stream: "downstream", attributes: { rate: Math.round(p.downMbps * 125) } });
  }
  if (p.upMbps) {
    toxics.push({ name: "bandwidth_up", type: "bandwidth", stream: "upstream", attributes: { rate: Math.round(p.upMbps * 125) } });
  }
  return toxics;
}

/** A seeded PRNG (mulberry32), so every run seeds byte-identical files. */
export function seededRandom(seed) {
  let a = seed >>> 0;
  return () => {
    a = (a + 0x6d2b79f5) >>> 0;
    let t = a;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const pad = (n, width) => String(n).padStart(width, "0");

/** The files the seeder uploads, by folder, name and generator seed. */
export function seedPlan() {
  const photos = Array.from({ length: SEED.photoCount }, (_, i) => ({
    dir: `${SEED.folder}/photos`,
    name: `IMG_${pad(i + 1, 4)}.jpg`,
    seed: i + 1,
  }));
  const notes = Array.from({ length: SEED.noteCount }, (_, i) => ({
    dir: `${SEED.folder}/notes`,
    name: `note-${pad(i + 1, 2)}.md`,
    seed: 1000 + i + 1,
  }));
  return { photos, notes, bigFile: { dir: SEED.folder, name: "download-25mb.bin", seed: 9999 } };
}

const WORDS = ["quark", "photo", "trip", "garden", "list", "recipe", "meeting", "idea", "travel", "budget", "book", "music"];

/** The text of note [i]: a heading and a few deterministic paragraphs. */
export function noteText(seed) {
  const rand = seededRandom(seed);
  const word = () => WORDS[Math.floor(rand() * WORDS.length)];
  const lines = [`# Note ${seed - 1000}`, ""];
  for (let p = 0; p < 4; p++) {
    lines.push(Array.from({ length: 40 }, word).join(" ") + ".", "");
  }
  return lines.join("\n");
}

/** [bytes] deterministic pseudo-random bytes, so compression cannot shrink a download. */
export function randomBytes(seed, bytes) {
  const rand = seededRandom(seed);
  const out = new Uint8Array(bytes);
  for (let i = 0; i < bytes; i += 4) {
    const v = (rand() * 4294967296) >>> 0;
    out[i] = v & 0xff;
    if (i + 1 < bytes) out[i + 1] = (v >>> 8) & 0xff;
    if (i + 2 < bytes) out[i + 2] = (v >>> 16) & 0xff;
    if (i + 3 < bytes) out[i + 3] = v >>> 24;
  }
  return out;
}

/** Whether [url] is a grid thumbnail request (not the viewer's preview tier). */
export function isGridThumbnail(url) {
  const u = new URL(url);
  return u.pathname.startsWith("/api/v1/thumbnails/") && u.searchParams.get("size") !== "preview";
}

/**
 * The files-relative path of the photo an image request in the viewer is for,
 * or null for any other request: the original (files/download) or its preview
 * tier (thumbnails?size=preview).
 */
export function viewerImagePath(url) {
  const u = new URL(url);
  if (u.pathname === "/api/v1/files/download") {
    return { path: u.searchParams.get("filePath"), kind: "original" };
  }
  if (u.pathname.startsWith("/api/v1/thumbnails/") && u.searchParams.get("size") === "preview") {
    return { path: decodeURIComponent(u.pathname.slice("/api/v1/thumbnails/".length)), kind: "preview" };
  }
  return null;
}

export function median(values) {
  const xs = values.filter((v) => typeof v === "number" && Number.isFinite(v)).sort((a, b) => a - b);
  if (xs.length === 0) return null;
  const mid = Math.floor(xs.length / 2);
  return xs.length % 2 ? xs[mid] : (xs[mid - 1] + xs[mid]) / 2;
}

export const METRICS = [
  "firstVisitMs",
  "firstVisitThumbnails",
  "returnVisitMs",
  "returnVisitRequests",
  "photoOpenFirstImageMs",
  "photoOpenOriginalMs",
  "photoOpenBytes",
  "downloadMs",
  "rttMs",
  "bandwidthMbps",
];

/** The median of each metric across [runs]; a metric no run measured is null. */
export function summarize(runs) {
  return Object.fromEntries(METRICS.map((m) => [m, median(runs.map((r) => r[m]))]));
}

const seconds = (ms) => `${(ms / 1000).toFixed(2)} s`;
const ROWS = [
  ["First Photos visit, first screen", (m) => `${seconds(m.firstVisitMs)} (${m.firstVisitThumbnails} thumbnails)`, "firstVisitMs"],
  ["Return visit, first screen", (m) => seconds(m.returnVisitMs), "returnVisitMs"],
  ["Requests sent on a return visit", (m) => String(Math.round(m.returnVisitRequests)), "returnVisitRequests"],
  ["Open one photo, first image shown", (m) => seconds(m.photoOpenFirstImageMs), "photoOpenFirstImageMs"],
  ["Open one photo, full original", (m) => seconds(m.photoOpenOriginalMs), "photoOpenOriginalMs"],
  ["Bytes per photo opened (with prefetch)", (m) => `${(m.photoOpenBytes / 1e6).toFixed(1)} MB`, "photoOpenBytes"],
  ["Download 25 MB", (m) => seconds(m.downloadMs), "downloadMs"],
  ["Measured RTT", (m) => `${Math.round(m.rttMs)} ms`, "rttMs"],
  ["Measured bandwidth", (m) => `${m.bandwidthMbps.toFixed(1)} Mbps`, "bandwidthMbps"],
];

/** The column heading for one result: its profile, or the host it measured. */
export function columnLabel(result) {
  if (result.profile) return PROFILES[result.profile]?.label ?? result.profile;
  return new URL(result.baseUrl ?? result.targetUrl).host;
}

/**
 * One Markdown table of [results], one column per result, laid out like
 * #4215's table so it drops into quark-project engineering/benchmarks/.
 */
export function renderMarkdown(results) {
  const header = `| Measure | ${results.map(columnLabel).join(" | ")} |`;
  const rule = `| --- | ${results.map(() => "---").join(" | ")} |`;
  const rows = ROWS.map(([label, format, key]) => {
    const cells = results.map((r) => (r.metrics?.[key] == null ? "n/a" : format(r.metrics)));
    return `| ${label} | ${cells.join(" | ")} |`;
  });
  const notes = results.map(
    (r) => `- ${columnLabel(r)}: ${r.targetUrl}, ${r.device}, median of ${r.runs.length} run(s), ${r.startedAt}`,
  );
  return [header, rule, ...rows, "", ...notes, ""].join("\n");
}
