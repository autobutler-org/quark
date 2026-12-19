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
    {
      name = "odroidc4-desktop";
      headless = "odroidc4";
      gpuProfile = "panfrost";
      dtb = "amlogic/meson-sm1-odroid-c4.dtb";
    }
    {
      name = "odroidm1s-desktop";
      headless = "odroidm1s";
      gpuProfile = "panfrost";
      dtb = "rockchip/rk3566-odroid-m1s.dtb";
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
