# Hardkernel ODROID-M1S (Rockchip RK3566) board profile.
{
  self,
  lib,
  pkgs,
  ...
}:

let
  uboot = self.packages.${pkgs.stdenv.hostPlatform.system}.uboot-odroidm1s;
in
{
  imports = [ ./odroid-common.nix ];

  services.quark-appliance.ota = {
    enable = lib.mkDefault true;
    board = lib.mkDefault "odroidm1s";
  };

  hardware.deviceTree.name = "rockchip/rk3566-odroid-m1s.dtb";
  boot.kernelParams = [ "console=ttyS2,1500000n8" ];

  # Rockchip RK3566 BootROM loads u-boot-rockchip.bin at sector 64 (32 KiB).
  sdImage.postBuildCommands = ''
    dd if=${uboot}/u-boot-rockchip.bin of=$img bs=32k seek=1 conv=notrunc status=none
  '';

  # Rename the default device-tree Ethernet interface (end*) to eth0.
  services.udev.extraRules = ''
    SUBSYSTEM=="net", ACTION=="add", DRIVERS=="?*", KERNEL=="end*", NAME="eth0"
  '';
}
