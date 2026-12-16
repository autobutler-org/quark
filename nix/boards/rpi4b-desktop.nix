# Raspberry Pi 4 (BCM2711) desktop kiosk profile for Quark OS images.
{ ... }:

{
  imports = [ ./rpi4b.nix ];

  services.quark-desktop = {
    enable = true;
    gpuProfile = "vc4";
  };
}
