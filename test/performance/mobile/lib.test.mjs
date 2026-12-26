// Smoke tests for the mobile benchmark. They need no browser, no Quark and no
// npm install: make test/perf/mobile/gate runs them in CI.

import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

import {
  DEFAULTS,
  PROFILES,
  SEED,
  isGridThumbnail,
  median,
  noteText,
  parseCli,
  randomBytes,
  renderMarkdown,
  seedPlan,
  seededRandom,
  summarize,
  toxicsFor,
  viewerImagePath,
} from "./lib.mjs";

const BENCH = fileURLToPath(new URL("./bench.mjs", import.meta.url));

test("parseCli defaults to a local Quark with no proxy", () => {
  const opts = parseCli([]);
  assert.equal(opts.command, "run");
  assert.equal(opts.targetUrl, DEFAULTS.targetUrl);
  assert.equal(opts.profile, null);
  assert.equal(opts.runs, DEFAULTS.runs);
  assert.equal(opts.authKey, DEFAULTS.authKey);
});

test("parseCli takes a remote target and credentials from env", () => {
  const opts = parseCli(["--target-url", "https://quark.example.ts.net/photos"], {
    QUARK_USERNAME: "me",
    QUARK_AUTH_KEY: "k",
  });
  assert.equal(opts.targetUrl, "https://quark.example.ts.net");
  assert.equal(opts.username, "me");
  assert.equal(opts.authKey, "k");
});

test("parseCli rejects bad input with the fix in the message", () => {
  assert.throws(() => parseCli(["--profile", "5g"]), /pick one of lan, wifi, lte, weak/);
  assert.throws(() => parseCli(["--runs", "0"]), /at least 1/);
  assert.throws(() => parseCli(["--target-url", "quark.local"]), /full URL/);
  assert.throws(() => parseCli(["--target-url", "ftp://quark.local"]), /http or https/);
  assert.throws(() => parseCli(["--photo-tap", "10"]), /x,y/);
  assert.throws(() => parseCli(["report"]), /at least one result JSON/);
  assert.throws(() => parseCli(["bogus"]), /--help/);
});

test("parseCli parses help, report and photo-tap", () => {
  assert.deepEqual(parseCli(["-h"]), { command: "help" });
  assert.deepEqual(parseCli(["report", "a.json", "b.json"]), { command: "report", files: ["a.json", "b.json"] });
  assert.deepEqual(parseCli(["--photo-tap", "60,200"]).photoTap, { x: 60, y: 200 });
});

test("toxicsFor splits the round trip and converts Mbps to KB/s", () => {
  assert.deepEqual(
    toxicsFor("lte").map((t) => [t.name, t.attributes]),
    [
      ["latency_down", { latency: 60, jitter: 0 }],
      ["latency_up", { latency: 60, jitter: 0 }],
      ["bandwidth_down", { rate: 1125 }],
      ["bandwidth_up", { rate: 375 }],
    ],
  );
  // The LAN profile has no bandwidth cap.
  assert.deepEqual(toxicsFor("lan").map((t) => t.type), ["latency", "latency"]);
  for (const name of Object.keys(PROFILES)) assert.ok(toxicsFor(name).length >= 2);
});

test("the seed plan is the #4215 library and is deterministic", () => {
  const plan = seedPlan();
  assert.equal(plan.photos.length, 150);
  assert.equal(plan.notes.length, 40);
  assert.equal(new Set(plan.photos.map((p) => p.name)).size, 150);
  assert.equal(SEED.bigFileBytes, 25_000_000);
  assert.deepEqual(seedPlan(), plan);
  assert.equal(noteText(1001), noteText(1001));
  assert.notEqual(noteText(1001), noteText(1002));
  assert.deepEqual(randomBytes(7, 1001), randomBytes(7, 1001));
  assert.equal(randomBytes(7, 1001).length, 1001);
  const a = seededRandom(1);
  const b = seededRandom(1);
  for (let i = 0; i < 5; i++) assert.equal(a(), b());
});

test("request classification tells grid thumbnails from viewer images", () => {
  assert.ok(isGridThumbnail("http://q/api/v1/thumbnails/mobile-bench/photos/IMG_0001.jpg?size=lg&v=1.0"));
  assert.ok(!isGridThumbnail("http://q/api/v1/thumbnails/a.jpg?size=preview"));
  assert.ok(!isGridThumbnail("http://q/api/v1/photos?limit=50"));
  assert.deepEqual(viewerImagePath("http://q/api/v1/files/download?filePath=a%2Fb.jpg"), { path: "a/b.jpg", kind: "original" });
  assert.deepEqual(viewerImagePath("http://q/api/v1/thumbnails/a/b%20c.jpg?size=preview"), {
    path: "a/b c.jpg",
    kind: "preview",
  });
  assert.equal(viewerImagePath("http://q/api/v1/thumbnails/a.jpg?size=lg"), null);
});

test("median and summarize skip unmeasured values", () => {
  assert.equal(median([3, 1, 2]), 2);
  assert.equal(median([4, 1, 3, 2]), 2.5);
  assert.equal(median([null, undefined]), null);
  const s = summarize([{ firstVisitMs: 100 }, { firstVisitMs: 300, rttMs: 70 }]);
  assert.equal(s.firstVisitMs, 200);
  assert.equal(s.rttMs, 70);
  assert.equal(s.downloadMs, null);
});

test("renderMarkdown lays results out one column each", () => {
  const metrics = {
    firstVisitMs: 4100,
    firstVisitThumbnails: 28,
    returnVisitMs: 2200,
    returnVisitRequests: 57,
    photoOpenFirstImageMs: 400,
    photoOpenOriginalMs: 940,
    photoOpenBytes: 5_000_000,
    downloadMs: 8500,
    rttMs: 70.4,
    bandwidthMbps: 23.53,
  };
  const base = { device: "Pixel 7", runs: [{}], startedAt: "2026-12-25T00:00:00Z" };
  const md = renderMarkdown([
    { ...base, profile: "wifi", targetUrl: "http://127.0.0.1:8080", metrics },
    { ...base, profile: null, targetUrl: "https://quark.example.ts.net", metrics: { ...metrics, downloadMs: null } },
  ]);
  const lines = md.split("\n");
  assert.equal(lines[0], "| Measure | CA to Ohio Wi-Fi (70 ms, 25/20 Mbps) | quark.example.ts.net |");
  assert.equal(lines[1], "| --- | --- | --- |");
  assert.ok(md.includes("| First Photos visit, first screen | 4.10 s (28 thumbnails) | 4.10 s (28 thumbnails) |"));
  assert.ok(md.includes("| Requests sent on a return visit | 57 | 57 |"));
  assert.ok(md.includes("| Bytes per photo opened (with prefetch) | 5.0 MB | 5.0 MB |"));
  assert.ok(md.includes("| Download 25 MB | 8.50 s | n/a |"));
  assert.ok(md.includes("| Measured RTT | 70 ms | 70 ms |"));
  assert.ok(md.includes("| Measured bandwidth | 23.5 Mbps | 23.5 Mbps |"));
});

test("bench.mjs prints usage on --help without Playwright installed", () => {
  const out = execFileSync(process.execPath, [BENCH, "--help"], { encoding: "utf8" });
  assert.match(out, /--target-url/);
  assert.match(out, /--profile/);
});

test("bench.mjs exits non-zero with the fix on a bad flag", () => {
  assert.throws(
    () => execFileSync(process.execPath, [BENCH, "--profile", "5g"], { encoding: "utf8", stdio: "pipe" }),
    (err) => err.status === 2 && /pick one of/.test(err.stderr),
  );
});
