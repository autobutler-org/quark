# Hardkernel ODROID-C4 (Amlogic S905X3 / SM1) board profile.
{
  self,
  lib,
  pkgs,
  ...
}:

let
  uboot = self.packages.${pkgs.stdenv.hostPlatform.system}.uboot-odroidc4;
in
{
  imports = [ ./odroid-common.nix ];

  services.quark-appliance.ota = {
    enable = lib.mkDefault true;
    board = lib.mkDefault "odroidc4";
  };

  hardware.deviceTree.name = "amlogic/meson-sm1-odroid-c4.dtb";
  boot.kernelParams = [ "console=ttyAML0,115200n8" ];

  # Write the 512-byte-padded Amlogic FIP (u-boot.bin.sd.bin) while preserving
  # the MBR partition table at bytes 442..511 so sector 1 (offset 512) holds
  # the signed BL2 header expected by the SM1 BootROM.
  sdImage.postBuildCommands = ''
    dd if=${uboot}/u-boot.bin.sd.bin of=$img bs=1 count=442 conv=fsync,notrunc status=none
    dd if=${uboot}/u-boot.bin.sd.bin of=$img bs=512 skip=1 seek=1 conv=fsync,notrunc status=none
  '';
}
