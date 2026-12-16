# Raspberry Pi 4 (BCM2711) board profile for Quark OS images.
{ lib, ... }:

{
  services.quark-appliance.enable = true;

  sdImage.compressImage = true;
  hardware.enableRedistributableFirmware = true;
  networking.useDHCP = lib.mkDefault true;

  system.stateVersion = "27.05";
}
