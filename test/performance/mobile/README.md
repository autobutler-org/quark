# Mobile latency benchmark

A Playwright harness that measures what a phone sees when it opens Quark from far away (#4215, #5518). Headless
Chromium emulates a Pixel 7, and the harness runs against either a local Quark, optionally behind Toxiproxy with
one of #4215's network profiles, or any remote Quark URL.

Each run uses a fresh browser and measures:

| Metric                              | How                                                                                                                   |
| ----------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| First Photos visit, first screen    | `/photos` with an empty cache, until the last grid thumbnail arrives and none starts for 2 s                          |
| Return visit, first screen          | `/photos` again in a new tab of the same browser, so the HTTP cache is warm                                           |
| Requests sent on a return visit     | every request the return visit sent before it settled                                                                 |
| Open one photo, first image shown   | a tap on the first grid cell until the viewer's first image for it (its preview tier, or the original) arrives        |
| Open one photo, full original       | the same tap until `files/download` for that photo arrives                                                            |
| Bytes per photo opened              | every byte that arrived from the tap until the network was quiet for 2 s, the viewer's prefetch included              |
| Download 25 MB                      | a `fetch` of the seeded 25 MB file from the page, read to the end                                                     |
| Measured RTT                        | the median of ten sequential `GET /api/v1/auth/status` on a warm connection                                           |
| Measured bandwidth                  | what the 25 MB download achieved                                                                                      |

The report is the median of `--runs` runs (3 by default). All of it goes through the same path the browser uses,
so behind Toxiproxy the RTT and bandwidth confirm the profile took effect.

## Prerequisites

- Node (the version in the repository's `.nvmrc`).
- Playwright and Chromium: `make test/perf/mobile/setup`.
- A Quark that serves the web app itself: a release binary, or `make build/frontend/web` before
  `make build/backend`. The Flutter dev server (`make serve/frontend`) is not what a phone loads.
- For a profile: `toxiproxy-server` running (`brew install toxiproxy`, or a release binary from
  [Shopify/toxiproxy](https://github.com/Shopify/toxiproxy)). Run it on the host, not in Docker, so it can reach
  a Quark on `127.0.0.1`.

## Local

```bash
make test/perf/mobile                                   # straight at http://127.0.0.1:8080
make test/perf/mobile MOBILE_BENCH_ARGS="--profile lte" # behind Toxiproxy, CA to Ohio LTE
```

A Quark that has not been set up yet is set up with the account `test/performance/test.sh` uses (`perf`, and the
auth key in `lib.mjs`). The profiles are #4215's:

| `--profile` | Round trip | Down / up         |
| ----------- | ---------- | ----------------- |
| `lan`       | 2 ms       | uncapped          |
| `wifi`      | 70 ms      | 25 / 20 Mbps      |
| `lte`       | 120 ms     | 9 / 3 Mbps        |
| `weak`      | 300 ms     | 1.6 / 1.6 Mbps    |

Toxiproxy adds half the round trip in each direction and caps the bandwidth at the TCP level, so HTTPS passes
through untouched. The proxy listens on `127.0.0.1:28080` (`--proxy-listen`) and is removed when the run ends.

## Remote

Point it at any Quark the machine can reach: a DigitalOcean Droplet, or a home Quark over tailnet.

```bash
QUARK_USERNAME=me QUARK_AUTH_KEY=... \
  make test/perf/mobile MOBILE_BENCH_ARGS="--target-url https://quark.example.ts.net"
```

`quark auth-key --host <url> -u <name>` turns an account's password into its auth key. Self-signed certificates
are accepted. Seeding uploads about 400 MB, so over a slow link seed once and pass `--skip-seed` after that.

## Seeding

Before measuring, the harness uploads #4215's library under `mobile-bench/` and waits until the Photos listing
holds every photo and each one's `sm`, `md` and `lg` thumbnails exist:

- 150 JPEGs of 4032x3024, about 2.5 MB each, drawn by Chromium from a seeded PRNG
  (`mobile-bench/photos/IMG_0001.jpg`…),
- 40 Markdown notes (`mobile-bench/notes/`),
- one 25 MB file of random bytes (`mobile-bench/download-25mb.bin`).

The files are the same bytes on every run, and the photos are cached in `<out>/seed/`. A rerun's uploads are
recognized as files the Quark already holds and change nothing. If the account's photo folders setting leaves
`mobile-bench/` out, seeding stops and says so.

## Flags

```text
--target-url <url>     Quark to measure (default http://127.0.0.1:8080)
--profile <name>       lan, wifi, lte or weak, through Toxiproxy
--toxiproxy-url <url>  Toxiproxy's API (default http://127.0.0.1:8474)
--proxy-listen <addr>  Where the proxy listens (default 127.0.0.1:28080)
--runs <n>             Measured runs; the report takes the median (default 3)
--out <dir>            Where results go (default test-results/performance/mobile)
--username <name>      Account (default $QUARK_USERNAME or perf)
--auth-key <key>       Its auth key (default $QUARK_AUTH_KEY, or the fresh-setup key)
--skip-seed            Measure what the Quark already holds
--storage-state <file> A signed-in browser's Playwright storage state, instead of the API sign-in
--photo-tap <x,y>      Where to tap to open a photo (default: the first grid cell)
```

`node test/performance/mobile/bench.mjs --help` prints the same list.

The harness signs the browser in through the API, which leaves the session cookie, and tells the web app it holds
a cookie session. If the app ever stops picking that up, every screen times out naming `--storage-state`: save one
from a browser signed in by hand (`npx playwright codegen --device "Pixel 7" --save-storage=state.json <url>`) and
pass it.

If the tap opens no photo, for instance because the layout moved, the harness opens the first photo on screen by
its `/view/...` link instead, which also boots the app, and records `"photoOpenMethod": "deep-link"` in the JSON.
Pass `--photo-tap` to put the tap back on a grid cell.

## Output

Each run writes `<out>/mobile-<profile or host>-<time>.json` and a `.md` next to it, and prints the Markdown. The
JSON holds every run's numbers under `runs` and the medians under `metrics`. To put several runs in one table,
one column each, as `autobutler-org/quark-project` keeps them in `engineering/benchmarks/`:

```bash
node test/performance/mobile/bench.mjs report test-results/performance/mobile/*.json
```

## Tests

`make test/perf/mobile/gate` runs `lib.test.mjs` with `node --test`: the flags, the profiles, the seed plan, the
statistics and the report. It needs no browser, no Quark and no `npm ci`, and CI runs it in `check-misc`.
