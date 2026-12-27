# Remote access without Autobutler

Quark runs in your home. Reaching it from outside your home is the one everyday feature that needs a server
Autobutler runs, `quark.ts.autobutler.org`. This page says what we promise about that server, what happens to your
Quark if it goes away, and what you can use in its place.

## Our commitment

**Autobutler will give at least 6 months' notice before it shuts down `quark.ts.autobutler.org`.**

- We will announce the date on `quark.autobutler.org`, in the GitHub releases, and with a notice inside Quark.
- Before the date, we will ship a release that lets you move your Quark to another connection server.
- The setup for a replacement server is public now, in [`deploy/headscale`](../deploy/headscale/README.md). You do not
  have to wait for a shutdown to use it.
- Quark has no remote off switch. Nothing on your home network checks in with Autobutler before it works.

The notice covers a planned shutdown. The server can also have an outage, and then remote access stops until it is
back.

## What keeps working at home

Everything on your home Wi-Fi keeps working, for as long as the hardware does: files, photos, the password vault,
chat, calendar, music, books and backups. Signing in, recovering an account and finding the Quark on your network all
happen inside your home. Your files are ordinary files on your own drive.

## What stops away from home

If the server disappeared and you had not switched to another one:

| What you do | What happens |
| --- | --- |
| Keep using a phone that is already connected | It may last minutes to a few hours, until the phone or the Quark changes networks or restarts |
| Open the app again away from home | It cannot connect |
| Restart the Quark | Remote access does not come back |
| Add a new phone for remote access | It fails, even at home |
| Come home | Everything works again over Wi-Fi |

## Why some homes need a server

Many internet providers put several homes behind one shared address. This is called carrier-grade NAT, or CGNAT, and
most mobile networks do it too. A home behind CGNAT cannot be reached from outside directly, and no setting on the
Quark or the router changes that. Some server with a public address has to introduce the phone to the Quark, and
sometimes carry their encrypted traffic.

So we do not promise remote access with no server at all. We promise that the server does not have to be ours.

You cannot get around this by running the connection server on your own Quark if your home is behind CGNAT. It has to
be somewhere with a public address: a small rented server, or the home of a friend or relative whose provider gives
them one.

## Switching to another connection server

You have three choices:

1. **Join a server someone you trust runs.** A relative or a community group can run one for many households. Each
   household is kept apart from the others.
2. **Run your own.** [`deploy/headscale`](../deploy/headscale/README.md) has the configuration and the steps for Docker
   Compose or systemd. It needs a domain name, a small public server and some comfort with a command line. It carries
   its own relay, so it does not use Tailscale Inc.'s servers either.
3. **Use a Tailscale or Headscale network you already have.** This is planned
   ([#5656](https://github.com/autobutler-org/quark/issues/5656)).

**What works today:** switching is not yet something a household can do from Settings. A Quark that has never turned
on remote access can be pointed at another server through its environment variables, and phones then join with the
official Tailscale app. A Quark that already uses Autobutler's server cannot move yet, and the Quark app cannot pair a
phone with another server yet.

**What is being built:** an admin will open Settings › Network on the home Wi-Fi, enter the new server's address or
scan its code, and wait for it to connect. Family phones will then update themselves the next time they open Quark at
home ([#5656](https://github.com/autobutler-org/quark/issues/5656),
[#5660](https://github.com/autobutler-org/quark/issues/5660)). This page will change when that ships.

The full design, with the alternatives we considered, is in
[Remote access that keeps working without Autobutler's server](./design/remote-access-independence.md).
