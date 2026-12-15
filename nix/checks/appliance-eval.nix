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

  rpiCfg = self.nixosConfigurations.rpi4b.config;
  rpi4DrvPath =
    assert rpiCfg.services.quark-appliance.enable;
    builtins.unsafeDiscardStringContext rpiCfg.system.build.sdImage.drvPath;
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
pkgs.writeText "quark-appliance-eval-check" (
  builtins.unsafeDiscardStringContext cfg.system.build.toplevel.drvPath + "\n" + rpi4DrvPath + "\n"
)
