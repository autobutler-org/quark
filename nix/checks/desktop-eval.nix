{
  self,
  pkgs,
  nixpkgs,
}:

let
  inherit (nixpkgs) lib;
  system = pkgs.stdenv.hostPlatform.system;

  mkDesktopSystem =
    extra:
    nixpkgs.lib.nixosSystem {
      inherit system;
      modules = [
        self.nixosModules.quark-desktop
        {
          services.quark-desktop.enable = true;
          boot.loader.grub.enable = false;
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "27.05";
        }
        extra
      ];
    };

  minimalDesktop = mkDesktopSystem { };
  panfrostDesktop = mkDesktopSystem {
    services.quark-desktop.gpuProfile = "panfrost";
  };

  cfg = minimalDesktop.config;
  bluetoothSettings = cfg.hardware.bluetooth.settings;
  wireplumberBluetooth = cfg.services.pipewire.wireplumber.extraConfig."51-quark-bluetooth";
  bluezMonitor = wireplumberBluetooth."monitor.bluez.properties";
  alsaOutputRule = lib.head wireplumberBluetooth."monitor.alsa.rules";
  silentSink =
    lib.head
      cfg.services.pipewire.extraConfig.pipewire."51-quark-silent-sink"."context.objects";
  bluetoothDbusPolicy =
    (lib.findFirst (
      p: p.name == "quark-bluetooth-dbus-policy"
    ) (throw "quark-bluetooth-dbus-policy missing") cfg.services.dbus.packages).text;
  quarkExecStart = cfg.systemd.services.quark.serviceConfig.ExecStart;

  desktopBoards = [
    {
      name = "rpi4b-desktop";
      headless = "rpi4b";
      gpuProfile = "vc4";
      dtb = null;
    }
    {
      name = "odroidn2-desktop";
      headless = "odroidn2";
      gpuProfile = "panfrost";
      dtb = "amlogic/meson-g12b-odroid-n2-plus.dtb";
    }
  ];

  armPkgs = self.packages.aarch64-linux;

  boardDrvPaths = map (
    board:
    let
      boardCfg = self.nixosConfigurations.${board.name}.config;
      headlessCfg = self.nixosConfigurations.${board.headless}.config;
      boardExecStart = boardCfg.systemd.services.quark.serviceConfig.ExecStart;
      boardBlacklist = boardCfg.boot.blacklistedKernelModules;
      boardSdImage = builtins.unsafeDiscardStringContext boardCfg.system.build.sdImage.drvPath;
    in
    assert boardCfg.services.quark-desktop.enable;
    assert boardCfg.services.quark-desktop.gpuProfile == board.gpuProfile;
    assert board.gpuProfile != "vc4" || lib.elem "cma=512M" boardCfg.boot.kernelParams;
    assert board.gpuProfile != "panfrost" || lib.elem "simpledrm" boardBlacklist;
    assert board.dtb == null || boardCfg.hardware.deviceTree.name == board.dtb;
    assert !boardCfg.programs.firefox.enable;
    assert !boardCfg.services.quark-appliance.enforcePatentFreeClosure;
    assert !boardCfg.services.quark-appliance.ota.enable;
    assert headlessCfg.services.quark-appliance.enforcePatentFreeClosure;
    assert boardCfg.hardware.bluetooth.enable;
    assert !headlessCfg.hardware.bluetooth.enable;
    assert !(headlessCfg.services.pipewire.wireplumber.extraConfig ? "51-quark-bluetooth");
    assert
      !(lib.any (p: p.name or "" == "quark-bluetooth-dbus-policy") headlessCfg.services.dbus.packages);
    assert lib.hasPrefix "${lib.getExe armPkgs.quark} serve" boardExecStart;
    assert !(lib.hasInfix "quark-desktop" boardExecStart);
    assert lib.elem armPkgs.quark-desktop boardCfg.environment.systemPackages;
    "${board.name}: ${boardSdImage}"
  ) desktopBoards;

  desktopPackageOverride = pkgs.callPackage ../packages/quark-desktop.nix {
    version = "0.99.0";
    hash = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
  };
  overrideDrv = builtins.unsafeDiscardStringContext desktopPackageOverride.drvPath;
in
assert cfg.services.quark-appliance.enable;
assert cfg.services.quark-de.enable;
assert cfg.services.greetd.enable;
assert cfg.services.greetd.settings.initial_session.user == "kiosk";
assert !cfg.programs.firefox.enable;
assert !cfg.services.quark-appliance.enforcePatentFreeClosure;
assert cfg.system.forbiddenDependenciesRegexes == [ ];
assert lib.hasPrefix "${lib.getExe self.packages.${system}.quark} serve" quarkExecStart;
assert !(lib.hasInfix "quark-desktop" quarkExecStart);
assert lib.elem self.packages.${system}.quark-desktop cfg.environment.systemPackages;
assert
  cfg.hardware.graphics.enable
  && cfg.services.pipewire.enable
  && cfg.security.rtkit.enable
  && cfg.zramSwap.enable;
# Hardened BlueZ: nothing can discover or pair with the kiosk on its own (#5464).
assert cfg.hardware.bluetooth.enable && cfg.hardware.bluetooth.powerOnBoot;
assert !bluetoothSettings.General.Discoverable;
assert !bluetoothSettings.General.Pairable;
assert bluetoothSettings.General.JustWorksRepairing == "never";
assert bluetoothSettings.Policy.AutoEnable;
assert bluetoothSettings.Policy.ReconnectIntervals == "1,2,4,8,16,32,64";
# WirePlumber: A2DP only, patent-free codecs, never the built-in HDMI/3.5 mm output.
assert bluezMonitor."bluez5.enable-sbc-xq";
assert bluezMonitor."bluez5.roles" == [ "a2dp_sink" ];
assert
  !(lib.any (c: lib.hasPrefix "aptx" c || lib.hasPrefix "ldac" c) bluezMonitor."bluez5.codecs");
assert !wireplumberBluetooth."wireplumber.settings"."bluetooth.autoswitch-to-headset-profile";
assert (lib.head alsaOutputRule.matches)."node.name" == "~alsa_output.*";
assert alsaOutputRule.actions.update-props."node.disabled";
assert silentSink.args."factory.name" == "support.null-audio-sink";
# D-Bus: user quark reaches only the org.bluez interfaces pairing needs.
assert lib.hasInfix ''<policy user="quark">'' bluetoothDbusPolicy;
assert lib.hasInfix ''<deny send_destination="org.bluez"/>'' bluetoothDbusPolicy;
assert lib.all (i: lib.hasInfix ''send_interface="${i}"'' bluetoothDbusPolicy) [
  "org.bluez.Adapter1"
  "org.bluez.Device1"
  "org.bluez.AgentManager1"
  "org.freedesktop.DBus.ObjectManager"
  "org.freedesktop.DBus.Properties"
];
assert lib.elem "simpledrm" panfrostDesktop.config.boot.blacklistedKernelModules;
assert desktopPackageOverride.version == "0.99.0";
pkgs.writeText "quark-desktop-eval-check" (
  builtins.concatStringsSep "\n" (
    [
      (builtins.unsafeDiscardStringContext cfg.system.build.toplevel.drvPath)
      "quark-desktop-override: ${overrideDrv}"
    ]
    ++ boardDrvPaths
  )
  + "\n"
)
