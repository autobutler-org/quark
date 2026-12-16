{
  self,
  pkgs,
  nixpkgs,
}:

let
  system = pkgs.stdenv.hostPlatform.system;

  minimalSystem = nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      self.nixosModules.quark-appliance
      {
        services.quark-appliance.enable = true;
        boot.loader.grub.enable = false;
        fileSystems."/" = {
          device = "/dev/null";
          fsType = "ext4";
        };
        system.stateVersion = "27.05";
      }
    ];
  };

  cfg = minimalSystem.config;

  boards = [
    "rpi4b"
    "odroidn2"
    "odroidc4"
    "odroidm1s"
  ];

  boardDrvPaths = map (
    board:
    let
      boardCfg = self.nixosConfigurations.${board}.config;
    in
    assert boardCfg.services.quark-appliance.enable;
    assert boardCfg.services.quark-appliance.enforcePatentFreeClosure;
    assert
      boardCfg.system.forbiddenDependenciesRegexes == [
        "ffmpeg"
        "libheif"
        "libde265"
      ];
    "${board}: ${builtins.unsafeDiscardStringContext boardCfg.system.build.sdImage.drvPath}"
  ) boards;

  n2Cfg = self.nixosConfigurations.odroidn2.config;
  c4Cfg = self.nixosConfigurations.odroidc4.config;
  m1sCfg = self.nixosConfigurations.odroidm1s.config;
in
assert cfg.networking.hostName == "";
assert cfg.systemd.services.sshd.unitConfig.ConditionPathExists == "/var/lib/quark/ssh-enabled";
assert cfg.services.postgresql.enable;
assert cfg.services.tailscale.enable;
assert cfg.services.tailscale.disableUpstreamLogging;
assert cfg.services.udisks2.enable;
assert cfg.services.avahi.enable;
assert nixpkgs.lib.hasInfix "<type>_quark._tcp</type>" cfg.services.avahi.extraServiceFiles.quark;
assert cfg.systemd.paths.quark-avahi-hostname-sync.pathConfig.PathChanged == "/etc/hostname";
assert cfg.services.quark-appliance.enforcePatentFreeClosure;
assert
  cfg.system.forbiddenDependenciesRegexes == [
    "ffmpeg"
    "libheif"
    "libde265"
  ];
assert
  cfg.systemd.services.quark.environment.QUARK_DATABASE_URL
  == "postgres:///quark?host=/run/postgresql";
assert cfg.systemd.services.quark.serviceConfig.AmbientCapabilities == [ "CAP_NET_BIND_SERVICE" ];
assert cfg.systemd.services.quark.serviceConfig.User == "quark";
assert n2Cfg.hardware.deviceTree.name == "amlogic/meson-g12b-odroid-n2-plus.dtb";
assert builtins.elem "simpledrm" n2Cfg.boot.blacklistedKernelModules;
assert n2Cfg.sdImage.firmwarePartitionOffset == 16;
assert n2Cfg.sdImage.populateFirmwareCommands == "";
assert c4Cfg.hardware.deviceTree.name == "amlogic/meson-sm1-odroid-c4.dtb";
assert builtins.elem "simpledrm" c4Cfg.boot.blacklistedKernelModules;
assert m1sCfg.hardware.deviceTree.name == "rockchip/rk3566-odroid-m1s.dtb";
assert nixpkgs.lib.hasInfix "KERNEL==\"end*\"" m1sCfg.services.udev.extraRules;
pkgs.writeText "quark-appliance-eval-check" (
  builtins.concatStringsSep "\n" (
    [ (builtins.unsafeDiscardStringContext cfg.system.build.toplevel.drvPath) ] ++ boardDrvPaths
  )
  + "\n"
)
