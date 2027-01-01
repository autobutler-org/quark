# Flashing a Quark Appliance Image

Quark publishes ready-to-flash NixOS appliance images for dedicated boards. Each image bundles the OS, PostgreSQL, Avahi mDNS, Tailscale, signed OTA updates, and the Quark server together.

Supported boards (`nix/boards/`):

- **ODROID-N2 / N2+** (`odroidn2`) — microSD or Hardkernel eMMC module
- **Raspberry Pi 4B** (`rpi4b`) — microSD

## 1. Download and verify the image

NixOS board images are **not** attached to GitHub Releases. They are published to the release CDN at:

```text
https://quark.releases.autobutler.org/quark/<tag>/<board>/quark-nixos-<board>.img.xz
https://quark.releases.autobutler.org/quark/<tag>/<board>/quark-nixos-<board>.img.xz.sha256
```

For example, to download and verify `v0.80.0` for an ODROID-N2 / N2+:

```bash
TAG=v0.80.0
BOARD=odroidn2   # or rpi4b

mkdir -p "quark-nixos-${TAG}" && cd "quark-nixos-${TAG}"
curl -fSL -O "https://quark.releases.autobutler.org/quark/${TAG}/${BOARD}/quark-nixos-${BOARD}.img.xz.sha256"
curl -fSL -O "https://quark.releases.autobutler.org/quark/${TAG}/${BOARD}/quark-nixos-${BOARD}.img.xz"
sha256sum -c "quark-nixos-${BOARD}.img.xz.sha256"
```

Confirm `sha256sum` prints `OK` before flashing.

## 2. Flash to SD card or eMMC

1. Plug your microSD card or USB eMMC reader into your computer and identify the **whole block device** (for example `/dev/sda` or `/dev/mmcblk0` — never a partition like `/dev/sda1`):

   ```bash
   lsblk -o NAME,SIZE,FSTYPE,LABEL,MODEL,TRAN,MOUNTPOINT
   ```

2. Unmount any auto-mounted partitions on that device (replace `/dev/sdX` with your target device):

   ```bash
   udisksctl unmount -b /dev/sdX1 2>/dev/null || true
   udisksctl unmount -b /dev/sdX2 2>/dev/null || true
   ```

3. Decompress and write the raw image to the whole device, flush buffers, and unmount if your desktop auto-mounts the new `FIRMWARE` partition afterward:

   ```bash
   xz -dc "quark-nixos-${BOARD}.img.xz" \
     | sudo dd of=/dev/sdX bs=4M conv=fsync status=progress
   sync
   udisksctl unmount -b /dev/sdX1 2>/dev/null || true
   udisksctl unmount -b /dev/sdX2 2>/dev/null || true
   ```

4. Safely remove the reader once both partitions are unmounted.

## 3. Hardware setup and first boot

### ODROID-N2 / N2+

- Seat the eMMC module firmly onto the board connector until it clicks (or insert a microSD card with no eMMC attached).
- Set the physical boot-select slide switch next to the eMMC module to **`MMC`** (pushed right, toward the eMMC module — **not** `SPI`).
  - Leaving the switch on **`SPI`** boots Petitboot from onboard SPI flash instead of the eMMC. Petitboot acquires a DHCP lease and responds to pings, while refusing TCP ports `22`, `80`, and `443` and ignoring `/boot/extlinux/extlinux.conf`.
- Plug in Ethernet and power.

### Raspberry Pi 4B

- Insert the flashed microSD card, plug in Ethernet, and connect power.

### What normal first boot looks like

- First boot takes roughly **1–2 minutes** while NixOS expands the root partition to fill the media, initializes PostgreSQL, and generates the self-signed TLS certificate.
- On ODROID-N2 / N2+:
  - **Blinking blue heartbeat LED:** Linux has booted.
  - **HDMI output:** Live kernel and systemd boot logs print directly to HDMI (`console=tty0` in [`nix/boards/odroidn2.nix`](../nix/boards/odroidn2.nix)), so connecting a monitor shows boot progress without a serial adapter.
  - **Solid red LED with no blue LED, while the board answers `ping` on a LAN IP and times out on all TCP ports (`filtered`):** U-Boot loaded from eMMC, failed to read the storage device, and fell back to its PXE/DHCP loop. Make sure you are flashing `v0.80.0` or later (which includes the 24 MHz → 100 MHz eMMC fallback for Hardkernel red-PCB Kingston eMMC modules).

## 4. Connect in a browser (HTTPS only)

Unlike local development (`http://localhost:8080`) or the `services.quark` NixOS service module, the appliance image listens on **HTTPS port `443` only** — port `80` is closed by the firewall (`nix/modules/appliance.nix`).

1. On a computer or phone on the same home network, open:

   ```text
   https://quark.local
   ```

   You can also check it from a terminal:

   ```bash
   curl -k https://quark.local/api/v1/health
   ```

   If `.local` mDNS does not resolve on your network, look up the device's IP in your router's DHCP leases and open `https://<LAN-IP>`.
2. Accept the browser's self-signed certificate warning.
3. Complete the first-run setup to create the initial owner/admin account and save your recovery phrase. There are no default login credentials.

## 5. SSH access (off by default)

SSH on the appliance image is **disabled by default**, **key-only** for the `quark` user, with **no default password** and **no root login** (`nix/modules/appliance.nix`).

To enable SSH after completing initial setup:

1. Open Quark in your browser or app and sign in as an admin.
2. Go to **Settings → Network** (`/settings/network`) → **SSH access**.
3. Add your SSH public key and toggle **SSH access** on.
4. Connect with:

   ```bash
   ssh quark@quark.local
   ```
