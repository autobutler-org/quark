{
  self,
  pkgs,
  nixpkgs,
}:

let
  system = pkgs.stdenv.hostPlatform.system;

  testManifestPubKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIqI4910CfGV/VLbLTy6XXLKZwm/HZQSG/N0iAG0D29c quark-ota-manifest-test";
  testCachePubKey = "quark-ota-cache-test-1:gTl3Dqh9F19Wo1Rmw0x+zMuNipG07jeiXfYPW4/Js5Q=";

  baseTestConfig = {
    services.quark-appliance.enable = true;
    boot.loader.grub.enable = false;
    fileSystems."/" = {
      device = "/dev/null";
      fsType = "ext4";
    };
    system.stateVersion = "27.05";
  };

  minimalSystem = nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      self.nixosModules.quark-appliance
      baseTestConfig
    ];
  };

  otaSystem = nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      self.nixosModules.quark-appliance
      baseTestConfig
      {
        services.quark-appliance.ota = {
          enable = true;
          board = "rpi4b";
          manifestPublicKey = testManifestPubKey;
          trustedPublicKeys = [ testCachePubKey ];
        };
      }
    ];
  };

  otaStaticTimerSystem = nixpkgs.lib.nixosSystem {
    inherit system;
    modules = [
      self.nixosModules.quark-appliance
      baseTestConfig
      {
        services.quark-appliance.ota = {
          enable = true;
          board = "rpi4b";
          manifestPublicKey = testManifestPubKey;
          trustedPublicKeys = [ testCachePubKey ];
          schedule = "daily";
        };
      }
    ];
  };

  cfg = minimalSystem.config;
  otaCfg = otaSystem.config;
  otaStaticTimerCfg = otaStaticTimerSystem.config;
  fastfetchConfig = cfg.environment.etc."xdg/fastfetch/config.jsonc".text;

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
    assert boardCfg.services.quark-appliance.ota.enable;
    assert boardCfg.services.quark-appliance.ota.board == board;
    assert boardCfg.services.quark-appliance.ota.manifestPublicKey != "";
    assert boardCfg.services.quark-appliance.ota.trustedPublicKeys != [ ];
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
# Remote access needs a UDP port a home router can forward (#4273); 0 would
# mean a random port on every start.
assert cfg.services.tailscale.port == 41641;
assert cfg.services.tailscale.openFirewall;
assert cfg.services.udisks2.enable;
assert cfg.services.avahi.enable;
assert nixpkgs.lib.hasInfix "<type>_quark._tcp</type>" cfg.services.avahi.extraServiceFiles.quark;
assert cfg.systemd.paths.quark-avahi-hostname-sync.pathConfig.PathChanged == "/etc/hostname";
assert builtins.elem "fastfetch-unwrapped" (map nixpkgs.lib.getName cfg.environment.systemPackages);
assert nixpkgs.lib.hasInfix "quark-logo.txt" fastfetchConfig;
assert nixpkgs.lib.hasInfix "/bin/fastfetch" cfg.programs.bash.loginShellInit;
assert nixpkgs.lib.hasInfix "$- == *i*" cfg.programs.bash.loginShellInit;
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
assert !(cfg.services.quark-appliance.ota.enable);
assert !(cfg.systemd.services ? quark-ota-update);
assert !(cfg.systemd.services ? quark-ota-healthcheck);
assert otaCfg.services.quark-appliance.ota.enable;
assert
  otaCfg.services.quark-appliance.ota.manifestUrl
  == "https://quarkrelease.blob.core.windows.net/releases/nixos/boards/rpi4b/latest.json";
assert
  otaCfg.services.quark-appliance.ota.cacheUrl
  == "https://quarkrelease.blob.core.windows.net/releases/nixos/cache";
assert otaCfg.services.quark-appliance.ota.schedule == null;
assert otaCfg.systemd.services ? quark-ota-update;
assert !(otaCfg.systemd.timers ? quark-ota-update);
assert otaStaticTimerCfg.systemd.timers ? quark-ota-update;
assert otaCfg.systemd.services ? quark-ota-healthcheck;
assert otaCfg.systemd.services.quark-ota-update.serviceConfig.Type == "oneshot";
assert otaCfg.systemd.services.quark-ota-healthcheck.serviceConfig.Type == "oneshot";
assert builtins.elem "multi-user.target" otaCfg.systemd.services.quark-ota-healthcheck.wantedBy;
assert builtins.elem "quark.service" otaCfg.systemd.services.quark-ota-healthcheck.after;
assert builtins.elem testCachePubKey otaCfg.nix.settings.trusted-public-keys;
assert builtins.elem "nix-command" otaCfg.nix.settings.experimental-features;
assert otaCfg.nix.settings.require-sigs;
assert builtins.elem "d /var/lib/quark/ota 0750 root quark -" otaCfg.systemd.tmpfiles.rules;
assert nixpkgs.lib.hasInfix "\"quark-ota-update.service\"" otaCfg.security.polkit.extraConfig;
assert otaCfg.services.quark-appliance.enforcePatentFreeClosure;
assert
  otaCfg.system.forbiddenDependenciesRegexes == [
    "ffmpeg"
    "libheif"
    "libde265"
  ];
pkgs.writeText "quark-appliance-eval-check" (
  builtins.concatStringsSep "\n" (
    [
      (builtins.unsafeDiscardStringContext cfg.system.build.toplevel.drvPath)
      (builtins.unsafeDiscardStringContext otaCfg.system.build.toplevel.drvPath)
    ]
    ++ boardDrvPaths
  )
  + "\n"
)
