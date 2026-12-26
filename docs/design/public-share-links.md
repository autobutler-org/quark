# Opening a share link from outside the household

<!-- cspell:ignore ALPN blocklist Gbit letsencrypt Mbit sharetunnel autocert cgnat issuewild ngrok nonces passthrough tailnet validationmethods webrtc -->

**Status: Proposed** ([#4211](https://github.com/autobutler-org/quark/issues/4211)). This is the design document only:
no app code changes. The owner has already chosen the architecture in the issue: a relay run by AutoButler that
forwards encrypted bytes by server name, with TLS ending on the Quark. This page works that choice out. The build
slices at the end are ticket drafts and have not been filed, and the [open questions](#open-questions) need an answer
before slice 3.

## The problem

Quark already makes links for people without an account: `/s/<token>` downloads a file or folder
([#1338](https://github.com/autobutler-org/quark/issues/1338), `internal/shares/`) and `/u/<token>` adds photos to an
album ([#4183](https://github.com/autobutler-org/quark/issues/4183), `internal/albums/guest_upload_serve.go`). Both
were built before this decision, and both only work for someone who can already reach the Quark: on the home network,
or on the household's tailnet. Grandma can do neither, so the link the app copies for her does not open.

## The design in short

| Question | Answer |
| --- | --- |
| **Path** | The Quark holds one outbound connection to a small relay. A visitor connects to `<id>.<share domain>`, and the relay forwards the raw TCP bytes to that Quark by the server name in the TLS handshake. |
| **Encryption** | TLS runs from the visitor's browser to the Quark. The certificate's private key is made on the Quark and never leaves it. The relay cannot read a link's token, a file name or a byte of a photo. |
| **What is exposed** | A separate router holding only `/s/` and `/u/`. Sign-in, `/api`, and the web app are not on it, so no setting or bug in the relay can reach them. |
| **Which links** | Only links made for people outside. Turning the feature on never publishes a link that already exists. |
| **Default** | Off. An admin turns it on for the household. |
| **Router setup** | None. The connection is outbound on TCP 443, so home NAT and CGNAT do not matter. |
| **Relay state** | A list of blocked Quarks and its own certificate. No accounts, no list of links, no logs of who visited. |

`<share domain>` stands for the domain in [open question 1](#open-questions).

```mermaid
sequenceDiagram
    participant V as Visitor's browser
    participant R as Relay (AutoButler)
    participant Q as Quark (at home)
    Q->>R: Control connection, outbound on 443, kept open
    V->>R: TLS ClientHello for <id>.<share domain>
    R->>Q: "Visitor waiting" + one-time nonce + visitor's address
    Q->>R: New outbound connection carrying the nonce
    R-->>Q: Replays the ClientHello, then copies bytes both ways
    V->>Q: TLS handshake finishes with the Quark's own certificate
    V->>Q: GET /s/<token> (encrypted, the relay cannot read it)
```

## Options considered

| Option | Verdict | Why |
| --- | --- | --- |
| **1. Our own relay with SNI passthrough** | **Chosen** | Works behind any NAT, keeps TLS end to end, and the relay is small enough to run as one stateless process. We carry the bandwidth. |
| 2. The household opens a port | Rejected as the answer | Fails the "no router setup" constraint and cannot work behind CGNAT. Someone who can do it may still put their own reverse proxy in front of a Quark today. |
| 3. Cloudflare Tunnel, ngrok and similar | Rejected | An ordinary web tunnel ends TLS at the provider, so a third party could read the photos. Their raw TCP modes need an account per household or software on the visitor's side. |
| 4. Peer to peer in the browser (WebRTC) | Rejected | Needs a page we host to run the code, which makes that page the thing you must trust, and it still needs a relay when the direct path fails. |

Two shortcuts inside option 1 are also rejected:

- **Joining the relay to each household's tailnet.** It would reuse the existing tunnel, but the relay would become a
  device inside every home's network, able to reach the sign-in page. Today Headscale's one grant lets a household's
  devices reach only each other, and that should stay true.
- **One wildcard certificate shared by all Quarks.** Every Quark would hold the same private key, so one opened
  device could impersonate all of them.

## The relay

### Naming a Quark

The first time public links are turned on, the Quark makes an Ed25519 key pair and stores the private half in
settings, next to the household credential (`pkg/util/settingsutil`), so it follows a backup to a replacement device.
Its public name is derived from the key:

```text
id = first 20 characters of lowercase base32(SHA-256(public key))     (100 bits)
```

The relay checks a Quark by asking it to sign a fresh nonce together with the relay's own host name, then recomputing
the id. A name cannot be claimed by anyone without the key, and the relay needs no registration step and no database.

The id is not derived from the household name, the device id or the Headscale household. It ends up in public
certificate logs, so it must say nothing about the home. It does tie together every link from one Quark; an admin can
choose **Get a new address**, which makes a new key and breaks every link already sent.

If two Quarks present the same key, as after restoring a backup while the old device still runs, the newer connection
wins. The relay tells the older one it was replaced, and that Quark stops reconnecting and shows it in Settings.

### Carrying a visitor

1. The Quark keeps one TLS connection open to `relay.<share domain>:443` and answers a ping every 30 seconds.
2. The relay accepts a visitor on the same port and reads the TLS ClientHello, up to 16 KiB and for at most 10
   seconds. It has to be read to the end of the handshake record: the hybrid post-quantum key share makes it larger
   than one packet.
3. If the name is a connected Quark's, the relay sends that Quark a one-time nonce and the visitor's address. The
   Quark opens a second connection to the relay and presents the nonce, and the relay joins the two.
4. A nonce works once and dies after 10 seconds.

One extra connection per visitor costs a couple of round trips at the start. In return each visitor gets their own
TCP flow control, so one slow phone cannot stall another, and there is no multiplexing library to add: both ends are
the Go standard library. A browser reuses its connection over HTTP/2, so it pays that cost about once per visit.

The relay listens on TCP 443 and nothing else:

- **Port 80 stays closed.** A redirect from `http://` would arrive too late: the token would already have crossed the
  network in the clear.
- **An unknown or offline name is closed.** The relay has no certificate for it, so it cannot show a friendly page,
  and the visitor sees the browser's own "can't connect" message. A relay able to show that page would also be able
  to impersonate the Quark. The app instead warns the person sharing when the Quark is not connected.

### Limits on the relay

It cannot inspect content, so it limits what it can count. Starting values, all relay settings:

| Limit | Value |
| --- | --- |
| Open visitor connections per Quark | 64 |
| New visitor connections per address (IPv6 by /64) | 20 per 10 seconds |
| New Quark ids per address | 5 per hour |
| Throughput per Quark | 100 Mbit/s |
| Volume per Quark | 100 GiB per day, then connections are refused until the next day |
| Idle visitor connection | Closed after 5 minutes without a byte |

An operator can block an id. The blocklist is a file on the relay and the only thing it holds that names a Quark.

### Abuse

Any public tunnel attracts people who want to host something bad, and the software is open source, so the relay cannot
prove that the other end is a Quark. The defenses are:

- **A domain of its own.** If a browser vendor ever blocks it as dangerous, `autobutler.org` and remote access are
  unaffected. This is the main reason not to use `share.autobutler.org`.
- The limits above, which make it a poor place to host anything popular.
- A published abuse address, and blocking by id. The report has to include the link's host name, because we cannot
  look inside a link to check it. Blocking an id cuts every link from that Quark.

## Certificates and DNS

### Certificates

The Quark gets its own certificate for `<id>.<share domain>` from Let's Encrypt with the TLS-ALPN-01 challenge. That
challenge is answered inside a TLS handshake on port 443, so it passes through the relay like any visitor, and neither
the Quark nor the relay needs a DNS credential. `golang.org/x/crypto/acme/autocert` does this and `x/crypto` is
already a dependency. It must accept exactly one host name, so a scanner cannot make it request others.

The account key and certificate live under the data directory in `certs/public/`, apart from the self-signed
certificate the apps pin (`pkg/util/tlsutil`), which does not change. This listener allows TLS 1.2 as well as 1.3,
because a visitor's old tablet is not ours to upgrade.

After connecting, and once a day, the Quark opens its own public address through the internet and checks that the
certificate it receives holds its own key. The first check also triggers issuance, so the wait happens when the admin
turns the feature on and not when Grandma taps the link.

**The issuance limit needs action before launch.** Let's Encrypt allows
[50 new certificates per registered domain every 7 days](https://letsencrypt.org/docs/rate-limits/). Without a change,
only about 50 new households a week could turn this on. Renewals of the same name do not count toward it. Two steps:

1. Ask Let's Encrypt for an override on the share domain, using their form.
2. Submit the share domain to the [Public Suffix List](https://publicsuffix.org/submit/). The reason is isolation:
   browsers then treat two Quarks as unrelated sites that cannot set cookies for each other. It also makes each Quark
   its own registered domain, but the list
   [refuses entries whose only purpose is avoiding rate limits](https://github.com/publicsuffix/list/wiki/Guidelines),
   so step 1 is not optional. The list also requires at least two years left on the domain's registration.

Until the override is granted, the Quark shows "Setting up your address" and retries at the time the error names.
Certificate lifetimes are [shrinking to 45 days by 2028](https://letsencrypt.org/2025/12/02/from-90-to-45), so
renewal has to be tested with short-lived certificates, not assumed.

### DNS

One new zone, never changed when a household joins:

| Name | Record | Value |
| --- | --- | --- |
| `*.<share domain>` | A | The relay's reserved address |
| `<share domain>` | CAA | `0 issue "letsencrypt.org; validationmethods=tls-alpn-01"` |
| `<share domain>` | CAA | `0 issuewild ";"` (nobody may issue a wildcard) |
| `_psl.<share domain>` | TXT | The Public Suffix List pull request |

IPv4 only at first: IPv6-only mobile networks translate to it.

## Threat model

### What AutoButler's relay can see

| The relay sees | The relay cannot see |
| --- | --- |
| The visitor's IP address, and the home's | The link's token, so it cannot open a link itself |
| Which Quark id was visited, and when | File, folder and album names |
| How many bytes moved in each direction | Photos, uploads, passwords, or the page itself |

Sizes and timing alone can hint at things, such as "someone downloaded about 4 GB on Sunday". The visitor's internet
provider sees the host name too. The hosting provider sees the same traffic the relay does.

The relay writes no visitor address and no per-visit line to its log. It keeps in memory what the limits need, and
exports only totals: Quarks connected, visitors open, bytes, refusals. Connecting a home address to an id is possible
while a Quark is connected, and we should say so in the privacy policy instead of claiming the relay knows nothing.

### What each attacker can do

| Attacker | What they get | What stops the rest |
| --- | --- | --- |
| Someone who breaks into the relay | The table above, and the power to cut service | TLS ends on the Quark; the relay holds no keys |
| **AutoButler itself, or someone controlling both the relay and DNS** | **Could obtain its own certificate for a Quark's name and pose as that Quark to new visitors** | Nothing prevents it, because we own the domain. It cannot be silent: every certificate is published in [public logs](https://crt.sh), and the original traffic cannot be decrypted afterward |
| A scanner reading those logs | Finds the id within minutes and sees 404 | Only `/s/` and `/u/` exist, and tokens are 256 bits |
| Someone who was forwarded a link | Opens it | Expiry, revoking, and the optional password. This is what a link is |
| A visitor sending a fake `X-Forwarded-For` | Nothing | The public router trusts no proxy headers; the address comes from the relay |
| A lying relay sending false visitor addresses | Weakens the per-address limits | Per-link and whole-listener limits do not use the address |
| Someone flooding a home's connection | Slow links, at worst a refused relay connection | Relay limits first, then the Quark's own. The app's traffic does not pass through this listener |

The bold row is the honest limit of the design and belongs in the privacy policy in plain words. A household that does
not accept it leaves the feature off, or uses the apps, which pin the Quark's own certificate.

## The Quark side

### A router with only the public pages

`shares.Register(engine, deps)` and `albums.RegisterGuestUploads(engine, deps)` already take the engine to mount on.
The public listener gets a **second gin engine** and calls just those two. The main engine keeps serving both, so
links at home work as they do now.

- The listener is an in-process `net.Listener` fed by the tunnel. It opens no port, so the NixOS firewall and
  `nix/modules/appliance.nix` do not change.
- `SetTrustedProxies(nil)`, with the connection's remote address set to the visitor's. Handing these connections to
  the main engine would be wrong even with a path filter: it trusts loopback proxies and has the web app as its
  fallback route.
- A request whose `Host` is not the Quark's public name gets 421, and anything unmatched is a plain 404.
- `Strict-Transport-Security` on every response. No cookie is ever set or read.
- A test lists the engine's routes and compares them with a written-out list, so adding a route to the public side
  takes a deliberate edit.

This is the shape any later public page uses: a `Register`-style function mounted on both engines, addressed by a
token in the path, with its own line in that test.

### Changes the existing pages need first

These were found reading the current code. The first four are worth fixing even if the relay is never built.

1. **`GET /s/<token>` downloads at once.** Chat apps fetch a link to draw a preview, some of them from the company's
   servers. Pasting a link into such an app would hand it the photo and count as a visit. `GET` should return a small
   page with the item's name, size and a **Download** button, and `POST`, which the password form already uses, should
   send the file. A link that has a password shows no name until it is entered. The page carries no preview image. The
   cost is that a broken download starts over, because a `POST` cannot resume.
2. **Tokens are written to the access log.** `redactQuery` (`pkg/util/serverutil/helpers.go`) hides credentials in the
   query string only, and these tokens are in the path. `/s/` and `/u/` paths need redacting too.
3. **A disabled account's download links keep working.** The guest upload page checks that the owner is active;
   `serveShare` does not.
4. **Public pages share the sign-in rate limiter.** `AuthRateLimiter` counts both, so opening links spends the same
   allowance as signing in. The public pages need their own instance.
5. **Passwords need a limit per link.** Today the limit is per address, which many addresses can get around, and each
   guess costs a bcrypt run on a small board. Allow 10 wrong guesses per link per 15 minutes, and check at most two
   passwords at a time across the public listener.

The public engine also gets its own zip slots, so visitors downloading folders cannot use up the household's, and at
most 16 requests in flight. Addresses are limited by /64 for IPv6, as `LoginGuard` already does. Uploads and downloads
already stream, and the per-link upload caps stay as they are.

### Which links are public

`share_links` gains one column:

```sql
ALTER TABLE share_links ADD COLUMN public BOOLEAN NOT NULL DEFAULT FALSE;
```

It belongs in the database because the row it describes is already there, and the default is compatible with the
previous release. The public engine answers 404 for a link where it is false, with the same page as an unknown token.
Every existing link therefore stays at home until its owner says otherwise.

A public link must expire. **Never** is not offered, the most is one year, and the default stays 7 days. The server
enforces this when a link is created, extended or made public.

### API

Everything here is additive.

| Endpoint | Change |
| --- | --- |
| `GET /api/v0/settings/public-links` | Admin only. `enabled`, `state`, `host`, and `message` when something is wrong |
| `PUT /api/v0/settings/public-links` | Admin only. `{"enabled": true}` |
| `POST /api/v0/settings/public-links/reset` | Admin only. Makes a new address and breaks the links already sent |
| `POST`, `PATCH /api/v0/shares` | Accept `public`. Refused with 409 when the feature is off, 400 when the link would never expire |
| `POST`, `PATCH /api/v0/albums/{id}/guest-upload-links` | The same |
| Both lists | Each link gains `public` and, when it is public, `url`: the full address to copy |

`state` is one of `off`, `connecting`, `getting_certificate`, `on`, `unreachable` and `replaced`. The server returns
`url` because only it knows the public name; the app keeps building the address itself for a link that stays at home
(`ShareLinksService.resolveUrl`).

Turning the feature off closes the tunnel at once and keeps the key, so turning it back on revives the same links.
Turning it on, turning it off and resetting are written to the audit log. Changes publish `share_links_changed`.

Two cases are out: multi-instance mode, where remote access is already off, refuses to turn this on; and a Quark in
`--insecure` mode works normally, since this listener has its own certificate.

`QUARK_SHARE_RELAY` overrides the relay's host name. That is for tests and for a household running its own relay, which
[remote access without Autobutler's server](./remote-access-independence.md) wants to be possible. If the relay
disappears, public links stop and nothing else does.

### In the app

- **Settings › Network** gets **Links for people outside your home**, off, with one sentence: *"People you send a link
  to can open it from anywhere. AutoButler passes the traffic along but can't see what's in it."*
- The Share sheet and the guest upload sheet get a choice of who can open the link: **Anyone with the link** or **Only
  on your home network**. The first is preselected when the feature is on. When it is off, an admin sees a shortcut to
  the setting and everyone else sees a note to ask an admin.
- The link list shows which links are public, and a warning when the Quark is not connected to the relay.
- None of this text says relay, tunnel, SNI or certificate.

Turning this on does not require Remote Access, and the reverse.

## Infrastructure changes (`autobutler-org/iac`)

A new `digitalocean/modules/share-relay`, modeled on `digitalocean/modules/headscale` and called from
`digitalocean/autobutler`:

- **A Droplet of its own**, in the same region as Headscale. Not the same machine: nginx already holds port 443 there,
  and a flood or an address block aimed at public links must not take remote access down with it.
- A reserved IP with `prevent_destroy`, because the wildcard record points at it.
- A firewall allowing TCP 443 from anywhere and SSH from the operator's addresses. Nothing else.
- The new DNS zone and the records above.
- A systemd unit running the relay as an unprivileged user, built from a tag of the quark repository the way
  `provisioning/` is built from a tag today.
- A small data volume for the blocklist and the certificate for `relay.<share domain>`, so replacing the Droplet does
  not unblock anyone.
- An alert on outbound transfer, on the process being down, and an outside check that opens a test link.

The relay's code goes in this repository as `cmd/share-relay`, with the shared protocol in `pkg/sharetunnel`, so both
ends are tested together and anyone can read exactly what the relay does.

### Cost

Every byte a visitor moves enters the relay once and leaves it once. DigitalOcean charges nothing for the first and
[$0.01 per GiB](https://docs.digitalocean.com/platform/billing/bandwidth/) for the second beyond the included pool.
Before that included amount:

| Households using it | Each moves per month | Total | Transfer cost per month | Average rate |
| --- | --- | --- | --- | --- |
| 500 | 2 GiB | 1,000 GiB | $10 | 3 Mbit/s |
| 3,000 | 5 GiB | 15,000 GiB | $150 | 49 Mbit/s |
| 3,000 | 20 GiB | 60,000 GiB | $600 | 196 Mbit/s |

The per-household volumes are guesses, not measurements. Transfer is the cost that grows; the Droplet itself is small
because the relay only copies bytes. Peaks are the other limit: ten times the average in the last row is about 2 Gbit/s,
more than one small Droplet should be trusted with. At that point add relays and point part of the wildcard at each by
giving ids a shard letter, which is not worth building now.

One relay means a restart drops the transfers in progress. Quarks reconnect within seconds, with a random delay so that
thousands do not arrive at once.

## Build slices (ticket drafts, not filed)

| # | Slice | Repository | Size | Depends on |
| --- | --- | --- | --- | --- |
| 1 | Make the existing public pages safe to publish | quark | M | None |
| 2 | Relay and tunnel protocol | quark | M | None |
| 3 | Register the domain, request the certificate override, submit to the Public Suffix List | Owner | S | Questions 1 and 2 |
| 4 | Relay infrastructure | iac | M | 2, 3 |
| 5 | Public listener, certificate and settings API | quark | L | 1, 2 |
| 6 | Per-link choice: column, rules and `url` | quark | S | 5 |
| 7 | App: setting, share sheets and link list | quark | M | Stacked on 5 and 6 |
| 8 | Privacy policy, user journeys and architecture docs | quark | S | 7 |
| 9 | Trial with real households, then load test | quark, iac | S | 4, 7 |

1. **Existing pages.** The five items under
   [Changes the existing pages need first](#changes-the-existing-pages-need-first). Done when a plain `GET` never
   returns file bytes, no token appears in the access log, a disabled account's link answers 404, opening links does
   not slow sign-in, and the eleventh wrong password on a link is refused from a new address.
2. **Relay.** `cmd/share-relay` and `pkg/sharetunnel`. Done when a test sends a TLS connection through a real relay to
   a test server and the bytes the relay handles never contain the plaintext, and a fuzz test covers the ClientHello
   reader. Tests also cover a wrong key, a replayed nonce, a second Quark with the same key, a visitor who sends
   nothing, and every limit.
3. **Accounts and domain.** Needs a person, and the approvals take time, so it starts early.
4. **Infrastructure.** Done when a test Quark's link opens from a phone on mobile data and the relay's log holds no
   visitor address.
5. **Listener.** Done when the route-list test passes, `/`, `/api/v0/auth/login` and `/health` answer 404 on the public
   name, a forged `X-Forwarded-For` changes nothing, and a certificate is issued and renewed against Let's Encrypt's
   test server, [Pebble](https://github.com/letsencrypt/pebble).
6. **Per-link choice.** Done when a link that existed before the upgrade answers 404 on the public name, and no path
   leaves a public link without an expiry.
7. **App.** Done when copying a public link gives an address that opens in a private browser window off the network.
8. **Docs.** The privacy policy states the tables under [Threat model](#threat-model), including the bold row, and
   adds the relay to the optional connections. `JN-FB-065`, `JN-PH-097` and `JN-ST-052` cover opening from outside.
9. **Trial.** Measure transfer per household to replace the guesses above, throughput and CPU on the ODROID-N2+ and
   Raspberry Pi 4B (the bytes are encrypted twice on the way out), and memory with 3,000 idle Quarks connected.

## Open questions

1. **Which domain?** A short new one is recommended, registered for at least three years, over
   `share.autobutler.org`. People will read it in a chat and decide whether to trust it.
2. **Who answers abuse reports, and how fast?** The domain should not go live without a mailbox somebody reads.
3. **Is 100 GiB a day per Quark right?** It lets one household cost at most about $30 a month. Lower is cheaper; too
   low and a wedding video stops halfway.
4. **Should Anyone with the link be preselected once an admin turns this on?** Recommended, because someone making a
   link usually wants it to open. The cautious choice is to preselect the home network.
5. **Is the certificate caveat acceptable?** AutoButler could technically pose as a Quark on its public name, and only
   a public record would show it. Any design where we own the domain has this. The alternative is a domain the
   household owns, which could be added later for people who want it.
