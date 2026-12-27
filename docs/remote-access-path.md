<!-- cspell:words netcheck natpmp upnp tsnetbridge tftpl ODROID -->

# Remote access: direct or relayed? (#3883)

Away from home, image loads were taking 3–4 s even on a fast link. The likely cause is that phone↔Quark
traffic was going through a shared public relay instead of a direct peer-to-peer path. Until now nothing
recorded which path was in use. This page covers what each side now records, how to take the measurements
the issue asks for, and what the code alone already shows.

Everything below is debug tooling. None of it is shown to users, and none of it holds a key, token,
account name, file path, or full IP address (the #3613 redaction rules). A direct path is labeled only
`lan` or `internet`, by whether the address is private.

## What is recorded

### On the Quark

- **Server log.** The remote-access node reads its peers every 15 s and logs a line when a peer first
  carries traffic and again each time it moves between direct and relayed:

  ```text
  [remote] path to iOS peer 1: relay (nyc)
  [remote] path to iOS peer 1 changed: relay (nyc) -> direct (internet)
  ```

  It also logs the network check when the first one lands and whenever it changes:

  ```text
  [remote] network check: udp=true ipv4=true ipv6=false mapping-varies-by-destination=no upnp=no nat-pmp=no pcp=no relay=nyc (18.2 ms)
  ```

  `mapping-varies-by-destination=yes` means a symmetric NAT, which hole punching usually cannot get
  through. `upnp`, `nat-pmp` and `pcp` say whether the router offers port mapping. Peers are named by OS
  and the order they were first seen, never by their key or hostname.
  (`watchPaths` in `internal/settings/remote.go`)

- **Admin endpoint.** `GET /api/v1/settings/remote-access/paths` (admins only) returns the same data
  on demand: `connected`, the last `network` check, and one entry per peer with `path` (`direct`, `relay`,
  `peer-relay`, `idle`), `network`, `relayRegion`, `lastHandshake`, `rxBytes` and `txBytes`. The network
  check refreshes on its own every half minute or so while the node is active. `at` gives its age.
  Add `?refresh=true` to run a new check first; the answer waits up to 10 seconds for it.

### On the phone

The bridge (`packages/tailnet_flutter/cmd/tsnetbridge/diag.go`) keeps:

- the Quark peer's current path, relay region, last handshake and byte counts;
- the phone's own network check: UDP, whether its NAT maps per destination, router port mapping, and
  its preferred relay's latency;
- the last 32 path changes, each with a timestamp, read every 5 s while the node runs;
- the last 64 requests the local proxy carried, each with its route (only the first segment after
  `/api/v1`, so `files` or `thumbnails`), status, time to response headers, time to the end of the body,
  and size.

`EmbeddedTunnel.peerStatus()` returns all of that. `EmbeddedTunnel.ping(count: n)` pings the Quark `n`
times inside the tunnel, which reports min/avg RTT and whether the answer came direct or via a relay. It
also opens `n` TCP connections to the Quark through the tunnel, the same dial the proxy makes. A **debug
build** logs new path changes and request timings to the `tailnet.tunnel` log every 30 s
(`TunnelPathLog`), then pings the Quark three times and logs one summary line:

```text
summary: path relay (nyc); tunnel ping 3/3 min 41.2 avg 44.0 ms via relay (nyc); tcp ping 3/3 min 43.0 avg 47.5 ms; nat udp=true mapping-varies-by-destination=no upnp=no nat-pmp=no pcp=no; relay latency 18.2 ms
```

`nat` and `relay latency` are the phone's own network check. Release builds log none of this and never
ping. The pings count as traffic, so a debug build's path does not go idle while the app is open.

## In the app (#4469)

A release build can take most of the measurements below without a debugger. **Settings › General › This device ›
Connection speed** asks which network the device is on (home Wi-Fi, other Wi-Fi, mobile data, phone hotspot), then
records the route (home network, direct, or relayed, read before and after the download so an upgrade from relay to
direct shows), the tunnel and TCP round trips, and a timed 10 MiB download from
`GET /api/v1/settings/remote-access/measure`. It keeps the last result per network and shows each in plain words.
**Copy results** gives one line per network in the terms of the table below, with the phone's network check and, for an
admin, the Quark's. Run it once on each network and paste the copied results into #4469.

It does not time the thumbnail grid, and it reads the path right after the download, not two minutes later. Check
again after two minutes for that column, and take the grid time by hand.

## How to measure

For each network in the matrix:

1. Fully close and reopen the app (a cold node, #3882). Open Photos and let the thumbnail grid load.
   Note the time from opening the page to a full grid.
2. Open one full-size image and one large folder listing. In the `tailnet.tunnel` log, read the
   `request thumbnails …`, `request files …` lines for headers and body times.
3. Read the newest `summary:` line in the `tailnet.tunnel` log (`flutter run` prints it, one every 30 s).
   Record its `path`, the `tunnel ping` and `tcp ping` min/avg, and its `nat` values for the phone.
4. Download a ~10 MB file and read its `bodyMs` and `bytes` from the request log. Throughput is
   bytes ÷ bodyMs.
5. On the Quark, run `GET /settings/remote-access/paths?refresh=true` and read the phone's entry and the
   Quark's network check. A phone that stays `relay` after traffic has flowed for a minute could not be
   reached directly.
6. Wait two minutes and read the `summary:` line again, to see whether the path upgraded from relay to
   direct.

| Network           | Path (cold → after 2 min) | Tunnel RTT min/avg | TCP RTT | 10 MB time | Grid load | Phone NAT | Quark NAT |
| ----------------- | ------------------------- | ------------------ | ------- | ---------- | --------- | --------- | --------- |
| Home Wi-Fi        |                           |                    |         |            |           |           |           |
| Coffee shop Wi-Fi |                           |                    |         |            |           |           |           |
| LTE/5G            |                           |                    |         |            |           |           |           |
| Phone tethering   |                           |                    |         |            |           |           |           |

For NAT, record whether the mapping varies by destination and which of UPnP, NAT-PMP and PCP answered.

The numbers need someone on each of those networks with a debug build and a Quark on the new code. Record
them in #3883.

## What the code already shows

These do not need measuring. They explain why a relayed path is likely and why it is slow when it happens.

- **The Quark's UDP port is fixed at 41641.** The appliance runs the system remote-access daemon
  (`services.tailscale` in `nix/modules/appliance.nix`), which listens on UDP 41641 on every start and
  opens it in the firewall; `nix/checks/appliance-eval.nix` fails if that changes. The daemon asks the
  router to map the port with UPnP, NAT-PMP or PCP (the network check says which it offers). On a router
  that offers none, forward UDP 41641 to the Quark by hand; otherwise a phone behind a NAT that maps per
  destination cannot reach it directly (#4273).
- **Every new node starts relayed.** Each node starts on its home relay and upgrades to direct only after
  disco pings succeed. The app restarts the phone's node after a background return that fails its health
  check (#3882), so each of those restarts begins cold.
- **The relays are public and shared.** The coordination server publishes the networking library's
  default relay map, and our own relay is off (iac `setup-headscale.bash.tftpl`). UDP 3478 is open on the
  coordination VM, but nothing listens on it.
- **Docker adds a NAT.** The Quark appliance runs the binary as a system service, so this does not apply
  there. A remote-access daemon in a container on bridge networking sits behind a second NAT unless its
  UDP port is published (`docs/container.md`).
- **TLS runs inside the tunnel.** The Quark reports its remote address as `https://<tailnet IP>:<HTTPS
  port>`, and the app's bridge reaches that listener with TLS 1.3 and only the hybrid X25519MLKEM768 key
  exchange (#5245). The WireGuard handshake is X25519 alone, so without this layer a recording taken on a
  shared relay could be decrypted once a large quantum computer exists. The bridge accepts only
  the certificate the app pinned at home (`tunnelTLS` in `cmd/tsnetbridge/proxy.go`, #5655), on the default
  control server and on a custom one, so a hostile control server cannot put its own node in the Quark's
  place. After the Quark's certificate changes, remote access stops until the user picks **Forget
  certificate** at home and trusts the new one. A Quark whose certificate a public CA vouches for at home has
  no pin, and its certificate is not checked in the tunnel. TLS costs CPU on the ODROID but adds no network
  round trip, and the request timings above include it. A Quark in plain-HTTP mode (`--insecure`) reports
  `http://` and gets no second layer.

## Recommendation

Pending the matrix above, the code-level findings point to three changes, in this order:

1. **Give the Quark's node a fixed UDP port**, and ask the router to map it with UPnP/NAT-PMP/PCP where
   available. Done: the node listens on UDP 41641 (#4273). The matrix above still needs a run on a router
   with port mapping on, to show the phone moving from relayed to direct.
2. **Run our own relay near users**: turn on the coordination server's embedded relay and a real STUN
   listener on 3478, or remove the dead 3478 rule if we stay on public relays. That bounds the cost of the
   relayed case (#4274).
3. **Keep the phone's node warm across resume** (#3882), so a return from the background does not throw
   away a direct path.
