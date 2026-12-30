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

  quarkVersion = nixpkgs.lib.getVersion cfg.services.quark-appliance.package;
  osRelease = nixpkgs.lib.splitString "\n" cfg.environment.etc."os-release".text;
  initrdRelease =
    system: system.config.boot.initrd.systemd.contents."/etc/initrd-release".source.drvPath;
  # The same appliance after a Quark-only release.
  bumpedSystem = minimalSystem.extendModules {
    modules = [
      (
        { lib, pkgs, ... }:
        {
          services.quark-appliance.package = lib.mkForce (
            pkgs.writeShellScriptBin "quark" "" // { version = "9.9.9"; }
          );
        }
      )
    ];
  };

  boards = [
    "rpi4b"
    "odroidn2"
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
        "x265"
      ];
    "${board}: ${builtins.unsafeDiscardStringContext boardCfg.system.build.sdImage.drvPath}"
  ) boards;

  releaseQuark =
    board:
    (import ../release-board.nix {
      flake = self;
      inherit board;
      version = "9.9.9";
      hash = nixpkgs.lib.fakeHash;
    }).config.systemd.services.quark.serviceConfig.ExecStart;

  n2Cfg = self.nixosConfigurations.odroidn2.config;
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
# The SanDisk Extreme 55DD stays off UAS (#5954), on a board that sets kernel parameters of its own too.
assert builtins.elem "usb-storage.quirks=0781:55dd:u" cfg.boot.kernelParams;
assert builtins.elem "usb-storage.quirks=0781:55dd:u" n2Cfg.boot.kernelParams;
# A TV answers the search for it, and fetches the photos cast to it (#4191), on serverutil.DefaultCastPort.
assert builtins.elem 41910 cfg.networking.firewall.allowedTCPPorts;
assert builtins.elem 41910 cfg.networking.firewall.allowedUDPPorts;
# Voice rooms send and receive sound (#5936) on serverutil.DefaultVoicePort, over UDP only.
assert builtins.elem 41911 cfg.networking.firewall.allowedUDPPorts;
assert !(builtins.elem 41911 cfg.networking.firewall.allowedTCPPorts);
assert cfg.services.avahi.enable;
assert nixpkgs.lib.hasInfix "<type>_quark._tcp</type>" cfg.services.avahi.extraServiceFiles.quark;
assert cfg.systemd.paths.quark-avahi-hostname-sync.pathConfig.PathChanged == "/etc/hostname";
assert builtins.elem "fastfetch-unwrapped" (map nixpkgs.lib.getName cfg.environment.systemPackages);
assert nixpkgs.lib.hasInfix "quark-logo.txt" fastfetchConfig;
assert nixpkgs.lib.hasInfix "/bin/fastfetch" cfg.programs.bash.loginShellInit;
assert nixpkgs.lib.hasInfix "$- == *i*" cfg.programs.bash.loginShellInit;
# os-release names Quark (#5142), and ID stays nixos for software that branches on it.
assert builtins.elem "NAME=Quark" osRelease;
assert builtins.elem "PRETTY_NAME=\"Quark ${quarkVersion}\"" osRelease;
assert builtins.elem "VERSION=\"${quarkVersion}\"" osRelease;
assert builtins.elem "HOME_URL=\"https://github.com/autobutler-org/quark\"" osRelease;
assert builtins.elem "LOGO=quark" osRelease;
assert builtins.elem "ID=nixos" osRelease;
assert builtins.elem "VERSION_ID=\"${cfg.system.nixos.release}\"" osRelease;
assert nixpkgs.lib.hasInfix "PRETTY_NAME=\"Quark 9.9.9\""
  bumpedSystem.config.environment.etc."os-release".text;
# A Quark release must not rebuild the initrd, or every OTA update downloads a new one.
assert initrdRelease minimalSystem == initrdRelease bumpedSystem;
assert cfg.services.quark-appliance.enforcePatentFreeClosure;
assert
  cfg.system.forbiddenDependenciesRegexes == [
    "ffmpeg"
    "x265"
  ];
assert
  cfg.systemd.services.quark.environment.QUARK_DATABASE_URL
  == "postgres:///quark?host=/run/postgresql";
assert nixpkgs.lib.hasInfix "libheif" cfg.systemd.services.quark.environment.LD_LIBRARY_PATH;
assert cfg.systemd.services.quark.serviceConfig.AmbientCapabilities == [ "CAP_NET_BIND_SERVICE" ];
assert cfg.systemd.services.quark.serviceConfig.User == "quark";
# What the SD images and OTA updates ship is the release binary (#5315).
assert builtins.all (
  board: nixpkgs.lib.hasInfix "-quark-9.9.9/bin/quark" (releaseQuark board)
) boards;
assert n2Cfg.hardware.deviceTree.name == "amlogic/meson-g12b-odroid-n2-plus.dtb";
assert builtins.elem "simpledrm" n2Cfg.boot.blacklistedKernelModules;
# The screen console comes last so it is /dev/console (#5214).
assert
  builtins.filter (pkgs.lib.hasPrefix "console=") n2Cfg.boot.kernelParams == [
    "console=ttyAML0,115200n8"
    "console=tty0"
  ];
assert n2Cfg.sdImage.firmwarePartitionOffset == 16;
assert n2Cfg.sdImage.populateFirmwareCommands == "";
assert !(cfg.services.quark-appliance.ota.enable);
assert !(cfg.systemd.services ? quark-ota-update);
assert !(cfg.systemd.services ? quark-ota-healthcheck);
assert otaCfg.services.quark-appliance.ota.enable;
assert
  otaCfg.services.quark-appliance.ota.manifestUrl
  == "https://quark.releases.autobutler.org/nixos/boards/rpi4b/latest.json";
assert
  otaCfg.services.quark-appliance.ota.cacheUrl == "https://quark.releases.autobutler.org/nixos/cache";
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
assert nixpkgs.lib.hasInfix "\"org.freedesktop.login1.reboot\"" otaCfg.security.polkit.extraConfig;
assert !(nixpkgs.lib.hasInfix "org.freedesktop.login1" cfg.security.polkit.extraConfig);
assert otaCfg.services.quark-appliance.enforcePatentFreeClosure;
assert
  otaCfg.system.forbiddenDependenciesRegexes == [
    "ffmpeg"
    "x265"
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
