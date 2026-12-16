# Shared NixOS SD/eMMC image profile for Hardkernel Odroid boards.
{
  config,
  lib,
  modulesPath,
  ...
}:

{
  imports = [ "${modulesPath}/installer/sd-card/sd-image.nix" ];

  boot.loader.grub.enable = false;
  boot.loader.generic-extlinux-compatible.enable = true;

  # SimpleDRM conflicts with Panfrost on Amlogic/Rockchip GPUs.
  boot.blacklistedKernelModules = [ "simpledrm" ];

  sdImage = {
    firmwarePartitionOffset = 16;
    populateFirmwareCommands = "";
    populateRootCommands = ''
      mkdir -p ./files/boot
      ${config.boot.loader.generic-extlinux-compatible.populateCmd} -c ${config.system.build.toplevel} -d ./files/boot
    '';
    compressImage = true;
  };

  nixpkgs.config.allowUnfreePredicate =
    pkg:
    builtins.elem (lib.getName pkg) [
      "rkbin"
      "amlogic-boot-fip"
    ];

  hardware.enableRedistributableFirmware = true;
  services.quark-appliance.enable = true;
  networking.useDHCP = lib.mkDefault true;

  system.stateVersion = "27.05";
}
