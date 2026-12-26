# Voice calls in Chat

<!-- cspell:ignore apns audioswitch autogroup callkit cgnat cryptor derp dtls ICEUDP insertable jitpack libwebrtc Mbit pion pushkit sframe srtp stun tailnet tailscaled tsnet tsnetbridge voip webrtc -->

**Status: Proposed** ([#2431](https://github.com/autobutler-org/quark/issues/2431), part of
[#2414](https://github.com/autobutler-org/quark/issues/2414)). This is the design document only: no app code changes,
and nothing here is built until the owner answers the [open questions](#open-questions-for-the-owner). The build
slices at the end are ticket drafts and have not been filed.

It covers what the issue and its triage asked for: 1:1 calls and their sealed signaling, calls away from home, group
voice and how to measure what a Quark can carry, and calls while the phone app is in the background. Video and screen
sharing are out of scope.

## The design in short

| Question | Recommendation |
| --- | --- |
| **1:1 media** | WebRTC through `flutter_webrtc`, Opus audio, directly between the two devices at home. DTLS-SRTP makes it end to end encrypted. |
| **Signaling** | Offers, answers and candidates are encrypted under the direct message's channel key, signed by the sender's identity key, posted over REST, and delivered on the existing `/api/v1/events` socket. |
| **Away from home** | A TURN server inside the Quark (`pion/turn`), reached **through the tunnel the app already has**. No router port, no third-party STUN or TURN server, nothing new exposed to the internet. |
| **What that needs** | The app's tunnel carries only HTTP today, and WebRTC cannot use it. `tsnetbridge` gains one loopback UDP forwarder to the Quark's TURN port. This is the riskiest assumption, so a spike comes first. |
| **Group voice** | An SFU inside the Quark (`pion/webrtc`) that forwards audio it cannot decrypt: each frame is encrypted with a key derived from the channel key. No participant count is promised until it is measured on both supported boards. |
| **iPhone in the background** | CallKit, woken by a VoIP push through the existing `cmd/push-relay`. The push carries no name and no channel. |
| **Android in the background** | A `phoneCall` and `microphone` foreground service during a call. Ringing with the app closed needs the existing opt-in **Instant chat alerts**; there is no Firebase. |
| **Where state lives** | In the Quark's memory. No table and no migration. A missed call is an ordinary encrypted chat message posted by the caller. |

## What exists today

Checked against `main` when this was written.

| Piece | What it does now | What calls need from it |
| --- | --- | --- |
| Events socket (`internal/system/events.go`) | One-way, Quark to app. Subscribers are lossy (`SubscribeLossy`), and there is no replay after a drop. | Signals go up over REST, and there must be a REST read to recover a missed one. |
| Event audiences (`accessutil.FilterEvent`, `Audience` on chat events) | `chat_typing` reaches only a channel's readers and is never stored. | Call events follow the same pattern. |
| Cross-instance relay (`pkg/util/eventbus/relay_codec.go`) | Payloads over 7,500 bytes are replaced by a `resync`. | Calls are off in multi-instance mode, so this does not apply. |
| Channel keys and identities (`docs/chat-security.md`) | X-Wing grants, a versioned key per channel, Ed25519 identity keys, local pins and safety numbers (#2748). | All reused. Nothing new is stored or wrapped. |
| Remote access on the Quark (`internal/settings/remote.go`, `nix/modules/appliance.nix`) | The host's `tailscaled` owns `tailscale0`, which the appliance firewall trusts. | A UDP port on the Quark is already reachable through the tunnel on the appliance, if the household's grant allows UDP (to confirm in the spike). |
| Remote access in the app (`packages/tailnet_flutter/cmd/tsnetbridge`) | A userspace node with **no system network interface**, reached only through an HTTP proxy on `127.0.0.1`. It never listens on the tailnet. | WebRTC opens its own UDP sockets, so it cannot see the tunnel at all. See [Away from home](#away-from-home). |
| iOS wake pushes (`cmd/push-relay`, `internal/push/dispatcher.go`) | One fixed `alert` push per new chat message, held back 2 seconds to merge bursts. The Xcode target and the relay's deployment still wait on the owner's Apple setup (`ios/NotificationServiceExtension/README.md`). | A second push type, sent at once. |
| Android instant alerts (`ChatAlertsForegroundService.kt`) | Opt-in `remoteMessaging` service that holds the events socket open. Without it, a closed app checks every 15 minutes. | The only way a closed Android app can ring. |
| Microphone | `RECORD_AUDIO` and `NSMicrophoneUsageDescription` are declared for voice memos (#4930). | The iOS text says the recording is saved on the Quark, which is wrong for a call and has to change. |

## Placing a 1:1 call

A call belongs to a **direct message with exactly two people**. That gives it a channel id, a key both people hold,
and an audience, with no new membership rules. A group direct message uses [group voice](#group-voice) later.

```mermaid
sequenceDiagram
    participant A as Caller's device
    participant Q as Quark
    participant B1 as Recipient's phone
    participant B2 as Recipient's tablet
    A->>Q: POST /chat/channels/{id}/calls (sealed offer)
    Q-->>A: 201 with relay credentials
    Q-->>B1: chat_call_ringing
    Q-->>B2: chat_call_ringing
    B1->>Q: GET /chat/calls (reads the sealed offer)
    B1->>Q: POST /chat/calls/{callId}/answer (sealed answer)
    Q-->>A: chat_call_answered (sealed answer)
    Q-->>B2: chat_call_answered (stops ringing)
    A->>Q: POST /chat/calls/{callId}/signals (sealed candidates)
    Q-->>B1: chat_call_signal
    Note over A,B1: Audio flows device to device, or through the Quark's TURN server
    B1->>Q: POST /chat/calls/{callId}/end
    Q-->>A: chat_call_ended
```

### Call states

| State | Enters when | Leaves when |
| --- | --- | --- |
| `ringing` | The offer is accepted by the Quark | Answered, declined, canceled, or 45 seconds pass |
| `active` | The first answer arrives. A second device's answer gets 409 and stops ringing. | Either side ends it, or both accounts have had no events socket for 60 seconds |
| `ended` | Any of the above, with a reason: `ended`, `declined`, `canceled`, `missed` | Dropped from memory at once |

- An account is in one call at a time. A second caller gets 409 `busy`, and the recipient sees the missed call.
- If both people call each other at once, the second offer gets 409 with the first call's id, and that app answers it.
- **A Quark restart does not cut a direct call**, because the audio does not pass through it. Each side also sends
  `end` on a WebRTC data channel, so hanging up works while the Quark is away. A call relayed through the Quark drops
  and is not resumed.
- Moving from Wi-Fi to mobile data triggers an ICE restart, which is one more sealed signal each way.

### Routes and events

All of them need the `chat` app and a signed-in account.

| Route | Purpose |
| --- | --- |
| `POST /api/v1/chat/channels/:id/calls` | Start a call with the sealed offer. Needs `send_messages`. Returns the call and relay credentials. |
| `GET /api/v1/chat/calls` | The caller's own ringing and active calls, with the sealed signals addressed to them. Read after every reconnect and when a push wakes the app. |
| `POST /api/v1/chat/calls/:callId/answer` | First device wins. Returns relay credentials. |
| `POST /api/v1/chat/calls/:callId/signals` | One sealed candidate batch or ICE restart, addressed to the other device. |
| `POST /api/v1/chat/calls/:callId/end` | Decline, cancel or hang up. |

Events `chat_call_ringing`, `chat_call_answered`, `chat_call_signal` and `chat_call_ended` go to the two accounts and no
one else: not an admin, and not a delegated manager. That is the rule `chat_typing` already has.

Because the socket drops events, the Quark keeps each call's sealed signals in memory until the call ends, at most 64
per call and 16 KiB each, and `GET /chat/calls` returns them. Handlers follow the usual split: they read the request,
call a `CallRegistry` in `internal/chat/`, and map the result. Writes share the per-account chat limiter, and starting
a call has a stricter one so that nobody can make a phone ring all day.

**Multi-instance mode has no calls.** The registry and the relay live in one process, so starting a call returns 409
`multi_instance`, as casting to a TV does today.

### What a signal looks like

```text
body       = JSON {kind, sdp or candidates, sentAt}
signature  = Ed25519("quark-chat-call-v1" 0x00 || be64(channelId) || be64(senderUserId) || callId
                     || fromDevice || toDevice || be32(seq) || BLAKE2b-256(body))
ciphertext = nonce || XChaCha20-Poly1305(channelKey, signature || body,
                     aad = "quark-chat-call-v1" 0x00 || be64(channelId) || be64(keyVersion) || callId
                           || fromDevice || toDevice || be32(seq))
```

`callId` is 16 random bytes from the caller. `fromDevice` and `toDevice` are 16 random bytes each app makes when it
starts; the first offer uses all zeros for "any device". `seq` counts up per sending device, and a receiver drops one
it has already seen.

- **Why encrypt:** the offer holds the device's network addresses and the DTLS certificate fingerprint. The Quark must
  not be able to read the first or replace the second. Replacing the fingerprint is how a server would put itself in
  the middle of a WebRTC call.
- **Why sign as well:** the channel key is shared, so encryption alone proves only that a member sent it. The signature
  ties the fingerprint to the key a device has pinned, so **comparing safety numbers in Chat also covers calls**. A
  signal from a key that disagrees with the pin is refused, and the call does not connect.
- **Replay:** the Quark could replay an old offer and make a phone ring. The call cannot connect, because the caller
  no longer has that certificate's private key. A device ignores a `callId` it has already handled.

### Limits on who can call

- **No calls in anonymous channels.** A voice identifies a person, and a direct connection shows an address.
- **Do Not Disturb, quiet hours and a muted conversation** stop the ring on that account. The caller is not told why;
  the call simply is not answered.
- **A deleted or turned-off account** ends its calls when its events socket closes.
- **In a browser** the page needs HTTPS or `localhost` before it may use a microphone. On a Quark served over plain
  HTTP the call button is hidden, with a line saying to use the app.

### Missed calls

When a call ends, the caller's app posts one ordinary encrypted message to the conversation, in the shape stickers use,
so an older app still shows the text: `{"v":1,"text":"Missed call","attachments":[],"call":{"outcome":"missed"}}`. A
finished call carries its length instead. The unread badge, history, search and retention then work with no new code.

If the caller's app dies first, no entry is posted. That is accepted for the first version.

## Away from home

### How two devices find each other

| Where they are | Path | Works today without new code? |
| --- | --- | --- |
| Both on the home network | Directly, using their local addresses | Yes, once WebRTC is in the app |
| Both at home, but the router keeps Wi-Fi devices apart or on separate networks | Through the Quark | Needs the TURN server and an open port on the home side |
| One or both away | Through the Quark, over the existing tunnel | Needs the TURN server **and** the tunnel change below |
| Both away, both with public IPv6 and permissive firewalls | Sometimes directly | A bonus. Nothing depends on it. |

### Options

| | A. TURN on a router port | B. TURN through the existing tunnel | C. A relay in the cloud |
| --- | --- | --- | --- |
| Router setup | Forward UDP 3478 by hand or by UPnP | None | None |
| Behind carrier NAT (CGNAT) | Does not work | Works | Works |
| Exposed to the internet | A UDP service on the home's public address | Nothing new | The relay |
| Third party in the path | None | Only what remote access uses today, which sees encrypted packets | Whoever runs the relay, which also learns who calls and when |
| Cost to run | None | None | Bandwidth, for good |
| Extra delay | Lowest | The trip through home, plus a DERP relay when the tunnel is not direct | The trip to the relay |
| New code | TURN server | TURN server and a UDP forwarder in `tsnetbridge` | TURN deployment, credentials service, billing question |

**Recommended: B.** It reuses the connection the household already set up, needs no router change, and works behind
CGNAT. A public port is not worth it: A helps only homes that can forward one, which are mostly the homes where the
tunnel is already direct. C is the same kind of standing dependency that
[remote-access independence](remote-access-independence.md) sets out to reduce.

This answers the issue's question: **TURN on the Quark is enough, and no separate relay is needed**, as long as remote
access itself works. If #4274 puts a relay nearer to users, calls get faster with it and need no change.

### How it fits together

```mermaid
flowchart LR
    subgraph away["Phone away from home"]
        w1["WebRTC"] -->|"TURN to 127.0.0.1"| f1["tsnetbridge UDP forwarder"]
    end
    f1 -->|"existing WireGuard tunnel"| t["TURN server in the Quark, UDP 3478"]
    subgraph home["Phone at home"]
        w2["WebRTC"]
    end
    w2 -->|"home network"| t
```

- **On the Quark:** `pion/turn` runs in the server process on UDP 3478, started only while a call exists. Credentials
  are per device, last 12 hours at most, and are refused once the call ends.
- **It relays only between callers.** An ordinary TURN server will send packets to any address a client names, which
  would let a signed-in guest reach the router or a camera. Here both devices take a relay address, the relay sockets
  are bound to loopback, `PermissionHandler` accepts only that address, and the relay socket drops a packet for any
  port that is not a live allocation. The TURN server can carry a call and nothing else.
- **On the phone:** `tsnetbridge` gets a call that opens a UDP socket on `127.0.0.1` and copies packets to the Quark's
  TURN port with `tsnet.Server.Dial("udp", …)`. One mapping per local source port, closed after a minute idle, and the
  destination is fixed to the Quark, so another app on the phone gains nothing by finding the port: TURN still asks for
  the call's credentials.
- **ICE settings:** local candidates plus the one TURN server. No STUN server is configured, so no outside company
  sees a caller's address.
- **A web browser away from home** reaches the Quark only on a machine running the system Tailscale app. That app
  gives the browser a real network interface, so it uses the Quark's TURN address directly.
- **macOS and Windows apps** have no tunnel yet (`tailnet_flutter` links a stub there), so they call at home only until
  [the desktop design](desktop-app.md) ships.

### Ports

- **Appliance:** UDP 3478 is added to `allowedUDPPorts` in `nix/modules/appliance.nix`, for callers at home whose
  devices cannot see each other. The backend runs unprivileged and cannot open it, the same reason 41910 is there. The
  tunnel side needs nothing, because `tailscale0` is a trusted interface.
- **Container:** the operator publishes UDP 3478. If it is not reachable, calls between devices on one network still
  connect, and others end with a plain message. `docs/container.md` gets a section beside the one on casting.
- **The port is never forwarded on the router**, and no document should suggest it.

### Cost of a relayed call

Estimated, not measured. Opus at 32 kbit/s in 20 ms frames is 80 bytes of audio and roughly 60 bytes of headers, 50
times a second, so about **55 kbit/s each way**. Inside the tunnel it is about 80 kbit/s. A call between two people who
are both away therefore uses about 160 kbit/s of the home's upload, and the same of its download.

Delay matters more than bandwidth. Two people who are both away pay for the trip to the house twice, and a DERP relay
runs over TCP, which turns lost packets into pauses. The remote-access measurements (#4469) are not in yet, so the
spike has to say how a relayed call sounds.

### The assumptions most likely to be wrong

1. **WebRTC on iOS and Android may refuse a TURN server on `127.0.0.1`**, since it binds its sockets to a network
   interface. Fallbacks, in order: TURN over TCP on loopback, then handing the plugin's socket a tunnel address, which
   would need changes to the plugin. The last one means a fork, so work stops there and goes to the owner.
2. **The household's tailnet grant may not allow UDP.** It is `autogroup:self` and lives in the `iac` repository,
   which was not checked for this document.
3. **iOS may stop the tunnel while the screen is locked.** During a call the app is running for audio, so it should
   not, but nothing in Quark has relied on that before.

## Group voice

A named channel, or a group direct message, gets a **Join voice** button. Nobody's phone rings: the channel shows who
is in voice, and people join when they like. Joining to listen needs `read_messages`, and speaking needs
`send_messages`, so no permission bit is added. Losing either takes effect during the call.

### Why a server in the middle

With a direct connection between every pair, each phone encodes and sends its audio once per other person. A
forwarding server (an SFU) takes one copy from each person and hands it to the rest, which saves battery and mobile
upload. It runs in the Quark with `pion/webrtc`, on a single UDP port, 3479 (`SettingEngine.SetICEUDPMux`). A device
away from home reaches it through the same TURN server, whose address filter gains that one port.

The alternative is a mesh with no server, which would do for three or four people. It is not planned, since it would
mean building and supporting two kinds of group call. It is the fallback if the frame encryption below does not hold
up on every platform, because a mesh is end to end encrypted with DTLS-SRTP alone.

### Keeping the Quark out of the audio

With an SFU, DTLS-SRTP ends at the Quark, so the audio needs a second layer that only members can open. The triage
named SFrame insertable streams. What `flutter_webrtc` 1.8.0 ships is its own `FrameCryptor`, available on every
platform the app targets, web included. It does the same job (AES-GCM per frame, with a key index), but **it is not the
RFC 9605 SFrame format**. Quark is the only client, so that is acceptable. The document that ships with it should say
"frame encryption" and not claim SFrame.

```text
frameKey = HKDF-SHA256(channelKey[version],
             info = "quark-chat-voice-v1" 0x00 || be64(channelId) || roomId || joinId)
keyIndex = version mod 16
```

- **`joinId`** is 16 random bytes made each time a device joins. The plugin builds its nonces from a stream id, a
  timestamp and a counter, so two senders, or one sender who rejoins, must never share a key. The shared-key mode the
  plugin offers is not used.
- **Removing someone** rotates the channel key, as it does now, and each sender moves to the new version. The SFU also
  drops that person's connection at once.
- **`joinId` and the device's DTLS fingerprint** are announced in a signal sealed and signed as above, so the Quark
  cannot add a participant nobody can see. A stream without a valid announcement is not played, and the app shows the
  number of people whose audio it is really receiving.
- **What it does not stop:** a member who works with the Quark could imitate another member's audio, because every
  member can derive every frame key. Messages have the same limit today.

### How many people: measure first

No number goes in the app, the store listing or the website until this is done. The arithmetic below only shows that
packets, and not bandwidth, are the likely limit. It assumes everyone is talking.

| People in voice | Streams the Quark sends | Packets sent per second | Sent in total |
| --- | --- | --- | --- |
| 4 | 12 | 600 | 0.7 Mbit/s |
| 8 | 56 | 2,800 | 3.1 Mbit/s |
| 16 | 240 | 12,000 | 13 Mbit/s |

Two things cut this: Opus sends almost nothing during silence when DTX is on, and the SFU can forward only the few
loudest people. The loudness value travels in the clear RTP header, so using it tells the Quark who is speaking and
when. **Recommended: leave that header out**, turn DTX on, and revisit only if the numbers are poor. Packet timing and
size hint at who is speaking either way, and the security page has to say so.

**What to run**

- **Boards:** the ODROID-N2+ and the Raspberry Pi 4B, which are the two in `nix/boards/`, on the shipped image.
- **Load:** a small Go program on another wired machine that joins as N people with `pion/webrtc`, sends recorded Opus
  through the frame encryption, and timestamps each packet. It is a developer tool under `tools/`, not part of the
  server.
- **Steps:** N = 2, 4, 6, 8, 12, 16, 24, ten minutes each: first with everyone on the home network, then with half
  coming through the tunnel, once direct and once forced through DERP. Run every step on an idle Quark and again
  during a photo import and a video stream, because that is an ordinary evening.
- **Record:** the server's CPU and memory, delay added by the Quark (median, 95th and 99th percentile), packets lost,
  the time to load a photo grid during the call, and the board's temperature.
- **Pass:** at the 99th percentile the Quark adds under 20 ms, it loses under 0.5% of packets, no core stays above
  70%, and the photo grid takes at most a quarter longer than with no call.
- **The limit that ships** is half the largest N that passes on the slower board while busy, enforced by the SFU: the
  next person to join sees that voice is full. Results go on the group voice ticket and into this document.

**Stop rule:** if the slower board cannot pass with N = 8, stop before building the interface and ask the owner whether
the limit is acceptable.

## Calls while the app is in the background

### iPhone

| Situation | What happens |
| --- | --- |
| App open | Rings from the events socket |
| In a call, screen locked or another app open | The call goes on: CallKit and the `audio` background mode, which the app already declares |
| App closed or suspended | A VoIP push wakes the app, which must report a call to CallKit straight away |

- **A VoIP push is the only way to ring a closed app**, and Apple requires CallKit with it. An app that takes such a
  push and does not report a call is terminated, and repeated failures stop the pushes. So the app reports
  "Quark call" at once, then asks the Quark for `GET /chat/calls`, and updates the name or ends the ring.
- **The relay needs a second kind of wake.** Today `cmd/push-relay` accepts only `{token, sandbox}` and sends one fixed
  `alert`. A `kind: "call"` field, with no other value accepted, sends an empty push with `apns-push-type: voip`, topic
  `org.autobutler.quark.voip`, and an expiry equal to the ring time. VoIP pushes use their own device token, so
  `push_tokens` gets a nullable column in a backward-compatible migration, the only database change in this design. The
  dispatcher sends it at once instead of holding it 2 seconds.
- **New metadata, stated plainly:** Apple and whoever runs the relay learn that someone called this phone, and when.
  They already learn that something arrived. They still see no name, no channel and no Quark address.
- **Keys on a locked phone.** The session token (`lib/services/app_settings.dart`) and the chat identity
  (`lib/utils/chat_identity_cache_io.dart`) are stored with the keychain plugin's default, readable only while the
  phone is **unlocked**. A call that arrives on a locked phone could not be named or answered. Both have to move to
  `first_unlock_this_device`, which the offline chat stores already use. This is a small loss of protection for a
  stolen, locked phone, so it is open question 4.
- **The tunnel's cold start.** Joining from nothing takes a few seconds and is allowed up to 60. The ring starts before
  it finishes, and answering shows "Connecting…" until it does.
- **Owner setup first.** Push Notifications on the App ID, the APNs key and the relay's deployment are all still
  pending from #5526, and calls to a closed iPhone cannot work without them.
- **China:** Apple does not allow CallKit in its China storefront (from memory, not checked). Leave calls out there or
  leave the storefront out.

### Android

| Situation | What happens |
| --- | --- |
| App open | Rings from the events socket |
| In a call, screen off or another app open | The call goes on, held by a foreground service |
| App closed, **Instant chat alerts** on | The service hears `chat_call_ringing` and shows a full-screen incoming call |
| App closed, Instant chat alerts off | **Does not ring.** The missed call shows up with the next background check, up to 15 minutes later |

- **During a call** the service has type `phoneCall|microphone`. That needs `FOREGROUND_SERVICE_PHONE_CALL`,
  `FOREGROUND_SERVICE_MICROPHONE` and `MANAGE_OWN_CALLS`, with the call registered through the self-managed telecom
  API, so a mobile call puts the Quark call on hold instead of mixing the two.
- **The microphone cannot be opened from the background.** Android checks the permission when the service is created,
  so the ringing notification only opens the call screen, and the service starts once that screen is showing.
- **Full-screen ringing** uses `USE_FULL_SCREEN_INTENT`. Since Android 14, Google Play grants it by default only to
  calling and alarm apps. Quark has to declare calling in the Play Console, and falls back to a heads-up notification
  when `canUseFullScreenIntent` is false.
- **No Firebase**, by the rule `scripts/check-android-foss.bash` enforces. The cost is the last row of the table, and
  the app says so: the first time someone uses calls on Android it offers to turn on Instant chat alerts, with the
  battery cost in one sentence.

### Battery and sound

- Nothing runs between calls beyond what alerts use now. The spike measures battery over a 30-minute call on one phone
  of each kind, direct and relayed.
- Music, Read Aloud and voice memos stop for a call and resume afterwards where they do for a mobile call today.
- The app offers earpiece, speaker and Bluetooth, with the earpiece as the default on phones.

## Dependencies

| Dependency | License | Why, and what to watch |
| --- | --- | --- |
| `flutter_webrtc` 1.8.0 | MIT | Covers iOS, Android, Linux and the web in one plugin. It brings a prebuilt libwebrtc: the Android archive alone is 49 MB for all processor types, so measure what it adds to each download. Android also pulls `audioswitch` from JitPack at a commit hash, and Linux downloads libwebrtc from GitHub during the build. |
| `github.com/pion/turn/v5` | MIT | The TURN server. Pure Go, so cross-compiling is unaffected. |
| `github.com/pion/webrtc/v4` | MIT | The SFU, added only with group voice. |
| CallKit, PushKit and Android telecom | Platform | Written as small platform channels, as `PushBridge` and `ChatAlertsForegroundBridge` are. `flutter_callkit_incoming` was considered: it would add a dependency to code that has to be exactly right on iOS, and we need one screen from it. |

Two consequences for the owner. The prebuilt libwebrtc and JitPack artifacts may not be accepted by F-Droid, which
builds from source. And a new WebRTC release usually fixes security bugs, so this dependency has to be kept current.

## Security summary

This becomes a **Voice calls** section in `docs/chat-security.md` when the first slice ships.

| Who | Learns | Does not learn |
| --- | --- | --- |
| The Quark | Who called whom, when, how long, whether it was relayed, packet sizes and timing, who is in a voice channel | The audio, the devices' addresses inside signals, the fingerprints |
| The other person | Your device's local address, and a public IPv6 address if your device has one | Anything else |
| Apple and the push relay | That a call reached this iPhone, and when | Who, which conversation, which Quark |
| The tunnel's relay and coordination servers | What they see today: addresses, times, byte counts. A steady 80 kbit/s looks like a call. | The audio |

- **A malicious running Quark** can refuse, drop or delay calls, and ring a phone for no reason. It cannot listen in,
  provided the two people hold each other's real keys. Before a first contact is verified the gap is the one Chat
  already documents, and the web app served by that Quark stays outside the promise, as it does for messages.
- **Recordings and quantum computers.** Channel keys are sealed with X-Wing, but DTLS key exchange is classical unless
  libwebrtc's post-quantum mode is turned on, and the tunnel's WireGuard handshake is classical too. Someone who
  records an away-from-home call today might decrypt it one day. Frame encryption closes this, because its key comes
  from the channel key. **Recommended:** ship 1:1 calls with DTLS-SRTP, and turn frame encryption on for them in the
  slice that proves it on every platform. This is open question 5.
- **Nothing is logged** beyond a count of calls and whether each was direct or relayed. Signals, addresses and
  credentials stay out of the logs, by the redaction rules of #3613.

## Build slices

Ticket drafts, in order. Each is one reviewable pull request unless it says otherwise. A backend change is stacked
under the app change that uses it.

### 0. Spike: prove the path

**Difficulty: hard. Nothing is merged.**

- `flutter_webrtc` in a throwaway branch: a call between an iPhone and an Android phone, on home Wi-Fi and with one,
  then both, on mobile data through a loopback UDP forwarder and `pion/turn`.
- Answer the [three assumptions](#the-assumptions-most-likely-to-be-wrong). Record delay, loss and battery, direct and
  through DERP. Record how much each platform's download grows.
- Check that `FrameCryptor` works between iOS, Android, Linux, Chrome, Safari and Firefox.
- Done when: the results are on #2431, and the owner has chosen to go on or stop.

### 1. feat: relay sealed call signals between two people in a direct message

**Difficulty: standard (backend, stacked under slice 2).**

- `CallRegistry` in `internal/chat/`, the five routes, the four events, and their rules in `FilterEvent`.
- Tests: states, two devices answering at once, both people calling at once, the ring timeout, recovery after a
  dropped socket, 404 for outsiders and admins, 409 in anonymous channels and in multi-instance mode.

### 2. feat: call someone from a direct message at home

**Difficulty: hard (new native dependency and the cryptography).**

- Seal and sign signals in `ChatCrypto`, with fixed test vectors. A `ChatCallController` with the media engine injected.
  Presentational widgets in `quark_widgets`: incoming call, call screen, and a bar shown on other pages.
- The missed-call message, the iOS microphone text, journeys in `docs/user-journeys/chat.md`, and the new section in
  `docs/chat-security.md`.
- Done when: two devices on one network call each other with both apps open.

### 3. feat: carry calls away from home through the Quark

**Difficulty: hard.**

- `pion/turn` with the address and port filter, per-call credentials, the UDP forwarder in `tsnetbridge`, the firewall
  port and its check in `nix/checks/appliance-eval.nix`, and the container documentation.
- Tests: the relay refuses every destination except another live allocation, refuses expired and ended credentials, and
  stops when the last call ends.

### 4. feat: keep an Android call going in the background and ring when closed

**Difficulty: standard.** The foreground service, telecom registration, full-screen ringing, and the offer to turn on
Instant chat alerts.

### 5. feat: ring a closed iPhone

**Difficulty: hard (blocked on the owner's Apple setup from #5526).** The relay's `call` wake, the VoIP token column,
the immediate dispatch, CallKit, and the keychain change.

### 6. Measure group voice on both boards

**Difficulty: standard. No user-facing change.** A minimal SFU and the load program, then the
[plan above](#how-many-people-measure-first). The owner decides on the result.

### 7. feat: talk together in a voice channel

**Difficulty: hard (stacked: SFU and routes, then keys and interface).** Frame encryption, the measured limit, who is
in voice, and removal during a call.

## Deliberately not covered

- **Video and screen sharing.** The transport would carry them, but a relayed video call needs far more upload than
  many homes have.
- **Recording or transcribing a call.**
- **Calling phone numbers.** Quark calls cannot reach emergency services, and the call screen's help text says so.
- **Calls between two Quarks.** That belongs with federation, which #2414 lists as not filed.
- **Ringing a wall display or a TV.**

## Open questions for the owner

1. **Build this at all, and when?** The issue says to wait until text chat is out of beta. Recommended: run the spike
   (slice 0) at any time, since it is cheap and decides the rest, and hold slices 1 to 7 until then.
2. **Is a prebuilt libwebrtc acceptable** if it rules out building the Android app from source for F-Droid?
   Recommended: yes for our own releases, after seeing the size numbers. A second build without calls is possible but
   is more to maintain.
3. **Android phones that do not ring when the app is closed**, unless Instant chat alerts is on. Recommended: accept
   it and say so in the app. The alternative is Firebase, which #1602 ruled out.
4. **May the session token and chat keys be readable on a locked iPhone** after its first unlock? Recommended: yes. A
   call cannot be answered from the lock screen otherwise, and the offline message stores already work this way.
5. **Does the first version of 1:1 calls need post-quantum protection**, as messages have? Recommended: no, provided
   the gap is written in `docs/chat-security.md` and slice 7 closes it.
6. **Is a group limit acceptable if it turns out small**, say six people? The measurement gives the number, and the
   owner decides whether it is worth shipping.
