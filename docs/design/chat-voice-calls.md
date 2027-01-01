# Voice rooms in Chat

<!-- cspell:ignore audioswitch autogroup callkit cryptor derp dtls dynacast ICEUDP jitpack keyframes libwebrtc livekit Mbit pion pushkit sframe SFU simulcast srtp ssrc stun tailnet tailscaled tsnet tsnetbridge uncrypted voip webrtc -->

**Status: Built** ([#5842](https://github.com/autobutler-org/quark/issues/5842)), and on in the apps and the web app
since v0.78.0. The owner made the open [decisions](#decisions) on December 29, 2026, and chose to build before the test
on real devices ([#5844](https://github.com/autobutler-org/quark/issues/5844)) reports. Not done:

- **A measured limit on how many people fit in a room** (#5844). The Quark enforces a placeholder until then.
- **Keeping a room going with the phone locked or another app open** (#5942), and choosing between speaker, earpiece and
  Bluetooth. [That section](#with-the-phone-locked-or-another-app-open) is a plan.
- **Voice away from home on the hosted connection service**, until its rules allow UDP 41911. A connection server of
  your own needs them from `deploy/headscale/policy.hujson`. How it does on real devices is for #5844 to say.
- **Cameras** (#5845).

[Voice rooms](../chat-security.md#voice-rooms) in Chat security says how rooms are encrypted as built. Where the two
differ, that page is right.

It replaces an earlier design, written for #2431, in which people placed ringing calls to each other. The file keeps
its old name so links to it still work.

## The design in short

Every channel and direct message has one voice room that is always there. You tap to join and tap to leave. There is
nothing to create, nobody to call, and nothing rings.

| Question | Recommendation |
| --- | --- |
| **Where a room comes from** | It is the channel or direct message itself. No new list of voice channels, no settings, no permission bit. |
| **Media** | WebRTC through `flutter_webrtc`, with Opus audio. Everyone sends one stream to a forwarding server (an SFU) on the Quark, which passes it to the others. One path for two people or ten, at home or away. |
| **Encryption** | Every frame is encrypted on the sender's device with a key derived from the channel key. The Quark forwards audio it cannot play. |
| **Away from home** | `tsnetbridge` forwards one UDP port through the tunnel the app already has. No router port, no third-party STUN or TURN server. |
| **Where state lives** | In the Quark's memory, as presence does. No table and no migration. |
| **Which SFU** | [LiveKit](#livekit-or-our-own), which Quark starts as a separate program. |
| **How many people** | Not promised anywhere until it is [measured on both supported boards](#how-many-people-measure-first). |

Voice came first. Cameras joined the same rooms afterwards (#5845), and [Cameras](#cameras) says how.

## What exists today

Checked against `main` when this was written.

| Piece | What it does now | What rooms need from it |
| --- | --- | --- |
| Presence (`internal/chat/presence.go`) | `PresenceTracker` keeps who is online in memory and publishes changes to the accounts that may see them. | The pattern for who is in each room. |
| Events socket (`internal/system/events.go`) | One-way, Quark to app. Subscribers are lossy (`SubscribeLossy`), and there is no replay after a drop. | A REST read of the rooms, for the first paint and after a reconnect. |
| Event audiences (`accessutil.FilterEvent`) | `chat_typing` reaches only a channel's readers and is never stored. | The room event follows the same rule. |
| Channel keys and identities (`docs/chat-security.md`) | X-Wing grants, a versioned key per channel, Ed25519 identity keys, local pins and safety numbers (#2748). | All reused. Nothing new is stored or wrapped. |
| Remote access on the Quark (`nix/modules/appliance.nix`) | The host's `tailscaled` owns `tailscale0`, which the appliance firewall trusts. | A UDP port on the Quark is already reachable through the tunnel, once the household's grant allows UDP. It does not today (#5844). |
| Remote access in the app (`packages/tailnet_flutter/cmd/tsnetbridge`) | A userspace node with **no system network interface**, reached only through an HTTP proxy on `127.0.0.1`. iOS, Android, Linux, macOS and Windows all have it, the last two since #5676 and #5677. | WebRTC opens its own UDP sockets and cannot see the tunnel. See [Away from home](#away-from-home). |
| Microphone | `RECORD_AUDIO` on Android, `NSMicrophoneUsageDescription` on iOS and a `microphone` capability on Windows, for voice memos (#4930), and the same text and a sandbox entitlement on macOS, for voice messages (#5837). | The iOS and macOS text says the recording is kept on the Quark, which is wrong for a room and has to change. |
| Background audio | iOS declares the `audio` background mode. Android has a `mediaPlayback` service for music. | iOS needs nothing declared. Android needs a service of type `microphone`. |

## What a room is

- **A channel and its room are one thing.** The channel's header and the channel list show who is in it. Every reader
  of the channel sees that, and nobody else does: not an admin outside the channel, and not a delegated manager who
  cannot read it.
- **A direct message has the same room**, whether it holds two people or more.
- **`read_messages` lets you listen and `send_messages` lets you talk.** A noticeboard channel, where most people only
  read, gets a room where most people only listen.
- **You join with your microphone as you last left it** on that device. If the system refuses the microphone, you join
  to listen and the app says why.
- **You are in one room at a time.** Joining another, or joining from another device, leaves the first.
- **The rest of Quark keeps working.** A bar on every page shows the channel and who is talking, with mute and leave.
- **Music, videos, voice messages and Read Aloud pause when you join**, and starting one of them while you are in a
  room is up to you.
- **Anonymous channels have no room**, because a voice gives a person away. Joining answers 409.
- **Multi-instance mode has no rooms.** Who is in a room and the forwarding both live in one process, so joining
  answers 409, as casting to a TV does, and the app shows no voice button. `QUARK_VOICE_SINGLE_SERVING=true` turns
  rooms on where only one instance serves at a time, as on a host that runs two just while it updates (#5970).
- **In a browser** a page needs HTTPS or `localhost` before it may use a microphone. On a Quark served over plain HTTP
  the join button is replaced by a line saying to use the app. A browser that cannot encrypt frames gets a line too: it
  never joins unencrypted. After reloading the page you are out of the room.

### How people find out

In a channel, the header and the list are enough. In a direct message nobody may be looking, so the first person into
an empty room also posts an ordinary message, "Ada is in voice", with a **Join** button. It is encrypted like any
other message and has the shape stickers use, so an older app still shows the text:

```json
{"v":1,"text":"Ada is in voice","attachments":[],"room":{}}
```

It alerts, stays quiet under Do Not Disturb, counts as unread and expires like any other message, with no new code for
any of that. The app posts it, since the Quark cannot write into an encrypted conversation. The Quark's answer to the
join says whether to: only when the room was empty, this is not a reconnect, and no such answer was given for that
direct message in the last five minutes. That stops a flapping connection from filling the conversation.

The button always opens the room as it is now, however old the message is. If the app dies before posting, no message
appears. That is accepted.

## Joining and leaving

```mermaid
sequenceDiagram
    participant A as Ada's app
    participant Q as Quark
    participant S as SFU on the Quark
    participant B as Ben's app, already in the room
    A->>Q: Join, with a sealed announcement
    Q->>Q: Check membership and the limit
    Q-->>A: Who is here, their announcements, how to connect
    Q-->>B: chat_room_changed
    B->>Q: Read the room (Ada's announcement)
    A->>S: Encrypted audio
    S-->>B: The same encrypted audio
    A->>Q: Leave
    Q-->>B: chat_room_changed
```

A `RoomTracker` in `internal/chat/` holds, for each channel, who is in the room: account, `joinId`, announcement, and
when they joined. It is in memory only, like `PresenceTracker`, and nothing in it is stored or logged.

All routes need the `chat` app and a signed-in account. Somebody who cannot read the channel gets 404.

| Route | Purpose |
| --- | --- |
| `GET /api/v1/chat/rooms` | The occupied rooms the caller may see, with the account ids in each. Read at the first paint and after every reconnect. |
| `GET /api/v1/chat/channels/:id/room` | One room: who is in it, each with their `joinId` and announcement. |
| `POST /api/v1/chat/channels/:id/room/join` | Join with a sealed announcement. Answers with the room, whether the caller may talk, whether to post the direct message, and what the app needs to reach the SFU. 409 when the room is full. |
| `POST /api/v1/chat/channels/:id/room/leave` | Leave, naming the `joinId`. Leaving a room you are not in is not an error. |
| `POST /api/v1/chat/channels/:id/room/remove` | Take someone else out, naming their account and `joinId` ([#6011](https://github.com/autobutler-org/quark/issues/6011)). Needs `send_messages`. |

One event, `chat_room_changed`, carries the channel and the account ids now in its room, and goes to the channel's
readers. Joins share the per-account chat limiter.

- **Who is in the room follows the audio connection, not the events socket.** Someone whose connection drops stays
  listed for 30 seconds while the app reconnects, so a phone moving from Wi-Fi to mobile data does not leave and
  rejoin in front of everyone.
- **The list is checked against LiveKit's.** Every 15 seconds while someone is in a room, the Quark compares who it
  counts as connected with who LiveKit has. LiveKit's events alone are not enough: one can be lost, and for someone who
  leaves the moment they connect it can send `participant_joined` after the event for their end. Someone LiveKit no
  longer has gets the same 30 seconds.
- **Losing access ends it.** When an account loses `read_messages`, is turned off or is deleted, the Quark closes its
  connection at once. Losing `send_messages` stops its audio from being forwarded and leaves it listening. The watcher
  that already reacts to `access_changed`, `account_changed` and `chat_channel_changed` for keys is the place for it.
- **Taking someone out is not a ban.** Anyone who may talk in the channel can do it, in the room or not. They can join
  again at once, but an app that was reconnecting is refused until they do, or it would undo the removal.
- **A Quark restart empties every room.** The apps notice the lost connection and rejoin on their own, each after a
  short random wait, for up to two minutes. People hear a gap.
- **No key yet.** A member still waiting for a key grant cannot join. The button shows the same waiting text as the
  conversation.
- **Mute is not announced.** A muted person looks like a quiet one. Each app works out who is talking from the audio
  it decrypts.

## One path for everyone

Everyone goes through the SFU: two people on the same sofa, and ten people spread over three countries.

What it costs:

- **At home, two people's audio goes through the Quark** and not straight between their devices. On a home network
  that is one extra hop, and the [measurement plan](#how-many-people-measure-first) caps what the Quark may add to it.
- **A Quark restart drops the room** until the apps rejoin. A direct connection would have survived it.
- **Frame encryption is the only thing keeping the Quark out.** WebRTC's own encryption (DTLS-SRTP) ends at the SFU.
  So frame encryption has to work on every platform before anything ships, and there is no unencrypted fallback.

What it buys is one design to build and test. The earlier document had two, direct calls with a TURN server beside
group voice with an SFU, each with its own signaling, encryption and failures. Here a direct message and a channel run
the same code, a third person joining a pair changes nothing, and cameras are added once. Devices also never learn
each other's network addresses.

A mesh, where every device connects to every other, was considered and is not planned. It would keep the Quark out
with DTLS-SRTP alone, but each phone would encode and upload its audio once per listener, and it needs a relay away
from home anyway. It is the fallback to discuss if frame encryption fails on a platform.

## Away from home

| Where you are | How you reach the SFU |
| --- | --- |
| At home | Straight to the Quark's UDP port |
| Away, in any of the five apps | A UDP forwarder on `127.0.0.1` in `tsnetbridge`, then the existing tunnel |
| Away, in a browser | Only on a computer running the system Tailscale app, which gives the browser a real network interface |

```mermaid
flowchart LR
    subgraph away["Phone away from home"]
        w1["WebRTC"] -->|"127.0.0.1"| f1["tsnetbridge UDP forwarder"]
    end
    subgraph home["Phone at home"]
        w2["WebRTC"]
    end
    f1 -->|"existing WireGuard tunnel"| s["SFU on the Quark, one UDP port"]
    w2 -->|"home network"| s
```

- **On the Quark** the SFU listens on one UDP port, 41911, next to the one for casting. It opens when the
  first person joins a room.
- **In the app** `tsnetbridge` gets a call that opens a UDP socket on `127.0.0.1` and copies packets to that port with
  `tsnet.Server.Dial("udp", …)`: one mapping per local source port, closed after a minute idle. The destination is
  fixed to the Quark's room port. Another app on the phone can send to the socket, but the SFU ignores anything
  without the credentials of a join. The socket has the same number, 41911, as LiveKit's port, because LiveKit names
  that number in the loopback address it offers. A Quark on another `QUARK_VOICE_PORT` has rooms at home only.
- **When the way to the Quark changes** the app joins again, so sound goes straight to the Quark at home and through
  the tunnel away from it.
- **No outside server.** The app is given no STUN or TURN server, so no other company learns a caller's address. A
  phone and a Quark that can already reach each other do not need one.
- **The Quark sends only to people who joined.** WebRTC normally lets each side name addresses for the other to try,
  which a signed-in guest could use to poke at a router or a camera. With ICE Lite the server only answers, so it never
  sends to an address somebody merely claimed.
- **Signaling needs nothing new**, because it is HTTP and already goes through the app's proxy.

A TURN server on the Quark (`pion/turn`) was the earlier plan and is gone. It existed to join two devices that could
not see each other, and now every device needs to see only the Quark.

### Ports

- **Appliance:** UDP 41911 is added to `allowedUDPPorts` in `nix/modules/appliance.nix`, with its check in
  `nix/checks/appliance-eval.nix`. The backend runs unprivileged and cannot open it. The tunnel side needs nothing,
  since `tailscale0` is a trusted interface.
- **Container:** the operator publishes UDP 41911, and `docs/container.md` gets a section beside the one on casting.
  Without it people see "Can't reach voice on this Quark" and nothing else breaks.
- **The port is forwarded on the router only for a public web address.** People at home or on remote access need nothing
  forwarded. A Quark that people open at a public web address from behind a router needs UDP 41911 forwarded and
  `QUARK_VOICE_ADDRESS` set (#5969), described in `docs/container.md`. LiveKit then offers that address beside the
  Quark's own ones. Quark never asks an outside server what its public address is.

### What it uses

Estimated, not measured. Opus at 32 kbit/s in 20 ms frames is 80 bytes of audio, 30 bytes of frame encryption and
roughly 60 bytes of headers, 50 times a second: about **68 kbit/s for each stream**, or about 90 kbit/s inside the
tunnel. Somebody away sends one stream and receives one for each other person talking. In a room of eight with four
away and everybody talking, the home uploads about 2.5 Mbit/s. A usual conversation, with one or two people talking,
uses a fraction of that.

Delay matters more. Two people who are both away pay for the trip to the house twice, and a DERP relay runs over TCP,
which turns lost packets into pauses. With 40 ms of delay and 5% loss added in the spike, the direct path lost 4.9% of
packets and none came late. The relay lost none, but 3.5% came more than 100 ms late and the slowest nearly 900 ms. At 1%
loss the relay was close to the direct path. That was simulated, so a real trip away from home still has to say how it
sounds.

### The assumptions most likely to be wrong

1. **WebRTC may refuse to send to `127.0.0.1`**, since it binds its sockets to a network interface and commonly skips
   loopback. From its source, `flutter_webrtc` does not ask for loopback on Android, iOS or macOS. The spike found that
   it works in the Linux app and on an Android emulator. A real Android phone, iPhone and Mac are untried.
   The fallbacks, in order: TCP on loopback, then handing the plugin's socket a tunnel address, which would mean
   changing the plugin. That last one is a fork, so work stops there and goes to the owner.
2. **The household's tailnet grant does not allow UDP.** The spike saw no voice packet arrive until
   `udp:41911` was added. The published recipe (`deploy/headscale/policy.hujson`) has it since #5941. The hosted service's
   rules are in the `iac` repository and need it too before anyone can talk from away.
3. **iOS may stop the tunnel while the screen is locked.** In a room the app is running for audio, so it should not,
   but nothing in Quark has relied on that before.

## Keeping the Quark out of the audio

`flutter_webrtc` ships a `FrameCryptor` for every platform the app targets, web included. It encrypts each frame with
AES-GCM and names the key by an index. It does the job SFrame does, but **it is not the RFC 9605 SFrame format**. Quark
is the only client, so that is acceptable. The security page should say "frame encryption" and not claim SFrame.

```text
frameKey = HKDF-SHA256(channelKey[version],
             info = "quark-chat-room-v1" 0x00 || be64(channelId) || be64(version) || be64(userId) || joinId)
keyIndex = version mod 16
```

- **Direct messages use the same scheme.** A direct message already has a channel key.
- **`joinId`** is 16 random bytes, new each time a device joins or rejoins. The plugin builds its nonces from the
  stream id, the RTP timestamp and a counter, so two senders, or one sender who rejoins, must never share a key. The
  shared-key mode the plugin offers is not used.
- **Nobody keeps a `joinId` for more than 12 hours.** The RTP timestamp repeats after about 24 hours, so an app that
  has been in a room for 12 picks a new `joinId` and announces it. A camera's repeats after 13 hours and 15 minutes.
- **Removing someone** rotates the channel key, as it does now, and each sender moves to the new version when its
  grant arrives. The SFU drops the removed person at once, which covers the gap.

### The announcement

Each join carries an announcement that says whose stream this is:

```text
body         = JSON {joinId, joinedAt}
signature    = Ed25519("quark-chat-room-join-v1" 0x00 || be64(channelId) || be64(userId) || BLAKE2b-256(body))
announcement = nonce || XChaCha20-Poly1305(channelKey, signature || body,
                       aad = "quark-chat-room-join-v1" 0x00 || be64(channelId) || be64(keyVersion) || be64(userId))
```

In the body, `joinId` is base64 and `joinedAt` is ISO 8601 in UTC. An announcement dated more than 24 hours ahead is
refused as an old one is, so a wrong clock does not make it good for longer.

The signature ties the stream to the identity key a device has pinned, so **comparing safety numbers in Chat covers
rooms too**. An app does not play a stream that has no valid announcement, whose signer disagrees with the pin, or
whose announcement is more than 24 hours old. That person stays in the list, marked as someone you can't hear.

### Settings that have to be right

Read from the source of `flutter_webrtc` 1.8.0, `dart_webrtc` and LiveKit's client 2.16.0. Each one gets a test,
because each fails silently:

- **`discardFrameWhenCryptorNotReady` must be on.** It is off by default, and then a cryptor that is not enabled yet
  passes frames through **unencrypted**. The microphone track also stays off until its cryptor reports ready.
- **`uncryptedMagicBytes` must not be a value the Quark knows.** A frame ending in those bytes is played without being
  decrypted, up to 100 in a row in the web version. The plugin leaves it unset, which is right. LiveKit's client sets
  it, and replaces it with a value the server sends on joining, so that the server can insert silence. That would let a
  hostile Quark play short sounds into a room, so with LiveKit the app needs its own key provider that ignores the
  server's value.
- **No automatic ratcheting** (`ratchetWindowSize: 0`). Channel key versions already do that work.
- **A sender with nothing to send waits for its cryptor.** WebRTC pairs every stream that is only received with an unused
  sender, which has no track. Neither Apple's WebRTC library nor a browser can put a cryptor on one. The app does it
  once the sender has a track, before anything is sent. Failing there instead left the apps unable to answer the server,
  so they heard nobody and kept reconnecting (#5979).

<!-- cspell:ignore Insertable -->

In a browser (#5940) the same cryptors run in a worker script, `web/e2ee.worker.dart.js`. It reads and writes the
apps' format and honors the settings above. Five things there are different:

- **The worker is `dart_webrtc`'s, not `livekit_client`'s.** Both packages carry one. LiveKit's, as of 2.16.0, ignores
  `keyDerivationAlgorithm` and always uses PBKDF2, so it could not read the apps, which use HKDF.
- **Every stream needs an id of the app's own.** The plugin names a sender or receiver by its `hashCode`, which is 0
  for every JavaScript object, so only the first would have been encrypted and the rest would have played as they came.
- **The worker holds on to every stream's transformer.** Chrome connects it to the stream only once the page has
  answered, and until then nothing else holds it. When the browser freed memory in between, the stream was silent for
  good (#5845).
- **The worker finds a stream by its track's id, which the server picks.** A connection with two of the same is
  refused.
- **Every connection asks for `encodedInsertableStreams`.** Chromium then keeps a stream silent until something handles
  its frames. Without it, Chromium 142 (seen in Brave) accepts an encryption step put on a stream after it was made and
  never runs it, so the stream is sent and played unencrypted. Chrome 159 doesn't do that, with or without the setting.

`make test/voice` (#5980) checks all of this with real apps and browsers in one room of a real Quark; [Dev
onboarding](../dev-onboarding.md#voice-rooms) says how to run it.

### What it does not stop

- **A member who works with the Quark could imitate another member**, because every member can derive every frame key.
  Messages have the same limit today.
- **A hostile Quark could replay audio it recorded earlier**, without knowing what it says, to somebody who joins
  later. The 24-hour rule bounds how old it can be.
- **Timing still shows.** The Quark sees when each person sends and how much, which hints at who is talking.

## LiveKit or our own

**Decided: LiveKit.** Cameras in these rooms stay planned, and almost everything LiveKit saves is video work. Quark
starts `livekit-server` itself when the first person joins a room and leaves it running until Quark stops, so there is
no second service to manage on the appliance or in the container. LiveKit facts are from its source at 1.14.1.

| | Our own, on `pion/webrtc` | LiveKit (Apache 2.0, written in Go on Pion) |
| --- | --- | --- |
| **Voice alone** | Little to write: accept a connection, copy packets to the others, drop people who lose access. Connecting, reconnecting and adding a stream when someone joins are ours to get right in the app too. | Done, with a Flutter client that handles reconnecting. Far more than voice needs. |
| **Adding cameras** | Much more: several sizes of each picture and choosing one per viewer, bandwidth estimates, pacing, resending lost packets, and a fresh key frame when someone joins. | Done, and used by many others. |
| **Where it runs** | Inside `quark`, started when the first person joins. | Its `service` package can be imported and started from Go, but that is not documented as a library. It also replaces `pion/webrtc` and `pion/ice` with its own forks, and Go ignores a dependency's `replace` lines, so Quark's `go.mod` would have to carry them. Beside `quark` is the supported way: a second service on the appliance, and a second process in the container. |
| **Size** | One module, with its dependencies. | The server alone is 56 MiB for Linux on arm64, stripped, built from source for this document. With nobody in a room it holds 52 MB of memory, 15 MB of it private (measured on x86_64). |
| **Membership** | Checked in the join handler. The Quark closes a connection when access changes. | The Quark checks membership and then signs a token, as below. |
| **Reaching it away from home** | The app adds the forwarder's address itself, on any local port. | The server has to offer a loopback address (`enable_loopback_candidate`), so the forwarder needs the same port number on the phone as on the Quark. Built that way (#5941); #5844 tests it on real devices. |
| **Outside servers** | None unless we add one. | Uses Google's and Twilio's STUN servers unless told not to. |
| **Client dependency** | `flutter_webrtc` | `livekit_client`, which pins an exact `flutter_webrtc` version, plus its own dependencies. |
| **Keeping it current** | `pion/webrtc` updates, and our own bugs. | LiveKit updates, which move often. |

How it is used:

- **Tokens.** The join handler checks membership, then signs a LiveKit token for that one room, with the account and
  `joinId` as the identity and permission to publish only if the caller holds `send_messages`. It lives for a minute,
  enough to connect. The signing secret is random at each start and never leaves the Quark. Rooms are not created on
  demand by clients (`auto_create: false`).
- **Its signaling port listens on loopback**, and the Quark passes the WebSocket on under `/api/v1` after checking the
  session. The app's proxy, certificate pin and sign-in then cover it, and LiveKit itself is never exposed.
- **When access changes**, the Quark removes the person or takes away their permission to publish through LiveKit's
  server API, and refuses their next join. If LiveKit fails to do it, the Quark tries again for about two seconds. If
  it still fails, the Quark stops LiveKit rather than leave someone listening or talking: every room on that Quark
  empties, and the apps rejoin with the access they have by then
  ([#6017](https://github.com/autobutler-org/quark/issues/6017)).
- **`stun_servers` is always set**, to the Quark's own address. Unset, the server hands Google's and Twilio's STUN
  servers to every client, and uses them itself too unless `node_ip` is set. As a second guard the app passes an empty
  server list of its own, which from the client's source wins over the server's. A test asserts that neither company's
  name appears in what a client receives.
- **ICE Lite** covers only part of what LiveKit does (`use_ice_lite` in its sample configuration), so check whether it
  still sends to addresses a client names.

Reconsider our own server only if LiveKit cannot be kept off outside servers, or if cameras are dropped, since voice alone
does not justify its size.

## How many people: measure first

No number goes in the app, the store listing or the website until this is done. The arithmetic below only shows that
packets, and not bandwidth, are the likely limit. It assumes everyone is talking.

| People in the room | Streams the Quark sends | Packets sent per second | Sent in total |
| --- | --- | --- | --- |
| 2 | 2 | 100 | 0.1 Mbit/s |
| 4 | 12 | 600 | 0.8 Mbit/s |
| 8 | 56 | 2,800 | 3.8 Mbit/s |
| 16 | 240 | 12,000 | 16 Mbit/s |

Two things cut this: Opus sends almost nothing during silence when DTX is on, and the SFU can forward only the few
loudest people. The loudness value travels in the clear RTP header, so using it tells the Quark who is speaking and
when. **Recommended: leave that header out**, turn DTX on, and revisit only if the numbers are poor. Packet timing and
size hint at who is speaking either way, and the security page has to say so.

**What to run** (the spike, #5844, uses this plan)

- **Boards:** the ODROID-N2+ and the Raspberry Pi 4B, which are the two in `nix/boards/`, on the shipped image.
- **Load:** a small Go program on another wired machine that joins as N people with `pion/webrtc`, sends recorded Opus
  through the frame encryption, and timestamps each packet. It is a developer tool, not part of the server.
- **Steps:** N = 2, 4, 6, 8, 12, 16, 24, ten minutes each: first with everyone on the home network, then with half
  coming through the tunnel, once direct and once forced through DERP. Run every step on an idle Quark and again
  during a photo import and a video stream, because that is an ordinary evening.
- **Record:** the server's CPU and memory, delay added by the Quark (median, 95th and 99th percentile), packets lost,
  the time to load a photo grid while the room is busy, and the board's temperature. For LiveKit, also its memory with
  nobody in any room.
- **Pass:** at the 99th percentile the Quark adds under 20 ms, it loses under 0.5% of packets, no core stays above
  70%, and the photo grid takes at most a quarter longer than with nobody in a room.
- **The limit that ships** is half the largest N that passes on the slower board while busy, enforced by the Quark: the
  next person to join sees that the room is full. Results go on #5844 and into this document.

**Stop rule:** the smallest limit worth shipping is two people, so the slower board has to pass with N = 4. If it cannot,
voice rooms are not turned on and the owner decides what to do.

## With the phone locked or another app open

Not built yet (#5942). Until it is, expect a room to stop when the phone locks or another app opens.

Nothing rings, so nothing has to wake a closed app. CallKit, VoIP pushes, a second kind of push on the relay,
full-screen ringing and the self-managed telecom API are all gone from the plan. What is left is keeping a room going
that you joined with the app open.

- **iPhone.** The `audio` background mode the app already declares keeps it running while a room plays, locked or not.
  You have to join with the app open, since iOS does not let an app start recording from the background. A phone call
  interrupts the room, and the app resumes it afterwards.
- **Android.** A foreground service holds the room, with a notification that has mute and leave. Its type is
  `microphone`, which needs `FOREGROUND_SERVICE_MICROPHONE`. Somebody who only listens and never granted the
  microphone uses `mediaPlayback`, which the app already declares. Android refuses the microphone to a service started
  from the background, so this one starts while the join is on screen. A phone call takes audio focus: the app mutes
  you and resumes when it ends.
- **Computers.** The room lasts while the window is open. A computer that sleeps drops out and rejoins if it wakes
  within the two minutes.
- **Sound.** On phones the app offers speaker, earpiece and Bluetooth. The speaker is the default, since a room is
  something you leave on while doing other things. Connecting headphones moves the sound to them, and the choice is
  then between them and the speaker.
- **Battery.** Nothing runs when you are not in a room beyond what alerts use now. The spike measures 30 minutes in a
  room on one phone of each kind, direct and relayed.

## Cameras

Anyone who may talk in a room can turn a camera on (#5845). It is off at every join, there is no second kind of room,
and there is no limit on cameras besides the one on people.

- **A camera is one more stream in a join**, encrypted under the same frame key. Its stream id differs, and that is in
  the nonce, so the two never collide. It needs no new key, announcement or route. The room's token and the right to
  talk cover the microphone and the camera together, so the Quark stops both at once.
- **VP8, in two sizes: 360p and 720p.** Every WebRTC library makes and reads VP8. The Quark sends each viewer the size
  they show, and nothing of a picture that isn't on the screen (`adaptiveStream`). A size nobody shows isn't sent to
  the Quark either (`dynacast`).
- **Low bandwidth takes pictures before voice.** LiveKit's `allow_pause` lets it stop a picture outright when even the
  small size doesn't fit. The app then shows the avatar, because it goes by the pictures that arrive and not by what it
  was told.
- **The stream outlives the picture.** It is made when the camera first goes on, and kept for the rest of the join.
  Turning the camera off gives the device back and says so. Turning it on again, or moving to another camera, puts the
  new picture on the same sender, so its cryptor and its place in the nonces stay, and nothing is negotiated during
  a talk. It is taken back only when the person loses the right to talk, since the Quark ends the stream then.
- **An unreadable picture is not an unreadable voice.** The two have cryptors of their own, and only the voice's marks
  someone as unheard.
- **A phone's camera stops in the background** and returns with the app. The operating systems allow nothing else.
- **The home's upload is what runs out.** #5845 estimates 0.6 Mbit/s for a small picture and 2 Mbit/s for a large one,
  times the people away who are shown it. That is not measured yet (#5844).

`make test/voice` turns on cameras in its apps and browsers, switches them and turns them off and on, and checks who
sees whom, in which size, and that the sound doesn't break off meanwhile.

## Dependencies

| Dependency | License | Why, and what to watch |
| --- | --- | --- |
| `flutter_webrtc` 1.8.0 | MIT | Covers iOS, Android, Linux, macOS, Windows and the web in one plugin. It brings a prebuilt libwebrtc: the Android archive alone is 49 MB for all processor types, so measure what it adds to each download. Android also pulls `audioswitch` from JitPack at a commit hash, and the Linux and Windows builds download libwebrtc from GitHub. |
| `github.com/pion/webrtc/v4` | MIT | The load program only. |
| LiveKit server and `livekit_client` | Apache 2.0 | The SFU, as a separate program, and its client. |

- **On the web** frame encryption runs in a worker script (`e2ee.worker`) that has to be compiled and shipped with the
  app, and rebuilt when the plugin changes. That is true of both choices. `make generate/frontend/e2ee-worker` compiles
  it from the resolved `dart_webrtc`, and CI fails when the committed copy is stale.
- **F-Droid is not ruled out.** Its [inclusion policy](https://f-droid.org/docs/Inclusion_Policy/) allows prebuilt free
  libraries from Maven Central and JitPack, which is where `flutter_webrtc` gets its Android pieces, and FluffyChat
  2.12.0 is on F-Droid with the same plugin.
- A new WebRTC release usually fixes security bugs, so this dependency has to be kept current.

## Security summary

[Voice rooms](../chat-security.md#voice-rooms) in Chat security is the full version, written from the code.

| Who | Learns | Does not learn |
| --- | --- | --- |
| The Quark | Who is in which room and when, whose camera is on, whether each person is at home or away, packet sizes and timing | The audio and the pictures |
| Other members of the channel | Who is in the room now, whether or not they join it | Anyone's network address |
| Everyone else on the Quark, admins outside the channel included | Nothing | That the room is occupied |
| The tunnel's relay and coordination servers | What they see today: addresses, times, byte counts. A steady stream looks like a voice call. | The audio, and who else is in the room |

- **A hostile Quark** can refuse, drop or delay audio, and lie about who is in a room. It cannot listen in, provided
  the members hold each other's real keys. Before a first contact is verified the gap is the one Chat already
  documents, and the web app served by that Quark stays outside the promise, as it does for messages.
- **Recordings and quantum computers.** Frame keys come from the channel key, which is sealed with X-Wing, so somebody
  who records a room today cannot open it later by breaking WebRTC's or the tunnel's classical key exchange. The
  earlier design had that gap for one-to-one calls.
- **Rooms add nothing to the logs** but LiveKit failing to start or stopping, and a failed check of who may be in a
  room. Members, announcements and credentials stay out of them. The access log has each join's and leave's path, with
  the channel's id, and the address it came from, as it does for every request.

## Build issues

All are done but #5942, and the measured limit in #5945. The owner turned voice rooms on, in the apps and the web app,
on December 29, 2026, before the device test (#5844).

| Issue | What |
| --- | --- |
| [#5934](https://github.com/autobutler-org/quark/issues/5934) | Keep track of who is in each room |
| [#5935](https://github.com/autobutler-org/quark/issues/5935) | Pass the sound along with LiveKit |
| [#5936](https://github.com/autobutler-org/quark/issues/5936) | Ship LiveKit and open its port |
| [#5937](https://github.com/autobutler-org/quark/issues/5937) | Derive room keys and seal announcements |
| [#5938](https://github.com/autobutler-org/quark/issues/5938) | The widgets |
| [#5939](https://github.com/autobutler-org/quark/issues/5939) | Join a room and talk at home |
| [#5940](https://github.com/autobutler-org/quark/issues/5940) | Talk from a browser |
| [#5941](https://github.com/autobutler-org/quark/issues/5941) | Reach a room from away from home |
| [#5942](https://github.com/autobutler-org/quark/issues/5942) | Keep talking with the phone locked |
| [#5943](https://github.com/autobutler-org/quark/issues/5943) | Pause other sound on joining |
| [#5944](https://github.com/autobutler-org/quark/issues/5944) | Say in a direct message that someone is in voice |
| [#5945](https://github.com/autobutler-org/quark/issues/5945) | Turn voice rooms on, after #5844 |
| [#5845](https://github.com/autobutler-org/quark/issues/5845) | Cameras |

## Deliberately not covered

- **Screen sharing.**
- **Recording or transcribing a room.**
- **Calling phone numbers.** Rooms cannot reach emergency services, and the list of who is in voice says so.
- **Rooms between two Quarks.** That belongs with federation, which #2414 lists as not filed.

## Decisions

Made by the owner on December 29, 2026:

- **LiveKit**, and not our own server on `pion/webrtc`.
- **Two people** is the smallest limit worth shipping.
- **Building starts before the device test.** Some of it may need redoing. Turning rooms on was to wait for the test, until
  the owner turned them on the same day.
- **Cameras** (#5845) are designed once voice works.

The earlier document asked four more questions, now settled:

- **Whether to build this, and when:** yes, for 1.0, voice first.
- **A prebuilt WebRTC library and F-Droid:** not a problem, as [Dependencies](#dependencies) explains.
- **Android phones that do not ring, and chat keys readable on a locked iPhone:** neither comes up, because nothing
  rings.
- **Protection against quantum computers for one-to-one calls:** every room has it, through the channel key.
