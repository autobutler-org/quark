#!/usr/bin/env node
// The mobile latency benchmark (#5518, for #4215): headless Chromium as a
// Pixel 7 opens Photos, comes back to it, opens a photo and downloads 25 MB,
// against a local Quark (optionally behind Toxiproxy) or any remote one.
// Run with --help for usage, or see README.md.

import { access, mkdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";

import {
  DEFAULTS,
  PROFILES,
  SEED,
  USAGE,
  isGridThumbnail,
  median,
  noteText,
  parseCli,
  randomBytes,
  renderMarkdown,
  seedPlan,
  summarize,
  toxicsFor,
  viewerImagePath,
} from "./lib.mjs";

const SETUP_HINT = "run `make test/perf/mobile/setup` first (npm ci and the Chromium download)";
const PROXY_NAME = "quark-mobile-bench";
const SCREEN_TIMEOUT_MS = 180_000;
const SETTLE_TIMEOUT_MS = 10 * 60_000;

const log = (msg) => console.error(`[mobile-bench] ${msg}`);
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const encodePath = (p) => p.split("/").map(encodeURIComponent).join("/");
const bearer = (token) => ({ Authorization: `Bearer ${token}` });

async function main() {
  let opts;
  try {
    opts = parseCli(process.argv.slice(2), process.env);
  } catch (err) {
    console.error(`error: ${err.message}`);
    process.exit(2);
  }
  if (opts.command === "help") {
    process.stdout.write(USAGE);
    return;
  }
  if (opts.command === "report") {
    const results = await Promise.all(opts.files.map(async (f) => JSON.parse(await readFile(f, "utf8"))));
    process.stdout.write(renderMarkdown(results));
    return;
  }
  await run(opts);
}

async function loadPlaywright() {
  try {
    return await import("playwright");
  } catch {
    throw new Error(`Playwright is not installed: ${SETUP_HINT}`);
  }
}

async function run(opts) {
  const { chromium, devices, request } = await loadPlaywright();
  const device = devices[DEFAULTS.device];
  const api = await request.newContext({ baseURL: opts.targetUrl, ignoreHTTPSErrors: true });
  let browser;
  let proxy;
  try {
    await waitForQuark(api, opts.targetUrl);
    const token = await signIn(api, opts);
    browser = await chromium.launch().catch((err) => {
      throw new Error(`Chromium did not start (${err.message.split("\n")[0]}): ${SETUP_HINT}`);
    });
    if (!opts.skipSeed) await seed(api, token, browser, opts.out);
    proxy = opts.profile ? await startProxy(opts) : null;
    const baseUrl = proxy?.url ?? opts.targetUrl;

    const startedAt = new Date().toISOString();
    const runs = [];
    for (let i = 0; i < opts.runs; i++) {
      log(`run ${i + 1} of ${opts.runs} against ${baseUrl}`);
      runs.push(await measureRun(browser, device, baseUrl, opts));
    }
    const result = {
      tool: "quark-mobile-latency",
      schema: 1,
      startedAt,
      targetUrl: opts.targetUrl,
      baseUrl,
      profile: opts.profile,
      device: DEFAULTS.device,
      quietMs: DEFAULTS.quietMs,
      seed: SEED,
      runs,
      metrics: summarize(runs),
    };
    const markdown = renderMarkdown([result]);
    await mkdir(opts.out, { recursive: true });
    const stem = path.join(opts.out, `mobile-${opts.profile ?? new URL(opts.targetUrl).hostname}-${startedAt.replace(/[:.]/g, "-")}`);
    await writeFile(`${stem}.json`, JSON.stringify(result, null, 2) + "\n");
    await writeFile(`${stem}.md`, markdown);
    process.stdout.write(markdown);
    log(`wrote ${stem}.json and ${stem}.md`);
  } finally {
    await proxy?.stop();
    await browser?.close();
    await api.dispose();
  }
}

async function waitForQuark(api, targetUrl) {
  for (let i = 0; i < 30; i++) {
    const res = await api.get("/api/v1/auth/status", { failOnStatusCode: false }).catch(() => null);
    if (res?.ok()) return;
    await sleep(1000);
  }
  throw new Error(
    `no Quark answered at ${targetUrl}/api/v1/auth/status: start one (make watch/backend) or point --target-url at a running Quark`,
  );
}

// Signs in through the API, setting a fresh Quark up first with the same
// account test/performance/test.sh uses. Returns the session token.
async function signIn(api, opts) {
  const status = await (await api.get("/api/v1/auth/status")).json();
  const data = { username: opts.username, authKey: opts.authKey };
  if (status.setup !== true) {
    log(`setting up a fresh Quark with account ${opts.username}`);
    const res = await api.post("/api/v1/auth/setup", { data, failOnStatusCode: false });
    if (!res.ok()) throw new Error(`setting the Quark up failed (HTTP ${res.status()}): ${await res.text()}`);
  }
  const res = await api.post("/api/v1/auth/login", { data, failOnStatusCode: false });
  if (!res.ok()) {
    throw new Error(
      `signing in as ${opts.username} failed (HTTP ${res.status()}): pass --username and --auth-key (\`quark auth-key\` turns a password into one)`,
    );
  }
  return (await res.json()).token;
}

// Uploads the #4215 library under mobile-bench/ and waits until the Photos
// listing holds every photo and each one's grid thumbnails exist. The JPEGs
// are drawn by Chromium from a seeded PRNG and cached in <out>/seed, so a
// rerun uploads the same bytes, which the Quark recognizes and skips.
async function seed(api, token, browser, out) {
  const plan = seedPlan();
  const cacheDir = path.join(out, "seed");
  await mkdir(cacheDir, { recursive: true });
  const page = await browser.newPage();
  try {
    for (const [i, photo] of plan.photos.entries()) {
      const cached = path.join(cacheDir, photo.name);
      const exists = await access(cached).then(() => true, () => false);
      if (!exists) await writeFile(cached, await renderJpeg(page, photo.seed));
      await upload(api, token, photo.dir, photo.name, await readFile(cached), "image/jpeg");
      if ((i + 1) % 25 === 0) log(`seeded ${i + 1} of ${plan.photos.length} photos`);
    }
  } finally {
    await page.close();
  }
  for (const note of plan.notes) {
    await upload(api, token, note.dir, note.name, Buffer.from(noteText(note.seed)), "text/markdown");
  }
  const big = plan.bigFile;
  await upload(api, token, big.dir, big.name, Buffer.from(randomBytes(big.seed, SEED.bigFileBytes)), "application/octet-stream");
  log("seeded 40 notes and the 25 MB file; waiting for thumbnails");
  await settleThumbnails(api, token, plan);
}

// Draws photo [seed] as a 4032x3024 JPEG of about 2.5 MB: a smooth gradient
// with shapes, plus fine noise so it compresses like a camera photo.
async function renderJpeg(page, seed) {
  const base64 = await page.evaluate(
    async ({ seed, width, height }) => {
      let a = seed >>> 0;
      const rand = () => {
        a = (a + 0x6d2b79f5) >>> 0;
        let t = a;
        t = Math.imul(t ^ (t >>> 15), t | 1);
        t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
        return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
      };
      const canvas = new OffscreenCanvas(width, height);
      const ctx = canvas.getContext("2d");
      const gradient = ctx.createLinearGradient(0, 0, width, height);
      gradient.addColorStop(0, `hsl(${rand() * 360}, 60%, 55%)`);
      gradient.addColorStop(1, `hsl(${rand() * 360}, 50%, 35%)`);
      ctx.fillStyle = gradient;
      ctx.fillRect(0, 0, width, height);
      for (let i = 0; i < 40; i++) {
        ctx.fillStyle = `hsla(${rand() * 360}, 70%, ${30 + rand() * 50}%, 0.5)`;
        ctx.beginPath();
        ctx.arc(rand() * width, rand() * height, 100 + rand() * 600, 0, Math.PI * 2);
        ctx.fill();
      }
      const image = ctx.getImageData(0, 0, width, height);
      const px = image.data;
      for (let i = 0; i < px.length; i += 4) {
        const n = (rand() - 0.5) * 24;
        px[i] += n;
        px[i + 1] += n;
        px[i + 2] += n;
      }
      ctx.putImageData(image, 0, 0);
      const blob = await canvas.convertToBlob({ type: "image/jpeg", quality: 0.85 });
      const bytes = new Uint8Array(await blob.arrayBuffer());
      let binary = "";
      for (let i = 0; i < bytes.length; i += 0x8000) {
        binary += String.fromCharCode(...bytes.subarray(i, i + 0x8000));
      }
      return btoa(binary);
    },
    { seed, width: SEED.photoWidth, height: SEED.photoHeight },
  );
  return Buffer.from(base64, "base64");
}

async function upload(api, token, dir, name, buffer, mimeType) {
  const res = await api.post(`/api/v1/files/upload/${encodePath(dir)}`, {
    headers: bearer(token),
    multipart: { files: { name, mimeType, buffer } },
    failOnStatusCode: false,
    timeout: 0,
  });
  // 409: an earlier run left a file of that name, which is what a rerun wants.
  if (res.ok() || res.status() === 409) return;
  throw new Error(`uploading ${dir}/${name} failed (HTTP ${res.status()}): ${await res.text()}`);
}

async function settleThumbnails(api, token, plan) {
  const deadline = Date.now() + SETTLE_TIMEOUT_MS;
  const prefix = `${SEED.folder}/photos/`;
  let photos = [];
  while (photos.length < plan.photos.length) {
    if (Date.now() > deadline) {
      throw new Error(
        `Photos lists ${photos.length} of the ${plan.photos.length} seeded photos after 10 minutes: check that the account's photo folders setting includes ${SEED.folder}/`,
      );
    }
    photos = [];
    for (let offset = 0; ; offset += 200) {
      const res = await api.get(`/api/v1/photos?limit=200&offset=${offset}&q=IMG_`, {
        headers: bearer(token),
        failOnStatusCode: false,
      });
      if (!res.ok()) throw new Error(`listing photos failed (HTTP ${res.status()}): does the account have the Photos app?`);
      const page = await res.json();
      photos.push(...page.photos.filter((p) => p.relPath.startsWith(prefix)));
      if (page.photos.length < 200) break;
    }
    if (photos.length < plan.photos.length) await sleep(2000);
  }
  const pending = photos.flatMap((p) => ["sm", "md", "lg"].map((size) => ({ p, size })));
  const worker = async () => {
    for (let job = pending.shift(); job; job = pending.shift()) {
      const url = `/api/v1/thumbnails/${encodePath(job.p.relPath)}?size=${job.size}${job.p.serial ? `&serial=${job.p.serial}` : ""}`;
      for (;;) {
        const res = await api.get(url, { headers: bearer(token), failOnStatusCode: false });
        if (res.ok()) break;
        if (Date.now() > deadline) throw new Error(`thumbnail ${url} still answers HTTP ${res.status()} after 10 minutes`);
        await sleep(1000);
      }
    }
  };
  await Promise.all(Array.from({ length: 4 }, worker));
  log(`${photos.length} photos listed with thumbnails`);
}

// Puts Toxiproxy between the browser and the Quark with the profile's
// latency and bandwidth. TLS passes through untouched.
async function startProxy(opts) {
  const target = new URL(opts.targetUrl);
  const upstream = `${target.hostname}:${target.port || (target.protocol === "https:" ? 443 : 80)}`;
  const tp = (p, init) =>
    fetch(`${opts.toxiproxyUrl}${p}`, init).catch(() => {
      throw new Error(
        `Toxiproxy is not answering at ${opts.toxiproxyUrl}: start toxiproxy-server (brew install toxiproxy) or pass --toxiproxy-url`,
      );
    });
  const json = (method, body) => ({ method, headers: { "Content-Type": "application/json" }, body: JSON.stringify(body) });
  await tp(`/proxies/${PROXY_NAME}`, { method: "DELETE" });
  const created = await tp("/proxies", json("POST", { name: PROXY_NAME, listen: opts.proxyListen, upstream, enabled: true }));
  if (!created.ok) throw new Error(`Toxiproxy refused the proxy on ${opts.proxyListen} (HTTP ${created.status}): ${await created.text()}`);
  for (const toxic of toxicsFor(opts.profile)) {
    const res = await tp(`/proxies/${PROXY_NAME}/toxics`, json("POST", { ...toxic, toxicity: 1 }));
    if (!res.ok) throw new Error(`Toxiproxy refused toxic ${toxic.name} (HTTP ${res.status}): ${await res.text()}`);
  }
  log(`Toxiproxy ${PROFILES[opts.profile].label}: ${opts.proxyListen} -> ${upstream}`);
  return {
    url: `${target.protocol}//${opts.proxyListen}`,
    stop: () => tp(`/proxies/${PROXY_NAME}`, { method: "DELETE" }),
  };
}

// One measured run in a fresh browser context, so the first visit starts
// with an empty cache and the return visit reuses what it cached.
async function measureRun(browser, device, baseUrl, opts) {
  const context = await browser.newContext({
    ...device,
    baseURL: baseUrl,
    ignoreHTTPSErrors: true,
    storageState: opts.storageState ?? undefined,
  });
  try {
    if (!opts.storageState) await signInBrowser(context, opts);
    const first = await context.newPage();
    const firstVisit = await measureScreen(first, baseUrl);
    await first.close();
    const page = await context.newPage();
    const returnVisit = await measureScreen(page, baseUrl);
    const open = await measurePhotoOpen(page, opts, returnVisit.firstPhoto);
    const network = await measureNetwork(page);
    return {
      firstVisitMs: firstVisit.ms,
      firstVisitThumbnails: firstVisit.thumbnails,
      returnVisitMs: returnVisit.ms,
      returnVisitRequests: returnVisit.requests,
      ...open,
      ...network,
    };
  } finally {
    await context.close();
  }
}

// The API sign-in leaves the HttpOnly session cookie in the context. The web
// app keeps the session in that cookie and only remembers that it has one:
// a bare token in session_token is attributed to the Quark that served the
// page and turned into its cookie marker (AppSettings.load).
async function signInBrowser(context, opts) {
  const res = await context.request.post("/api/v1/auth/login", {
    data: { username: opts.username, authKey: opts.authKey },
    failOnStatusCode: false,
  });
  if (!res.ok()) throw new Error(`browser sign-in as ${opts.username} failed (HTTP ${res.status()})`);
  await context.addInitScript(() => {
    if (localStorage.getItem("flutter.session_token") === null) {
      localStorage.setItem("flutter.session_token", JSON.stringify("cookie-session"));
      localStorage.setItem("flutter.hasAcceptedTerms", "true");
    }
  });
}

// Loads Photos and times it to the last grid thumbnail of the first screen:
// done once a thumbnail has arrived, none is in flight and no new one has
// started for quietMs.
async function measureScreen(page, baseUrl) {
  let requests = 0;
  let thumbnails = 0;
  let inFlight = 0;
  let lastThumbnailAt = null;
  let lastActivity = Date.now();
  let firstPhoto = null;
  const onRequest = (req) => {
    requests++;
    if (!isGridThumbnail(req.url())) return;
    inFlight++;
    lastActivity = Date.now();
    firstPhoto ??= decodeURIComponent(new URL(req.url()).pathname.slice("/api/v1/thumbnails/".length));
  };
  const onDone = (failed) => (req) => {
    if (!isGridThumbnail(req.url())) return;
    inFlight--;
    lastActivity = Date.now();
    if (!failed) {
      thumbnails++;
      lastThumbnailAt = lastActivity;
    }
  };
  const onFinished = onDone(false);
  const onFailed = onDone(true);
  page.on("request", onRequest);
  page.on("requestfinished", onFinished);
  page.on("requestfailed", onFailed);
  const start = Date.now();
  await page.goto(`${baseUrl}/photos`, { waitUntil: "commit" });
  await waitUntil(
    () => thumbnails > 0 && inFlight === 0 && Date.now() - lastActivity >= DEFAULTS.quietMs,
    SCREEN_TIMEOUT_MS,
    `no photo thumbnails loaded within ${SCREEN_TIMEOUT_MS / 1000} s at ${baseUrl}/photos: if the page is not signed in, pass --storage-state from a signed-in browser`,
  );
  page.off("request", onRequest);
  page.off("requestfinished", onFinished);
  page.off("requestfailed", onFailed);
  return { ms: lastThumbnailAt - start, thumbnails, requests, firstPhoto };
}

// Taps the first grid cell and times the viewer to its first image (the
// preview tier, where the Quark has one) and to the full original, counting
// every byte that arrives until the network is quiet, prefetch included. If
// the tap opens nothing, falls back to the /view deep link for the first
// photo on screen, which also boots the app, and says so in photoOpenMethod.
async function measurePhotoOpen(page, opts, firstPhoto) {
  let opened = null;
  let firstImageAt = null;
  let originalAt = null;
  let bytes = 0;
  let lastActivity = Date.now();
  const sizes = [];
  const onFinished = (req) => {
    lastActivity = Date.now();
    sizes.push(
      req.sizes().then(
        (s) => (bytes += s.responseBodySize + s.responseHeadersSize),
        () => {},
      ),
    );
    const image = viewerImagePath(req.url());
    if (!image) return;
    opened ??= image.path;
    if (image.path !== opened) return;
    firstImageAt ??= lastActivity;
    if (image.kind === "original") originalAt ??= lastActivity;
  };
  page.on("requestfinished", onFinished);
  const viewport = page.viewportSize();
  const tap = opts.photoTap ?? { x: Math.round(viewport.width / 8), y: Math.round(viewport.height * 0.3) };
  let method = "tap";
  let start = Date.now();
  await page.touchscreen.tap(tap.x, tap.y);
  const tapped = await waitUntil(() => opened !== null, 10_000, null);
  if (!tapped) {
    if (!firstPhoto) throw new Error("the tap opened no photo and no thumbnail named one to deep-link: pass --photo-tap x,y");
    log(`the tap at ${tap.x},${tap.y} opened no photo; using the /view deep link (pass --photo-tap to fix)`);
    method = "deep-link";
    bytes = 0;
    start = Date.now();
    await page.goto(`/view/${encodePath(firstPhoto)}`, { waitUntil: "commit" });
  }
  await waitUntil(
    () => originalAt !== null && Date.now() - lastActivity >= DEFAULTS.quietMs,
    SCREEN_TIMEOUT_MS,
    `the photo viewer did not finish loading the original within ${SCREEN_TIMEOUT_MS / 1000} s`,
  );
  page.off("requestfinished", onFinished);
  await Promise.all(sizes);
  return {
    photoOpenMethod: method,
    photoOpenFirstImageMs: firstImageAt - start,
    photoOpenOriginalMs: originalAt - start,
    photoOpenBytes: bytes,
  };
}

// RTT is the median of ten sequential status requests on a warm connection;
// bandwidth is what the 25 MB download achieved. Both run in the page, over
// the same path (and proxy) as everything else.
async function measureNetwork(page) {
  const bigFile = `${SEED.folder}/${seedPlan().bigFile.name}`;
  const { rtts, download } = await page.evaluate(async (bigFile) => {
    const rtts = [];
    for (let i = 0; i < 11; i++) {
      const t0 = performance.now();
      await (await fetch("/api/v1/auth/status", { cache: "no-store" })).text();
      if (i > 0) rtts.push(performance.now() - t0);
    }
    const t0 = performance.now();
    const res = await fetch(`/api/v1/files/download?filePath=${encodeURIComponent(bigFile)}`, {
      cache: "no-store",
      credentials: "include",
    });
    if (!res.ok) return { rtts, download: { status: res.status } };
    const reader = res.body.getReader();
    let bytes = 0;
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      bytes += value.length;
    }
    return { rtts, download: { ms: performance.now() - t0, bytes } };
  }, bigFile);
  if (download.status) log(`downloading ${bigFile} answered HTTP ${download.status}; seed first (drop --skip-seed)`);
  return {
    rttMs: median(rtts),
    downloadMs: download.ms ?? null,
    downloadBytes: download.bytes ?? null,
    bandwidthMbps: download.ms ? (download.bytes * 8) / (download.ms * 1000) : null,
  };
}

// Polls [done] every 50 ms. On timeout, throws [message], or returns false
// when there is none.
async function waitUntil(done, timeoutMs, message) {
  const deadline = Date.now() + timeoutMs;
  while (!done()) {
    if (Date.now() > deadline) {
      if (message === null) return false;
      throw new Error(message);
    }
    await sleep(50);
  }
  return true;
}

main().catch((err) => {
  console.error(`error: ${err.message}`);
  process.exit(1);
});
