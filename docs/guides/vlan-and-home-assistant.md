<!-- cspell:ignore webdavs Zigbee -->

# Quark on a home network with VLANs, and beside Home Assistant

This guide is for people who split their home network into separate parts (VLANs), or who run
[Home Assistant](https://www.home-assistant.io/) in the same house as a Quark. It covers a layout that works, what
has to cross between the parts, and how to keep the two servers out of each other's way.

**Quark does not manage your network.** It does not create VLANs, configure your router, switches or access points,
write firewall rules on them, or pass discovery between networks. You do all of that in your router's own settings.
Quark also has no built-in Home Assistant integration: the two run side by side and do not need each other.

You do not need VLANs to use Quark. On a single home network everything here already works.

## What you need

- A router that supports VLANs and firewall rules between them. Many routers supplied by internet providers do not.
- Access points that can put each Wi-Fi name on its own VLAN.
- A managed switch, if wired devices on different VLANs share a switch.

If your router only offers a guest network, use that for smart home devices and visitors. It gives you most of the
benefit. Check whether it also isolates guests from each other, because that stops Home Assistant from reaching a
device placed there.

## A layout to start from

| Network | Example VLAN and range | What goes there |
| --- | --- | --- |
| Trusted | 10, `192.168.10.0/24` | Your phones, tablets and computers |
| Servers | 20, `192.168.20.0/24` | Quark, Home Assistant |
| IoT | 30, `192.168.30.0/24` | TVs, speakers, plugs, bulbs, cameras, vacuums |
| Guest | 40, `192.168.40.0/24` | Visitors' devices |

The numbers are only examples. Do keep every network in a private range (`10.x.x.x`, `172.16.x.x` to `172.31.x.x`, or
`192.168.x.x`): the Quark app accepts a Quark's self-signed certificate at a private address, but not at a public
one.

Give Quark and Home Assistant fixed addresses with a DHCP reservation on the router. Firewall rules name addresses,
and a rule for an address that has moved stops working.

## Firewall rules between the networks

Block traffic between the networks by default, allow replies to connections that are already open ("established and
related"), and then add only what you use:

| From | To | Allow | Why |
| --- | --- | --- | --- |
| Trusted | Quark | TCP 443 | The app, the web page and network drives |
| Trusted | Quark | UDP 41641 | Optional: a direct path for [remote access](../remote-access-path.md) while at home |
| Trusted | Quark | UDP 41911 | Optional: the sound of voice rooms in chat |
| Trusted | Home Assistant | TCP 8123 | Its app and web page |
| Home Assistant | IoT | The ports your devices use | Controlling devices |
| IoT | Home Assistant | Only what an integration asks for | Devices that report back, such as over MQTT (TCP 1883, or 8883 with TLS) |
| Servers | Internet | Allow | Updates, remote access, and what you turned on |
| IoT | Internet | Your choice | Many devices need it; block the ones that work without it |
| Guest | Internet | Allow | Visitors need nothing inside your home |

Leave IoT to Quark and Guest to Quark blocked. A TV or a picture frame that shows your Quark is the exception: allow
that one device to reach TCP 443 on the Quark, and sign it in with
[an ordinary account, never an admin one](./frame-owner-safety.md#what-a-changed-device-can-reach-on-your-home-network).

TCP 443 is the port on the Quark appliance. A [container](../container.md) serves plain HTTP on TCP 8080 by default,
and the [NixOS service](../nixos-service.md) listens only on its own machine until you change `listenAddress`. For
those, allow the port of the reverse proxy in front of Quark, or the port you published. Plain HTTP can be read by
anything on the path between two networks, so put HTTPS in front before you open it across VLANs.

Never forward TCP 443, 8080 or 8123 from the internet to these servers to make them reachable away from home. Use
Quark's remote access for Quark, and Home Assistant's own options for Home Assistant.

## Finding Quark from another VLAN

The Quark appliance announces itself with mDNS (also called Bonjour; the software on the Quark is Avahi). That is how
the app lists a Quark on its own, and how a name like `quark.local` works. mDNS uses UDP port 5353 and the multicast
address `224.0.0.251`, and it never leaves the network it was sent on. A phone on Trusted therefore does not see a
Quark on Servers, even when the firewall allows TCP 443. Allowing UDP 5353 in the firewall does not change that by
itself.

There are two ways around it.

### Type the address (simplest)

Enter the Quark's address in the app once, for example `https://192.168.20.10`. Everything except the automatic list
works from then on.

You can use a name instead if your router's DNS gives it one, such as `quark.lan`. Use a local-only ending: the app
accepts the self-signed certificate for `.local`, `.lan`, `.home`, `.home.arpa` and `.internal` names, and for names
with no dot. For a name under a public domain, Quark has to serve a certificate your devices already trust.

### Repeat mDNS between VLANs

A repeater (also "reflector" or "mDNS proxy") listens on several networks and copies the announcements across. Many
routers have it as a switch, and on a Linux router Avahi does it. In `/etc/avahi/avahi-daemon.conf`:

```ini
[server]
allow-interfaces=vlan10,vlan20

[reflector]
enable-reflector=yes
```

- **Run it on the router**, which already sits on every network. The Quark appliance is not set up as a repeater.
- **Run only one.** Two repeaters joining the same networks can copy each other's messages in a loop.
- **Name only the networks that need it.** Leave Guest out: announcements tell visitors what is in your home.
- **Allow UDP 5353 to the router itself** from those networks, or the repeater hears nothing.
- **Keep the firewall rules.** A repeater passes on names and addresses only. The connection that follows still needs
  its own rule, such as TCP 443 from Trusted to Quark.

If your repeater asks for service types, Quark uses `_quark._tcp` for the app, and `_webdavs._tcp` when network drives
are turned on. A Quark in a container or under the NixOS service does not announce `_quark._tcp`, so there is nothing
to repeat; type the address.

### Casting to a TV

Quark finds TVs with a different protocol, SSDP (UDP 1900, multicast address `239.255.255.250`). An mDNS repeater does
not carry it. Casting is simplest when the TV and the Quark are on the same network.

If they are not, your router needs an SSDP relay as well as these rules:

| From | To | Allow | Why |
| --- | --- | --- | --- |
| TV | Quark | UDP 41910 | The TV's answer to the search |
| TV | Quark | TCP 41910 | The TV fetching the photo |
| Quark | TV | The TCP port the TV names in its answer | Telling the TV what to show. It differs by model |

Not every relay passes the TV's answer back correctly, so test it before you rely on it.

## Running Home Assistant beside Quark

### Give it a machine of its own if you can

The cleanest setup is Home Assistant OS on its own small computer or in a virtual machine, next to the Quark on the
Servers network. Each keeps its own updates, backups and restarts, and one failing does not take the lights and the
family's files down together.

Do not install Home Assistant on the Quark appliance. The appliance's system is replaced as a whole by its updates and
is meant to run only Quark.

### Sharing one machine

To run both on a server you manage yourself, run Quark as a [container](../container.md) or as the
[NixOS service](../nixos-service.md), and Home Assistant as a container beside it.

- **Ports.** They do not clash by default: Home Assistant uses TCP 8123, and Quark uses TCP 8080 (or 443 with its own
  HTTPS). If one reverse proxy serves both, give each its own name, such as `quark.home.arpa` and
  `ha.home.arpa`, rather than a path under one name.
- **Reverse proxy.** Each one has to be told to trust the proxy: `QUARK_TRUSTED_PROXIES` for Quark
  ([Behind a proxy](../container.md#behind-a-proxy)), and `use_x_forwarded_for` with `trusted_proxies` under `http:`
  for Home Assistant.
- **Discovery.** Home Assistant's container needs host networking (`--network host`) to find devices, because
  multicast does not cross a Docker bridge. Quark needs it only for casting.
- **Storage.** Give each its own folder or volume. Do not point Home Assistant's configuration at Quark's data
  directory, and do not let it write recordings there.
- **Database.** Home Assistant's default database needs no setup. If you move its history to PostgreSQL, give it a
  separate database and user, never Quark's. Quark refuses to start on a database holding tables it did not create.
- **Memory and disk.** Camera recording and long histories can fill a disk or use up memory. Set limits on the Home
  Assistant side so Quark still has room for uploads.
- **Backups.** Quark's backups cover Quark only. Turn on Home Assistant's own backups and keep a copy on another
  device.

### Letting Home Assistant reach IoT devices

There are two common ways, and you can start with the first.

1. **Through the router.** Home Assistant stays on Servers, the firewall lets it open connections to IoT, and the mDNS
   repeater covers Servers and IoT. Most devices can also be added by address, with no repeater at all.
2. **With a second network connection on IoT.** Home Assistant gets an extra interface on the IoT VLAN, so it hears
   discovery there directly. This helps with devices that refuse to talk to another network. The cost is that Home
   Assistant is then reachable from IoT without passing the router's firewall, so keep it updated and use a strong
   password. If Quark shares the machine, Quark becomes reachable from IoT the same way: block its ports on that
   interface in the machine's own firewall.

Matter and Thread devices also depend on IPv6 and on multicast within one network. Keep Home Assistant, the Thread
border router and those devices on the same VLAN, or give Home Assistant an interface there.

Zigbee, Z-Wave and Bluetooth devices do not use your home network, so VLANs do not affect them. Only their hub or
adapter does.

## Checking that it works

1. On a phone on Trusted, open `https://` followed by the Quark's address. A certificate warning in a browser is
   expected with the self-signed certificate, and it means the connection got through.
2. Open Home Assistant from the same phone, at `http://` followed by its address and `:8123`.
3. Connect a phone to Guest, turn off mobile data and any VPN, and try both again. Neither should load.
4. If you set up a repeater, see whether the Quark app on Trusted lists the Quark on its own.

| What you see | Likely cause |
| --- | --- |
| The address works, but the app does not list the Quark | mDNS is not being repeated. Type the address, or check the repeater |
| The app lists the Quark, but cannot connect | The repeater works and the firewall blocks TCP 443 |
| It worked yesterday and the address stopped working | The server got a new address. Reserve it on the router |
| Home Assistant sees a device, but cannot control it | Allow Home Assistant to reach that device's port on IoT |
| Quark is slow at home while the app is using remote access | Allow UDP 41641 from Trusted to Quark, or use its home address |

## In short

1. Put Quark and Home Assistant on Servers, your own devices on Trusted, smart devices on IoT, and visitors on Guest.
2. Block between networks by default. Trusted needs TCP 443 to Quark and TCP 8123 to Home Assistant.
3. Type the Quark's address in the app, or run one mDNS repeater on the router.
4. Keep Home Assistant off the Quark appliance, and never share a database or data folder between the two.
5. All of the network setup lives in your router. Quark does not change it for you.
