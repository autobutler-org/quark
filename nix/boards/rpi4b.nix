# Raspberry Pi 4 (BCM2711) board profile for Quark OS images.
{ lib, ... }:

{
  services.quark-appliance = {
    enable = true;
    ota = {
      enable = lib.mkDefault true;
      board = lib.mkDefault "rpi4b";
    };
  };

  # The build workflow compresses the image with xz (#5240).
  sdImage.compressImage = false;

  # sd-image-aarch64.nix lists initrd modules for every board it supports, and the Raspberry Pi
  # kernel does not build some of them (dw-hdmi is the first), which fails the initrd module
  # closure (#5200). Missing ones are skipped; the kernel itself is not rebuilt by this.
  nixpkgs.overlays = [
    (_final: prev: {
      makeModulesClosure = args: prev.makeModulesClosure (args // { allowMissing = true; });
    })
  ];

  hardware.enableRedistributableFirmware = true;
  networking.useDHCP = lib.mkDefault true;

  system.stateVersion = "27.05";
}
