<!-- cspell:ignore autogroup cgnat controlplane ddns derp derper derpmap headscale homelab hotspot hotspots kickstarter localapi mdns natpmp netcheck netmap preshared restun starlink stun tailnet tailscaled tftpl tsnet tsnetbridge upnp wireguard -->

# Remote access that keeps working without Autobutler's server

**Status: Proposed** (#4451, parent #1582; related #1810, #4274, #4469). This pull request adds the design document
only and changes no app code. Nothing here is built until Brandon and James sign off on the
[open questions](#questions-for-brandon-and-james).

## The problem

Buyers of home hardware have been burned by cloud shutdowns. Helm shut down in December 2022 and customers lost
hosted backups. Western Digital switched off remote access for older My Cloud units in April 2022. Synology tried to
lock 2025 hardware to first-party drives. Any careful buyer will ask: *"What happens to my Quark if Autobutler
disappears?"* — and the product site and Kickstarter page need an honest answer that the software backs up.

Most of Quark's answer is already strong:

- Quark is open source, files live as ordinary files on the drive, and PostgreSQL runs on the box itself.
- On home Wi-Fi, nothing in the app or server contacts Autobutler. Files, photos, the password vault, chat,
  calendar, music, books, backups, and household handover all keep working forever.

**Remote access is the exception.** Today each Quark enrolls into its own household on a Headscale coordination
server that Autobutler operates (`https://quark.ts.autobutler.org`), and when a direct peer-to-peer connection
cannot punch through a firewall, traffic relays through Tailscale Inc.'s public DERP servers. If Autobutler's
server disappears, away-from-home access breaks.

This document answers six things:

1. Everything that depends on Autobutler's (and third-party) servers today, verified against `origin/main`.
2. What keeps working if those servers vanish, and for how long.
3. The real options for independence, their tradeoffs, and our recommended sequence.
4. Measured and reasoned latency and reliability costs, plus how this affects the dead UDP `3478` firewall rule
   (#4274) and the field measurement plan (#4469).
5. Plain, jargon-free steps for a non-technical household, and the migration path for devices already in the field.
6. Numbered follow-up build tickets with sizes and difficulty ratings.

## The answer in short

No single networking trick gives both *zero-setup CGNAT traversal* and *zero external servers forever*. Physics
requires at least one publicly reachable address when both the phone and the home router sit behind Carrier-Grade
NAT (CGNAT). The honest answer is a layered plan shipped in order:

1. **Publish a written wind-down commitment and the open server recipe first** (before launch): a guaranteed notice
   period, the sanitized Headscale + provisioning + embedded-DERP configuration published openly, and honest claims
   on `quark.autobutler.org`.
2. **Make the control server switchable and support Bring-Your-Own Tailnet (#1810):** persist remote-access mode
   and control URL in Quark settings, expose a clean admin switch in **Settings > Network**, fix custom-tailnet
   boot persistence, and let clients re-pair automatically when the control server changes.
3. **Pin the Quark's TLS certificate inside `tsnetbridge`:** close the `proxy.go` gap so even a community-run or
   third-party control server cannot impersonate a household's Quark.
4. **Add Direct WireGuard peer mode with home-Wi-Fi QR key exchange (Phase 2):** a true zero-server escape hatch
   for households whose ISP provides a reachable public IPv4 (or IPv6), with an upfront preflight check that tells
   CGNAT homes plainly why a helper server is required.
5. **Run `#4469`'s field measurements first, then close `#4274` decisively:** either turn on Headscale's embedded
   DERP + STUN on UDP `3478` (`verify_clients: true`) or remove the dead `3478` firewall rule from `iac` — and always
   ship embedded DERP + STUN enabled in the self-hosted reference recipe so independent operators have zero
   Tailscale Inc. dependency too.

## What depends on Autobutler's servers today

All references below are verified against `origin/main`:

```mermaid
flowchart TB
    phone["Phone or Linux app (packages/tailnet_flutter)"]
    bridge["Embedded tsnetbridge (127.0.0.1 proxy + TLS 1.3 X25519MLKEM768)"]
    quark["Quark appliance (quark serve on HTTPS :443, self-signed cert)"]
    tailscaled["Host tailscaled daemon (UDP 41641, /run/tailscale/tailscaled.sock)"]
    autobutler["Autobutler VM: quark.ts.autobutler.org (Headscale + /provision)"]
    derp["Tailscale Inc. public DERP and STUN servers (derpmap.tailscale.com)"]

    phone --> bridge
    bridge -. "WireGuard direct UDP (when hole-punch succeeds)" .-> tailscaled
    bridge -. "Control plane: register, fetch peer keys and netmap" .-> autobutler
    tailscaled -. "Control plane + /provision auth keys" .-> autobutler
    bridge -. "STUN NAT discovery and fallback relay" .-> derp
    tailscaled -. "STUN NAT discovery and fallback relay" .-> derp
    tailscaled --> quark
```

> Note: `docs/architecture/system-context.md` and `docs/architecture/data.md` still describe the older in-process
> `tsnet` server node under `pkg/util/remoteutil`. On `origin/main`, #4605 (#4685) moved server-side remote access
> to `internal/settings/remote.go` and `internal/settings/localapi.go`, talking to the host's `tailscaled` daemon
> over its LocalAPI Unix socket (`/run/tailscale/tailscaled.sock`). Only native clients (iOS, Android, Linux desktop)
> run embedded `tsnet` via `packages/tailnet_flutter/cmd/tsnetbridge/`.

### Dependency inventory

| Component | Who operates it today | Where it lives in code | Needed on home Wi-Fi? | Needed away from home? |
| --- | --- | --- | --- | --- |
| **Coordination server** (`https://quark.ts.autobutler.org`) | **Autobutler** (Headscale VM, one user per Quark, static `autogroup:self` grant, #2320, #2358) | `internal/settings/remote.go:28` (`defaultControlURL`), `internal/settings/remote.go:929` (`startLocked`), `packages/tailnet_flutter/cmd/tsnetbridge/bridge.go:214` | No | **Yes** — exchanges WireGuard public keys, peer endpoints, and the relay map |
| **Key provisioning service** (`https://quark.ts.autobutler.org/provision`) | **Autobutler** (same VM, no build secret, #1879; 30 keys/hr per household, 3 burst / 12/hr per account, #3785) | `internal/settings/provision.go:18` (`defaultProvisioningURL`), `Enroll` (`:64`), `Manager.PairDevice` (`internal/settings/remote.go:198`) | Only when enabling remote access or pairing a new phone | **Yes** for initial enrollment, Disable/Enable re-enrollment, and pairing new devices |
| **Relay (DERP) and STUN** | **Tailscale Inc.** (public default relay map). Autobutler's VM has `derp.server.enabled: false` (`iac` `setup-headscale.bash.tftpl`) and nothing listens on its open UDP `3478` rule (`iac` `network.tf`, #4274) | Headscale publishes `derpmap.tailscale.com`; Quark and `tsnetbridge` use it for STUN/netcheck and fallback relaying (`docs/remote-access-path.md`) | No | **Yes** — required for NAT discovery, hole-punch coordination (disco), and relaying behind symmetric NAT or CGNAT |
| **Telemetry / log upload** | **None** (disabled) | `services.tailscale.disableUpstreamLogging = true` (`nix/modules/appliance.nix:249`); `logtail.Disable()` + `envknob.SetNoLogsNoSupport()` + `ts_omit_logtail` (`bridge.go:205`, #3786) | No | No |
| **Public DNS** | **Autobutler** (`quark.ts.autobutler.org`) and **Tailscale Inc.** (public DERP hostnames) | Resolved by `tailscaled` and `tsnetbridge` on startup/reconnect | No | **Yes** — to reach control and DERP |
| **Tailnet MagicDNS** (`quark-<8hex>.*.ts.net`) | **Autobutler's Headscale** | Reported as `DNSName` (`internal/settings/remote.go:1182`) for optional custom-domain `CNAME`s (`internal/settings/custom_domain.go`, #1558). `tsnetbridge` disables tailnet DNS (`CorpDNSSet: true` with `CorpDNS: false`, `bridge.go:235`) and dials the raw `100.x.y.z` tailnet IP directly | No | Only for vanity custom domains on OS-level Tailscale clients; **not** used by the mobile/Linux app tunnel |
| **LAN discovery (mDNS)** | **Local only** (Avahi `_quark._tcp` on port 443) | `nix/modules/appliance.nix:120-156` | Yes (or direct LAN IP) | No |
| **Quark HTTPS certificate** | **Local only** (self-signed ECDSA P-256, 365-day validity, auto-renewed within 30 days) | `pkg/util/tlsutil/tlsutil.go:25` (`EnsureSelfSignedCert`), pinned by SHA-256 on native apps (`lib/services/local_trust_pin_io.dart`, #2721) | Yes (zero external CA) | Inside the tunnel, `tsnetbridge/proxy.go:57` uses TLS 1.3 + `X25519MLKEM768` (#5245) against this local cert |
| **Control-plane HTTPS certificate** | **Public CA (ACME)** for `quark.ts.autobutler.org` | Verified by `tailscaled` and `tsnetbridge` | No | **Yes**, only while talking to Autobutler's control URL |

### Adjacent Autobutler services (outside remote access)

Buyers asking *"what if Autobutler disappears?"* will also notice two other optional URLs in `docs/privacy-policy.md`.
Neither stops a Quark from running or serving the family:

- **NixOS OTA updates** (`https://quark.releases.autobutler.org/nixos/` and its Azure mirror,
  `docs/architecture/nixos-ota.md`): off unless an admin turns on automatic updates. Because `flake.nix` is open
  source, another maintainer or community can host a signed Nix cache or build SD images.
- **Offline photo map packs** (GitHub Releases) and **app store listings**: already-downloaded packs and installed
  apps keep working offline; the apps can always be rebuilt from source.

### Codebase gaps uncovered on `origin/main`

Reading the current code shows four concrete details that shape the design:

1. **Env-var-only control URL:** `internal/settings/remote.go:1248` (`controlURL()`) reads `QUARK_HEADSCALE_URL` and
   `internal/settings/provision.go:152` reads `QUARK_PROVISIONING_URL`. Neither is stored in `settingsutil`, neither
   has an API or UI, and neither can be changed on a NixOS appliance without SSH or rebuilding the system closure.
2. **Manual auth-key join breaks across reboot:** `POST /api/v1/settings/remote-access` (`internal/settings/handlers.go:55`)
   already accepts an optional `authKey` override. However, using it never writes a household credential to
   `settingsutil`. Because `Manager.Enrolled()` (`internal/settings/remote.go:133`) checks `household != "" && token != ""`,
   on the next boot `EnsureStarted()` (`:496`) sees `!m.Enrolled()` and refuses to start `tailscaled`, while
   `DeriveAccessState()` (`:121`) reports `NeedsSetup: true, On: false`.
3. **Custom control URL blocks device pairing:** `Manager.CanPairDevices()` (`:145`) and `Manager.PairDevice()`
   (`:198`) return `ErrCustomTailnet` whenever `controlURL() != defaultControlURL`, even if the admin also configured
   a compatible custom `QUARK_PROVISIONING_URL`.
4. **The phone bridge is already control-URL-agnostic, with one migration edge case:**
   `packages/tailnet_flutter/cmd/tsnetbridge/bridge.go` and `tunnel_session.dart` already accept and persist arbitrary
   `controlUrl` values per host in `hosts/<base64url(host)>/tunnel.json`. However, `GET /api/v1/settings/remote-access`
   does not return `controlUrl`, and `ConnectionController._ensureDeviceNode` (`lib/controllers/connection_controller.dart:623`)
   only detects a Quark re-enrollment when `stored.quarkAddress != quarkUrl`. If a Quark switches control servers and
   receives the same `100.64.0.x` IP on the new server, already-paired phones will not notice and will stay stuck on
   the dead server.

## What keeps working if Autobutler's servers vanish

If `quark.ts.autobutler.org` disappears permanently tomorrow with no migration performed first:

| Capability | Keeps working? | For how long? | Why |
| --- | --- | --- | --- |
| **Everything on home Wi-Fi** (files, photos, vault, chat, calendar, music, books, backups, WebDAV, OPDS, OpenSubsonic, TV casting, local HTTPS, account recovery) | **Yes** | **Forever** | Zero Autobutler calls on LAN; local Avahi mDNS (`quark.local`) and self-signed cert pinning (`#2721`) are entirely local. |
| **Already-established direct WireGuard session** between a paired phone and Quark | **Briefly** | **Minutes to a few hours** | Once both peers hold each other's WireGuard public key and direct UDP endpoint from the last network map, WireGuard rekeys peer-to-peer every ~2 minutes without contacting Headscale. It breaks the first time either peer's IP or NAT mapping changes (switching Wi-Fi/cellular, router reboot, ISP IP rotation) or either process restarts. |
| **Phone app restart or failed background resume** | **No** | **Breaks immediately** | `tsnetbridge`'s `upNode()` calls `srv.Up(ctx)` (`bridge.go:224`, 60 s timeout), which waits for control to authenticate and fetch the network map. `resumeTunnelNode()` (`tunnel_resume.dart:54`) restarts the node whenever the proxy health probe fails after returning from the background. |
| **Quark reboot or `Disable` then `Enable`** | **No** | **Breaks immediately** | Re-enrolling needs `/provision`, and cold `tailscaled` needs control to distribute updated peer endpoints and DERP maps. |
| **Pairing a new phone on home Wi-Fi** | **No** | **Breaks immediately** | `POST /api/v1/settings/remote-access/devices` calls `ProvisionAuthKey` against `quark.ts.autobutler.org/provision`. |
| **Custom domain (`#1558`)** | **No** | **Breaks with tailnet** | The `CNAME` points to the Headscale MagicDNS name (`docs/custom-domain.md`), which stops resolving or routing once the tailnet dies. |

**Honest takeaway for buyers:** Today, if Autobutler's server disappears without warning, **your home cloud keeps
working forever, while away-from-home access stops within hours to days**. Telling buyers "already-paired phones
keep working" would be misleading.

## Options for independence

### Option 1: Switchable Headscale-compatible control server (recommended, Phase 1)

Allow an admin to point the Quark at **any** Headscale server URL instead of hardcoding `quark.ts.autobutler.org`.
Two deployment shapes work with the exact same Quark code:

- **1a. A community-, friend-, or family-run Headscale server** on a small VPS ($4–6/month) or a tech-savvy
  relative's non-CGNAT home server. Because Headscale supports `autogroup:self` (#2320), **one tiny Headscale
  instance can serve dozens of isolated households** (extended family, neighbors, or a community co-op) with zero
  cross-household visibility.
  - If the operator runs our open-source provisioning sidecar alongside Headscale (same `/provision` API), **home-Wi-Fi
    auto-pairing for family phones keeps working identically to Autobutler's server** — zero extra steps for family
    members.
  - If the operator runs vanilla Headscale without `/provision`, the admin supplies a Headscale pre-auth key (or
    interactive login URL) for the Quark, and phones pair either via an admin-entered reusable pre-auth key / QR code
    or via the OS Tailscale client.
- **1b. Running Headscale on the household's own Quark.** This is technically possible (Headscale is a single ~30 MB
  Go binary using SQLite), **but has a hard physical precondition:** a phone away from home must reach the Headscale
  HTTPS endpoint *before* any NAT hole-punching can happen. Running Headscale on the home Quark therefore only works
  if the home ISP gives a reachable public IPv4 (no CGNAT) with TCP `443` forwarded + Dynamic DNS (or reachable
  public IPv6). It does **not** solve CGNAT. If a household already has a non-CGNAT public IP and is willing to forward
  one port, Option 3 (Direct WireGuard) is simpler, faster, and exposes only silent UDP instead of an HTTPS server.
  Self-hosting Headscale on a Quark makes sense mainly for one technical relative who has a public IP and wants to
  act as the coordination hub for several relatives' CGNAT Quarks.

**Mandatory security fix for Option 1 — certificate pinning inside `tsnetbridge`:**
Today `packages/tailnet_flutter/cmd/tsnetbridge/proxy.go:56-62` sets `InsecureSkipVerify: true` inside `tunnelTLS()`,
relying on WireGuard peer authentication to identify the Quark (and carrying the comment: *"pass the app's pinned
certificate (`local_trust_pin_io.dart`) through Start if WireGuard's peer authentication ever stops being enough"*).
With Autobutler's server, we trust the control plane not to inject a rogue peer. With a **community-run or third-party
Headscale server**, a compromised control server could swap the Quark's WireGuard public key and impersonate the
Quark. Passing the SHA-256 fingerprint the phone already pinned on home Wi-Fi (`local_trust_pin_io.dart`, #2721) into
`tsnetbridge` and verifying it in `VerifyPeerCertificate` closes that attack completely:

- Even a **malicious control server + malicious relay** cannot decrypt traffic (`X25519MLKEM768` TLS 1.3) and cannot
  impersonate the Quark (SHA-256 leaf pin check).
- The control server and relay are reduced purely to untrusted packet-routing metadata (IP addresses, timestamps,
  byte counts).

### Option 2: Bring-your-own tailnet (#1810 — recommended, Phase 1 alongside Option 1)

Because `tailscaled` speaks the same protocol to Tailscale Inc. (`https://controlplane.tailscale.com`) and to
Headscale, supporting Option 1 gives Bring-Your-Own Tailnet almost for free:

- The admin chooses **Connect to my own Tailscale or Headscale network**, enters an auth key (or completes
  `tailscaled`'s interactive login URL shown in Settings), and optionally sets a custom Control URL (defaulting to
  Tailscale's control plane when left blank in BYO mode).
- **Quark changes:** store `remoteAccessMode = "custom_tailnet"` in `settingsutil`, treat a saved `tailscaled` node
  key in `custom_tailnet` mode as enrolled so `EnsureStarted()` boots cleanly without a household token, and do not
  overwrite `ControlURL` back to `quark.ts.autobutler.org`.
- **Client changes (and desktop bonus):** On a BYO tailnet, the user's phone, Mac, Windows PC, or Linux laptop often
  already runs the system Tailscale app. Today `ConnectionController` (`lib/controllers/connection_controller.dart:469-474`)
  refuses to probe `host.remoteAddress` when there is no embedded `tsnet` proxy (`!_hasOnDeviceNode`). Adding a
  **system-tailnet passthrough** when `remoteMode == "custom_tailnet"` (probing `host.remoteAddress` directly over
  the OS network stack, with the pinned Quark TLS certificate verified via `local_trust_pin_io.dart`) lets phones,
  macOS, and Windows reach the Quark immediately without running a second embedded tunnel!

- **For:** Zero Autobutler dependency; immediately loved by homelab and existing Tailscale users; reuses Tailscale's
  global DERP fleet and free personal tier (up to 100 devices, 3 users); unlocks macOS and Windows remote access
  without waiting for `#2877`.
- **Against:** If using `controlplane.tailscale.com`, trades Autobutler for Tailscale Inc. (though the user owns the
  account and can switch to Headscale anytime); too technical for non-technical households during first-time setup.

### Option 3: Direct WireGuard peers with QR / home-Wi-Fi public-key exchange (recommended, Phase 2)

A pure WireGuard escape hatch with **zero coordination server, zero relay, and zero third-party company**:

- **How it works on Quark:**
  1. Quark runs a native WireGuard interface (`wg0` in kernel on NixOS via `networking.wireguard` or managed via a
     small scoped daemon/socket alongside `tailscaled`), listening on a fixed UDP port (default `51820`).
  2. Quark asks the home router to forward that UDP port automatically via UPnP, NAT-PMP, or PCP (the same
     protocols `tailscaled` already probes in `netcheckReport`), or guides the admin through adding one router rule.
  3. **Honest preflight check:** Quark checks its WAN address and tests external UDP reachability (or detects RFC 6598
     `100.64.0.0/10` / private WAN / double-NAT mismatch). If the home ISP uses CGNAT, Quark says so plainly before
     the admin wastes time configuring a router.
  4. **Dynamic home IP:** Residential IPs change. Quark displays the current public IP and supports either an admin's
     own Dynamic DNS hostname (e.g. from Cloudflare, DuckDNS, Porkbun, or the router's built-in DDNS) or updating the
     endpoint automatically whenever a phone touches home Wi-Fi.
  5. **Peer key exchange (no private keys on paper or over the wire):**
     - **Standard WireGuard app (v1 recommended):** Admin taps **Add device** in Settings › Network on home Wi-Fi.
       Quark generates a peer entry, adds the peer's public key + a per-peer `PresharedKey` to `wg0`, and displays a
       one-time standard WireGuard QR code (and downloadable `.conf`). The user scans it in the official WireGuard
       app on iOS, Android, macOS, Windows, or Linux. Inside the tunnel, Quark's app talks to the Quark's private
       WireGuard IP over HTTPS with the locally pinned TLS certificate.
     - **Optional later slice (in-app `wireguard-go`):** On home Wi-Fi, the Quark mobile app generates its WireGuard
       keypair locally, posts only its **public key** to an authenticated endpoint (`POST /api/v1/settings/remote-access/wg-peers`),
       and Quark returns `{quarkPublicKey, endpoint, presharedKey, assignedIP, tlsCertSha256}` — zero second app
       required.

- **For:** Completely server-free forever; lowest latency (always 1-hop direct UDP, zero relay bootstrap); WireGuard
  is completely silent to unauthenticated internet scanners; works on macOS and Windows on day one via the official
  WireGuard client.
- **Against:** **Does not work behind CGNAT** (Starlink, T-Mobile/Verizon 5G Home Internet, many residential fiber
  ISPs, apartment shared internet, mobile hotspots). Requires either router UPnP/NAT-PMP/PCP or one manual UDP port
  forward, plus DDNS if the home IP rotates while away.

### Option 4: Fallback relay (DERP + STUN) that a household, relative, or community can run

Whenever either end sits behind symmetric NAT or CGNAT, direct UDP hole-punching can fail and traffic needs a relay.
Today, even if a household runs its own Headscale server, Headscale's default config still points at Tailscale Inc.'s
public DERP map (`derpmap.tailscale.com`). True independence means being able to run your own relay too:

- **How it works:**
  - **Built into Headscale (simplest):** Headscale includes an embedded DERP + STUN server (`derp.server.enabled: true`,
    listening on TCP `443` alongside control and UDP `3478` for STUN). Enabling it in our published self-hosted
    Headscale recipe removes **both** Autobutler and Tailscale Inc. with one config block.
  - **Standalone `derper` nodes (for scale or multi-region):** Tailscale's open-source `derper` binary uses ~10–20 MB
    RAM on a $4–6/month VPS (or a relative's non-CGNAT home server with TCP `443` + UDP `3478` forwarded) and is
    referenced in Headscale's `derp.paths` YAML map.
  - **Mandatory abuse protection:** Any self-hosted or community DERP server **must** enable client verification
    (`verify_clients: true` in Headscale embedded DERP, or `--verify-clients` on standalone `derper` connected to a
    local `tailscaled` / Headscale verifier). Without it, anyone on the internet can discover the relay and burn the
    operator's bandwidth.
- **Physical limit:** Just like Headscale itself, a household trapped behind CGNAT cannot host its own fallback relay
  *on its own Quark*. The relay must live on a publicly reachable host — a tiny VPS, a relative's non-CGNAT home
  connection, or a community server. Because Quark wraps traffic in `X25519MLKEM768` TLS 1.3 + SHA-256 cert pinning
  inside WireGuard, the relay operator cannot read or alter household data.

### Option 5: Published wind-down commitment & open server recipe (recommended, Phase 1 — immediate)

This is Option 3 from #4451 and the highest-trust step per hour of work. Publish a plain-English **Continuity &
Wind-Down Commitment** in the repository (`docs/remote-access-continuity.md`) and on `quark.autobutler.org`:

1. **Advance notice:** Autobutler commits to giving at least **6 months' notice** (approved in #1810,
   published in [`remote-access-continuity.md`](../remote-access-continuity.md)) before turning off `quark.ts.autobutler.org`, delivered via the website, GitHub releases, and an in-app
   banner inside Quark.
2. **Open server recipe — published now, not later:** Publish the sanitized Headscale configuration (including an
   optional embedded DERP + STUN profile on UDP `3478` with `verify_clients: true`), the `cmd/provisioning` source,
   and a one-host Docker Compose / systemd deployment guide under an open license so any household, relative, or
   community group can run a drop-in replacement at any time — even while Autobutler is thriving.
3. **Final migration release:** If a wind-down ever occurs, ship a release with a prominent in-app **Switch connection
   service** flow pointing at any community-maintained or user-entered server before shutdown.
4. **No remote kill switch:** Quark never phones home to license-check or disable local features; hardware stays
   fully usable on LAN regardless of Autobutler's existence.

### Options comparison

| Option | Eliminates Autobutler server? | Eliminates Tailscale Inc. DERPs? | Works behind CGNAT? | Works for non-technical family? | Covers macOS & Windows? | Build effort |
| --- | --- | --- | --- | --- | --- | --- |
| **Current default** (`quark.ts.autobutler.org`) | No | No (uses Tailscale public DERPs) | Yes | Yes (one tap) | No (`#2877` pending) | Shipped |
| **Option 1: Custom Headscale** (+ optional `/provision`) | **Yes** | **Yes** (with embedded DERP+STUN) | **Yes** | **Yes**, if a community or relative hosts it and shares 1 QR/URL | Via OS Tailscale client (or `#2877`) | Medium |
| **Option 2: BYO Tailnet (#1810)** | **Yes** | Only if user's own Headscale | **Yes** | Technical users only | **Yes** (OS Tailscale passthrough) | Small–Medium (shared with Option 1) |
| **Option 3: Direct WireGuard + QR** | **Yes** | **Yes** | **No** (needs public IPv4+port forward or IPv6) | Assisted once (automatic when router supports UPnP) | **Yes** (official WireGuard app) | Large |
| **Option 4: Self-hosted DERP + STUN** | Pairs with Option 1 | **Yes** | **Yes** (when relay sits outside CGNAT) | Transparent to family once configured on Headscale | Inherits Option 1 | Small (config/docs) |
| **Option 5: Wind-down commitment + open recipe** | Contractual + reproducible | Documents embedded DERP | N/A | Gives clear transition path | N/A | Small |

## Measured and reasoned latency and reliability costs

**Important honesty note:** Per-network live measurements (#4469) have **not** been run yet. No numbers below are
claimed as live Quark benchmarks; they are reasoned from the code on `origin/main` (`internal/settings/remote.go`,
`packages/tailnet_flutter/cmd/tsnetbridge/`, `nix/modules/appliance.nix`) and WireGuard/DERP protocol mechanics, to
be replaced with measured data once #4469 completes.

| Path | Extra hops vs. direct internet | Expected RTT overhead | Cold-start setup time | Throughput & loss behavior | Survives phone IP change? | Survives home CGNAT? |
| --- | --- | --- | --- | --- | --- | --- |
| **Home Wi-Fi (LAN HTTPS)** | 0 (local LAN) | Baseline (1–5 ms) | Instant | Full LAN speed (100–1000 Mbps) | N/A | Yes |
| **Direct WireGuard (Option 3, UDP 51820)** | 0 | +1–3 ms crypto | ~1 RTT (30–80 ms Noise handshake) | Native UDP; no TCP-over-TCP; full home upload speed | **Yes** (WireGuard roaming updates peer IP on next packet) | **No** |
| **Headscale + Direct UDP (UDP 41641, #4273)** | 0 after upgrade | +1–3 ms WireGuard + 0 extra RTT for inner TLS 1.3 (`X25519MLKEM768`, #5245) | 1–3 s cold `tsnet` join + initial relay bootstrap, upgrades to direct in seconds if NAT allows | Native UDP once upgraded; full home upload speed | **Yes** (re-punches via disco/STUN) | **Partial** (works if one side has open UDP or non-symmetric NAT; falls back to relay if both are symmetric/CGNAT) |
| **Headscale + Regional self-hosted DERP (Option 4)** | +1 hop (user → regional VM → home) | Typically +15–50 ms (depends on VM distance to household) | 1–3 s cold `tsnet` join | WireGuard encapsulated in HTTPS/TCP; TCP-over-TCP jitter under mobile packet loss; bounded by VPS NIC & egress cap | **Yes** | **Yes** |
| **Headscale + Tailscale public DERP (current fallback)** | +1 hop (user → nearest public DERP → home) | Variable: +20–120+ ms depending on nearest POP and load | 1–3 s cold `tsnet` join | Shared, rate-limited public relays; worst-case 3–4 s image loads reported in #3883 | **Yes** | **Yes** |

### Key cost drivers verified in code

- **Fixed Quark UDP port (`41641`, #4273) is already shipped:** `nix/modules/appliance.nix:246-251` runs
  `services.tailscale` with `openFirewall = true` on UDP `41641` (enforced by `nix/checks/appliance-eval.nix:129-130`).
  On any home router supporting UPnP, NAT-PMP, or PCP — or with a manual UDP `41641` forward — the Quark presents a
  stable, endpoint-independent UDP mapping, allowing even a phone behind a symmetric cellular NAT to punch through
  directly.
- **Cold start always begins relayed:** Every cold `tsnetbridge` start (`bridge.go:224`) homes on a DERP server
  first and upgrades to direct only after disco pings succeed (`docs/remote-access-path.md`). `#3882`
  (`tunnel_resume.dart`) already keeps a healthy node warm across short background returns, avoiding unnecessary cold
  restarts.
- **Post-quantum inner TLS (`#5245`, `proxy.go:57`) adds zero network RTTs:** The `X25519MLKEM768` handshake runs
  inside the existing TLS 1.3 connection to Quark's HTTPS listener, and `proxy.go:93-94` pools up to 8 idle
  connections for 90 seconds. It adds modest CPU work on an ODROID N2 / Raspberry Pi 4B, not network round trips.
- **Self-hosted DERP bandwidth cost:** Relayed photo/video streaming through a single household's VPS is tiny (most
  $4–6/month VPS plans include 1–20 TB/month egress). Running a shared DERP for *thousands* of Autobutler households
  on a cloud VM with metered egress is a real operational cost — which is why `#4469`'s measurements matter before
  deciding `#4274`.

## What a non-technical person does (plain steps, no jargon)

Consistent with `docs/design/household-handover.md` and `JN-ST-011`, no screen for ordinary household members should
mention *Headscale*, *Tailscale*, *DERP*, *STUN*, *WireGuard*, *CGNAT*, or *pre-auth keys*.

### Scenario A: Autobutler's service disappears and the household has done nothing yet

1. **At home on Wi-Fi:** Nothing changes. Photos, files, passwords, chat, and backups keep working as usual.
2. **Away from home:** The app cannot reach the Quark and shows a plain message:
   > *"Can't reach your Quark away from home. Your Quark is still safe on your home Wi-Fi. When you're home, an admin
   > can switch to another connection service in Settings > Network."*

### Scenario B: Switching to a community or family-run connection service (Phase 1)

Suppose a tech-savvy relative or community group hosts a replacement connection service and hands the household a QR
code or a single web address (for example `https://connect.family-example.org`):

1. On home Wi-Fi, an admin opens **Settings > Network > Remote access**.
2. Tap **Connection service**, then tap **Switch connection service**.
3. Scan the QR code (or paste the web address) and tap **Switch**.
4. Wait until the status says **Connected**.
5. **Family phones:** No setup needed if the service supports automatic pairing — each person's phone updates itself
   automatically the next time it opens Quark on home Wi-Fi. (If the service uses manual keys instead, the admin
   taps **Pair a phone** and the family member scans the code shown on the admin's screen.)

### Scenario C: Connecting directly to the home internet without any service (Phase 2)

1. On home Wi-Fi, an admin opens **Settings > Network > Remote access > Connect directly without a service**.
2. Tap **Check my home internet**. Quark runs the check automatically in a few seconds.
3. **If the home internet allows direct connections:** Quark sets up the connection and shows **Direct access is on**,
   plus a **Connect a phone** QR code (and optional router instructions only if the router blocked automatic setup).
   If the home internet address changes later, Quark notices and prompts the admin or updates a saved domain name.
4. **If the internet provider blocks direct connections (CGNAT):** Quark does not show cryptic router instructions.
   It says plainly:
   > *"Your internet provider shares addresses between homes, so away-from-home access needs a connection service.
   > Home Wi-Fi always works without one."*

### Alignment with the Household Sheet (`docs/design/household-handover.md`)

The printable household sheet (`#5224`) already reserves a line for *"Whose name the internet contract, the internet
box login and any custom domain are in"* and prints zero secrets. When Phase 1 ships, add one non-secret line:
*"Away-from-home connection service (if changed from default)"*, holding only the service name or URL — never an auth
key, WireGuard private key, or household token.

## Migration path for devices already in the field

### 1. Quark server state (`internal/settings/` and `pkg/util/settingsutil/`)

Quark stores cluster-wide settings as key-value rows in PostgreSQL (`settings` table, `pkg/util/settingsutil/settingsutil.go`),
so adding remote-access independence settings requires **no SQL schema migration**:

- `remoteAccessMode`: `"autobutler"` (default when absent, preserving 100% compatibility for existing Quarks),
  `"custom_headscale"`, `"custom_tailnet"`, or `"direct_wireguard"` (Phase 2).
- `remoteAccessControlUrl`: custom Headscale or Tailscale control URL (empty uses `defaultControlURL`).
- `remoteAccessProvisioningUrl`: optional compatible `/provision` URL for custom Headscale servers that support
  automatic phone pairing.
- `remoteAccessAuthMode`: `"provision"` (household credential) or `"manual"` (node key persisted in `tailscaled`).

Environment variables (`QUARK_HEADSCALE_URL`, `QUARK_PROVISIONING_URL`) remain supported as operator overrides when
set, while the stored setting takes over on appliances managed from the UI.

**Switching a live Quark from Autobutler to a new control server:**

1. Admin submits the new mode + `controlUrl` (and optional `provisioningUrl` or `authKey`) via
   `PUT /api/v1/settings/remote-access/config` (admin only, 409 in multi-instance mode).
2. Quark calls `Disable()` (`tailscaled` logout), clears the old `remoteAccessHousehold` / `remoteAccessHouseholdToken`
   if the control URL changed, writes the new settings atomically, and calls `Enable()` against the new `controlUrl`.
3. `Manager.Enrolled()` is updated so `"custom_tailnet"` and manual `"custom_headscale"` count as set up once
   `tailscaled` has saved a node key (`HaveNodeKey == true` or explicit `remoteAccessEnrolled` flag), fixing the
   current boot-time bug where manual-key joins refuse to start after reboot.
4. `GET /api/v1/settings/remote-access` adds two non-secret fields: `mode` and `controlUrl` (omitting any tokens or
   keys, preserving `#3613` rules).

### 2. Paired phones and Linux desktops (`ConnectionController` + `tailnet_flutter`)

Today `ConnectionController._ensureDeviceNode` (`lib/controllers/connection_controller.dart:621-634`) already drops
and replaces a phone's pairing on home Wi-Fi when `stored.quarkAddress != quarkUrl`. Two small additions make field
migration seamless:

1. **Detect control-server switches even when the tailnet IP collides:** Compare
   `stored.controlUrl != status.controlUrl || stored.quarkAddress != quarkUrl`. If either changed, drop the old
   `StoredPairing` + `hosts/<key>/` `tsnet` directory and re-enroll automatically on home Wi-Fi (when
   `canPairDevices` is true) or show the one-step pairing prompt (when manual/QR).
2. **Planned wind-down migration for away-from-home family members:** During a wind-down notice window (while
   `quark.ts.autobutler.org` is still online), an admin can switch the Quark or stage the new server, and a traveling
   family member whose phone is still connected over the old tunnel can tap **Update remote access now** to fetch the
   new pairing over their already-authenticated session instead of waiting to fly home. (See
   [open question #6](#questions-for-brandon-and-james) on whether to allow authenticated remote re-pairing only when
   explicitly tapped during migration vs. strictly home-Wi-Fi-only.)
3. **BYO Tailnet passthrough:** When `status.mode == "custom_tailnet"` and `canPairDevices == false`, the app checks
   whether `status.remoteUrl` is directly reachable over the OS network stack (meaning the device is already on the
   user's Tailscale/Headscale network) before requiring an embedded `tsnet` proxy — making already-installed mobile,
   macOS, and Windows apps work out of the box.

### 3. Custom domains (`#1558`, `docs/custom-domain.md`)

When a Quark moves from Autobutler's Headscale to another Headscale or Tailscale tailnet, its MagicDNS hostname
changes (`quark-xxxxxxxx.<new-tailnet>`). `InspectCustomDomain` (`internal/settings/custom_domain.go:73`) already
performs live `CNAME` verification on demand without caching, so **Settings > Network > Custom domain** immediately
reports `mismatch` and displays the exact new `CNAME` target to update at the registrar.

## How this affects `#4274` (dead UDP 3478 rule) and `#4469` (measurement plan)

### The `#4274` decision: enable embedded DERP + STUN on `3478`, or drop the dead rule?

Today in `autobutler-org/iac`:

- `modules/headscale/templates/setup-headscale.bash.tftpl` has `derp.server.enabled: false` (Headscale publishes
  Tailscale Inc.'s public DERP map).
- `modules/headscale/network.tf` opens **UDP `3478`** on the Headscale VM firewall, with nothing listening on it.
- On the Quark appliance, `#4273` is already done (`services.tailscale` listens on fixed UDP `41641`, firewall open).

The independence design adds a **second dimension** to `#4274`: Tailscale Inc.'s public DERP map is a best-effort
third-party dependency. Tailscale has no obligation to keep serving free relay and STUN traffic to third-party
Headscale servers forever, and can rate-limit or restrict it without notice.

At the same time, enabling embedded DERP on Autobutler's production VM has real operational tradeoffs: relayed
high-resolution photo/video transfers consume VM egress bandwidth, and a single-region VM adds latency for users on
other continents unless paired with a fallback or a second region.

**Recommended decision tree for `#4274` (gated on `#4469`):**

1. **Do not change `iac` production before `#4469` runs.** Leaving the decision unmeasured risks either paying for
   relay bandwidth we rarely use (if UDP `41641` punches through on almost every network) or leaving users on slow
   public relays if hole-punching fails on mobile networks.
2. **Run `#4469` using the measurement plan below, then pick one of two clean outcomes:**
   - **Outcome A — Enable embedded DERP + STUN on UDP `3478` in `iac`:** Choose this if `#4469` shows **any** of:
     - More than **1 of the 3 away-from-home networks** (coffee shop, LTE/5G, hotspot) stays `relay` after 2 minutes;
     - Public-DERP tunnel average RTT exceeds **80 ms** or 10 MB download throughput drops below **20 Mbps** on a link
       capable of >50 Mbps; or
     - Brandon and James decide independence from Tailscale Inc.'s public DERP fleet is required before launch
       regardless of direct-hit rate.
     - **Required hardening if chosen:** Set `derp.server.enabled: true`, `stun_listen_addr: "0.0.0.0:3478"`, and
       **`verify_clients: true`** (so only enrolled Quark/phone nodes can relay — never an open relay), add bandwidth
       monitoring/alerting on the VM, and decide whether to keep public DERP regions as a lower-priority fallback for
       distant geographies.
   - **Outcome B — Delete the dead UDP `3478` rule in `iac` (`modules/headscale/network.tf`):** Choose this if
     `#4469` shows UDP `41641` (`#4273`) upgrades at least 2 of 3 away-from-home networks to `direct (internet)` within
     2 minutes, remaining relayed RTT is **<= 60 ms** with acceptable thumbnail-grid load (**<= 1.5 s**), and we prefer
     not to carry relay egress cost on Autobutler's VM right now.
3. **Independent of Outcome A vs. B for Autobutler's VM:** The **published self-hosted Headscale reference config**
   (Ticket 3 below) **enables embedded DERP + STUN on UDP `3478` with `verify_clients: true` by default**, so any
   family member or community running their own server has zero dependency on Tailscale Inc.'s public relays out of
   the box.

### Measurement plan for `#4469`

`#4469` is a human-executed test run using the instrumentation already merged in `docs/remote-access-path.md`
(`#3883`, `#4276`, `#4286`). To make the `#4274` decision unambiguous, run `#4469` with these exact controls:

#### 1. Pre-run setup and environment notes (record before testing)

- **Quark side:** Commit SHA on `main`; NixOS appliance vs. Docker (note host vs. bridge networking); home router
  model; whether router UPnP / NAT-PMP / PCP is enabled; whether UDP `41641` is manually forwarded; whether the home
  ISP uses CGNAT (compare router WAN IP to a public IP check — never paste the actual IP).
- **Phone side:** Device model and OS version; Quark debug build (`flutter run`) on the same commit SHA; confirm
  `tailnet.tunnel` `summary:` lines appear every 30 s.
- **Test dataset on Quark:** Pick one Photos grid screen with at least 40 thumbnails (clear local thumbnail cache or
  scroll to an uncached month between runs) and one ~10 MB file for throughput measurement.

#### 2. Controlled test matrix

Run the 6-step procedure in `docs/remote-access-path.md` on all four networks required by `#4469`:

1. **Home Wi-Fi** (control — confirms baseline LAN/direct latency and Quark CPU overhead).
2. **Coffee shop / public Wi-Fi** (tests typical restrictive NAT / firewall).
3. **LTE / 5G cellular** (tests carrier symmetric NAT / CGNAT).
4. **Phone tethering / hotspot** (tests double-NAT mobile hotspot).

**Recommended extra control (10 minutes, isolates `#4273`):** On **LTE/5G**, run once with home router UPnP (or UDP
`41641` port forward) **ON**, and once with it **OFF** (triggering `GET /api/v1/settings/remote-access/paths?refresh=true`
after toggling). That directly proves how much `#4273` (fixed UDP `41641`) moves cellular connections from `relay` to
`direct (internet)`.

#### 3. Metrics to post in `#4469` (redacted per `#3613`)

Fill in the `docs/remote-access-path.md` table for each network, recording:

- **Path (cold → after 2 min):** e.g. `relay (nyc) → direct (internet)` or `relay (nyc) → relay (nyc)`.
- **Tunnel ping RTT min/avg (ms)** and **TCP ping RTT min/avg (ms)** from the `summary:` line.
- **Preferred relay region and relay latency (ms)** on both phone and Quark.
- **10 MB download time (`bodyMs`) and derived throughput (`bytes / bodyMs`)**.
- **Photos thumbnail-grid load time** (cold open to full grid).
- **Phone NAT** and **Quark NAT** (`mapping-varies-by-destination`, `upnp`, `nat-pmp`, `pcp`).
- **Redaction check:** Include zero keys, zero household tokens, zero account names, and zero full public IPs.

#### 4. Decision rule to record in `#4469`'s closing comment

At the bottom of the `#4469` comment, state explicitly:

- Whether `#4273` (fixed UDP `41641`) achieved direct connections on the away-from-home networks, and whether UPnP or
  a manual port forward was required.
- Whether `#4274` takes **Outcome A** (enable embedded DERP + STUN on `3478` with `verify_clients: true`) or
  **Outcome B** (delete the dead `3478` rule in `iac` `modules/headscale/network.tf`).

## What `quark.autobutler.org` can honestly promise

| Milestone | True statement for the product site / Kickstarter page | What must NOT be claimed yet |
| --- | --- | --- |
| **Today (`origin/main`)** | *"Quark is open source, your files stay as ordinary files on your drive, and everything works on your home Wi-Fi with no Autobutler account or cloud required. Away-from-home access uses a private encrypted tunnel coordinated by Autobutler's server; we never see your files or decrypt your traffic."* | Do **not** claim remote access works without Autobutler's server today, or that paired phones keep working away from home forever if Autobutler shuts down. |
| **After Phase 1** (Tickets 3–6) | Add: *"You are not locked into Autobutler's connection server. You can switch your Quark to your own Tailscale or Headscale server — or a community-run one — in Settings, and our server setup is published openly with a 6-month wind-down notice commitment."* | Do **not** claim zero-server remote access behind CGNAT. |
| **After Phase 2** (Ticket 7) | Add: *"If your home internet allows direct connections, you can also connect directly from your phone using WireGuard with no intermediary server at all."* | Still be explicit that some ISPs (CGNAT) require a helper server. |

## Deliberately not covered

- **Exposing Quark's HTTPS port directly to the public internet** (bare port-443 forwarding or Tailscale Funnel):
  exposes the sign-in page and HTTP stack to internet-wide scanners and credential stuffing. All remote access stays
  inside WireGuard.
- **A custom non-WireGuard hole-punching stack:** explicitly out of scope (#1810, #931).
- **Zero-server CGNAT traversal:** physically impossible without a publicly reachable third party or public IPv6; we
  state that plainly rather than promising magic.
- **App Store / NixOS OTA mirror independence:** tracked separately from remote access; `flake.nix` and app source
  are already open.

## Follow-up build tickets

Tracked under epic `#1582` (plus existing `#4469` and `#4274`). Listed in recommended landing order:

| # | Ticket / title | Size | Difficulty | Repo | Depends on |
| --- | --- | --- | --- | --- | --- |
| 1 | Execute `#4469`: measure remote-access path on 4 networks (+ UPnP on/off control) | XS | mechanical | `quark` (human run) | Already filed (#4469) |
| 2 | Resolve `#4274`: enable embedded DERP + STUN on UDP `3478` (`verify_clients: true`) or drop dead `3478` rule | S | hard | `iac` | #1 (#4469) |
| 3 | Publish wind-down commitment, open Headscale + embedded-DERP + provisioning recipe, and align `quark.autobutler.org` copy | S | standard | `quark`, `iac`, `quark.autobutler.org` | Owner sign-off |
| 4 | Pin Quark's TLS certificate SHA-256 inside `tsnetbridge` (`proxy.go`) | S | standard | `quark` | Owner sign-off |
| 5 | Persist remote-access mode, custom Control URL, and BYO Tailnet enrollment on Quark (#1810) | M | hard | `quark` | Owner sign-off |
| 6 | Settings UI and client migration for switching control servers and BYO Tailnet passthrough | M | standard | `quark` | #4, #5 |
| 7 | Direct WireGuard peer mode with CGNAT preflight and home-Wi-Fi QR key exchange | L | hard | `quark` | #5 |
| 8 | Update stale architecture docs (`system-context.md`, `data.md`) and Household Sheet note | XS | mechanical | `quark` | #6 |

### Ticket details

#### 1. Measure remote-access path on 4 networks (existing `#4469`)
**Difficulty: mechanical (human runbook execution on physical networks).** Size: **XS**.
Follow the [measurement plan for `#4469`](#measurement-plan-for-4469) and `docs/remote-access-path.md` on Home Wi-Fi,
Coffee shop Wi-Fi, LTE/5G (ideally with home UPnP on and off), and Phone tethering. Post the redacted table and the
`#4274` Outcome A/B verdict in `#4469`.

The run no longer needs a debug build: **Settings › General › This device › Connection speed** records the path, the
round trips and a timed 10 MiB download per network and copies them as a redacted report (`JN-ST-053`,
`docs/remote-access-path.md`). The person still has to stand on each network.

#### 2. Resolve `#4274`: embedded DERP + STUN on UDP `3478` vs. dropping the dead rule (existing `#4274`)
**Difficulty: hard (infrastructure security, bandwidth cost, and reliability judgment in `iac`).** Size: **S**.
In `autobutler-org/iac` (`modules/headscale/templates/setup-headscale.bash.tftpl`, `modules/headscale/network.tf`),
implement Outcome A (enable embedded DERP + STUN on UDP `3478` with `verify_clients: true` and egress monitoring,
verified via `GET /api/v1/settings/remote-access/paths` and `EmbeddedTunnel.ping()`) or Outcome B (delete the unused
UDP `3478` firewall rule and document the rationale in `#3883`/`#4274`).

#### 3. Publish wind-down commitment, open self-hosted Headscale + DERP recipe, and honest site copy
**Difficulty: standard (policy documentation, sanitized deployment config, and product-site copy alignment).** Size: **S**.
- Add `docs/remote-access-continuity.md` stating the notice window, open server recipe, and what works offline.
- Publish a sanitized, self-hosted Headscale + `cmd/provisioning` + embedded DERP/STUN (`3478`, `verify_clients: true`)
  Docker Compose / systemd recipe (from `autobutler-org/iac`) and test it on a fresh VM.
- Update `autobutler-org/quark.autobutler.org` so claims match the milestone table above.

#### 4. Pin Quark's TLS certificate SHA-256 inside `tsnetbridge`
**Difficulty: standard (Go/C FFI/Dart plumbing plus TLS peer-certificate verification tests).** Size: **S**.
- Extend `tsnetbridge`'s `Config` and `tailnet_start` (`packages/tailnet_flutter/cmd/tsnetbridge/bridge.go`, `export.go`,
  `proxy.go`, and `embedded_tunnel_io.dart`) with an optional `certSha256` parameter persisted in `tunnel.json`.
- When non-empty, verify the leaf certificate's SHA-256 digest in `tunnelTLS()`'s `VerifyPeerCertificate` callback
  (still keeping `MinVersion: tls.VersionTLS13` and `CurvePreferences: []tls.CurveID{tls.X25519MLKEM768}`).
- Pass the phone's locally pinned SHA-256 from `AppSettings` (`local_trust_pin_io.dart`) during `EmbeddedTunnel.enroll`
  and `warm`.
- Add unit tests in `packages/tailnet_flutter/cmd/tsnetbridge/bridge_test.go` proving a mismatched certificate over the
  tunnel is rejected while the pinned certificate succeeds.

#### 5. Persist remote-access mode, custom Control URL, and BYO Tailnet support on Quark (`#1810`)
**Difficulty: hard (cross-package state transitions, `tailscaled` LocalAPI lifecycle, and security validation).** Size: **M**.
- Store `remoteAccessMode`, `remoteAccessControlUrl`, `remoteAccessProvisioningUrl`, and `remoteAccessAuthMode` in
  `pkg/util/settingsutil/settingsutil.go` (no SQL migration needed).
- Add admin-only `PUT /api/v1/settings/remote-access/config` (`internal/settings/handlers.go`, `routes.go`) validating
  HTTPS URLs (rejecting plaintext HTTP unless explicit dev flag, rejecting loopback/private SSRF targets for
  `provisioningUrl` on appliances unless explicitly allowed).
- Fix `Manager.Enrolled()` and `EnsureStarted()` (`internal/settings/remote.go`) so manual-key / BYO-tailnet
  enrollments persist and reconnect across reboots, and support `tailscaled`'s interactive `AuthURL` in BYO mode
  without `superviseLogin` tearing it down prematurely.
- Allow `PairDevice()` / `CanPairDevices()` on `"custom_headscale"` when a `remoteAccessProvisioningUrl` is configured.
- Include non-secret `mode` and `controlUrl` fields in `GET /api/v1/settings/remote-access` (and regenerate OpenAPI).
- Cover all transitions (default → custom Headscale → BYO Tailnet → back to default, reboot persistence, SSRF checks)
  with unit and integration tests.

**Built in #5656.** `PUT /api/v1/settings/remote-access/config` turns remote access on at the chosen service. It is
refused with 409 while `QUARK_HEADSCALE_URL` sets the control server. A service with no `/provision` and no auth key waits
for an admin to sign the Quark in at the `authUrl` that `GET /api/v1/settings/remote-access` gives admins. For development,
`QUARK_REMOTE_ACCESS_ALLOW_INSECURE=true` accepts plaintext HTTP URLs and a provisioning service on a private address.

#### 6. Settings UI and client migration for switching control servers and BYO Tailnet
**Difficulty: standard (Flutter settings flow, `ConnectionController` state transitions, and widget/unit tests).** Size: **M**.
- Add a plain-language **Connection service** section under **Settings > Network > Remote access** (admin only) with
  **Switch connection service** (QR scan or URL paste + optional key) and **Use my own Tailscale network** (#1810).
- Update `ConnectionController._ensureDeviceNode` (`lib/controllers/connection_controller.dart`) to detect
  `stored.controlUrl != status.controlUrl` in addition to `stored.quarkAddress != quarkUrl`, automatically dropping
  stale pairings and re-enrolling on home Wi-Fi.
- Add OS-tailnet direct passthrough in `ConnectionController` when `status.mode == "custom_tailnet"` and
  `host.remoteAddress` is directly reachable over the host network stack (covering iOS/Android with system Tailscale,
  plus macOS and Windows desktop).
- Surface a non-technical away-from-home banner if the control server has been unreachable across repeated checks,
  pointing to home-Wi-Fi recovery.

**Built in #5660.** The QR code is a `quark://app/settings/network?connect=<address>` link that the phone's camera opens,
so the app needs no scanner. Passthrough needs `https` and the certificate pinned at home, and never pins one on first
use. **Update remote access now** works while the phone still reaches the Quark. `tailscaled` is on one tailnet at a time,
so a phone that is away when the Quark logs out of the old service has to come home.

#### 7. Direct WireGuard peer mode with CGNAT preflight and home-Wi-Fi QR key exchange
**Difficulty: hard (NixOS firewall/WireGuard integration, UPnP/NAT-PMP/PCP port mapping, CGNAT detection, and peer key lifecycle).** Size: **L**.
- Add a native WireGuard peer manager (`wg0`, UDP `51820`, open in `nix/modules/appliance.nix` only when enabled or
  via scoped systemd unit) with UPnP / NAT-PMP / PCP port-mapping attempt and a reachability / CGNAT preflight check.
- Support optional admin-configured Dynamic DNS hostname (or manual public IP fallback) and live reachability status.
- Add admin/member peer management endpoints on home Wi-Fi: generate per-device peer entries (`PresharedKey` +
  revocation list), render a one-time standard WireGuard QR code / `.conf` for official WireGuard clients (iOS,
  Android, macOS, Windows, Linux).
- Add plain-language Settings UI (*"Connect directly without a service"*) that explains CGNAT honestly when direct
  access is unavailable.

#### 8. Refresh stale remote-access architecture docs and Household Sheet note
**Difficulty: mechanical (documentation alignment after Phase 1 lands).** Size: **XS**.
- Update `docs/architecture/system-context.md` and `docs/architecture/data.md` to reflect `tailscaled` LocalAPI
  (`internal/settings/remote.go`) instead of the retired server-side `tsnet` / `pkg/util/remoteutil`.
- Add the optional non-secret connection-service line to `docs/design/household-handover.md` (and `#5224`).

## Questions for Brandon and James

1. **Wind-down notice period & publishing timing:** Is a **6-month advance notice commitment** the right number for
   `quark.autobutler.org`, and are you comfortable publishing the sanitized Headscale + embedded-DERP + provisioning
   recipe openly *now* (before launch) rather than promising to publish it later?
2. **Option ordering:** Do you approve shipping **Phase 1 (wind-down commitment + switchable Headscale/BYO Tailnet +
   in-tunnel cert pinning)** before **Phase 2 (Direct WireGuard peer mode)**, or do you want Direct WireGuard first?
3. **In-tunnel TLS cert pinning rollout (Ticket 4):** Should `tsnetbridge` enforce the pinned Quark TLS SHA-256
   everywhere (including on Autobutler's default server) right away, or enforce it immediately for custom/community
   control servers and roll it out with fallback telemetry on the default server first?
4. **Direct WireGuard client path (Ticket 7):** For v1 of Direct WireGuard, is exporting a standard WireGuard QR code
   for the official WireGuard app sufficient (covers iOS, Android, macOS, Windows, Linux with minimal maintenance), or
   do you also want `wireguard-go` embedded directly inside the Quark Flutter app?
5. **`#4274` tie-breaker if `#4469` looks good:** If `#4469` shows UDP `41641` (#4273) punches through directly on
   most networks and public-DERP latency is <= 60 ms, do you still want Autobutler to run embedded DERP + STUN on
   `3478` (for independence from Tailscale Inc.'s public relays, accepting VM egress cost), or drop the dead `3478`
   rule on Autobutler's VM and keep embedded DERP only in the self-hosted recipe?
6. **Away-from-home migration during a planned wind-down:** Should a phone authenticated over an existing remote
   tunnel be allowed to tap **Update remote access now** to pair onto a newly configured control server (so traveling
   family members don't have to wait until they return home), or should device pairing remain strictly home-Wi-Fi-only?
