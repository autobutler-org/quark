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
  rpiDesktopCfg = self.nixosConfigurations.rpi4b-desktop.config;
  rpiHeadlessCfg = self.nixosConfigurations.rpi4b.config;
  quarkExecStart = cfg.systemd.services.quark.serviceConfig.ExecStart;
in
assert cfg.services.quark-appliance.enable;
assert cfg.services.quark-de.enable;
assert cfg.services.greetd.enable;
assert cfg.services.greetd.settings.initial_session.user == "kiosk";
assert !cfg.programs.firefox.enable;
assert !cfg.services.quark-appliance.enforcePatentFreeClosure;
assert cfg.system.forbiddenDependenciesRegexes == [ ];
assert rpiHeadlessCfg.services.quark-appliance.enforcePatentFreeClosure;
assert lib.hasPrefix "${lib.getExe self.packages.${system}.quark} serve" quarkExecStart;
assert !(lib.hasInfix "quark-desktop" quarkExecStart);
assert lib.elem self.packages.${system}.quark-desktop cfg.environment.systemPackages;
assert
  cfg.hardware.graphics.enable
  && cfg.services.pipewire.enable
  && cfg.security.rtkit.enable
  && cfg.zramSwap.enable;
assert lib.elem "simpledrm" panfrostDesktop.config.boot.blacklistedKernelModules;
assert rpiDesktopCfg.services.quark-desktop.enable;
assert rpiDesktopCfg.services.quark-desktop.gpuProfile == "vc4";
assert lib.elem "cma=512M" rpiDesktopCfg.boot.kernelParams;
assert !rpiDesktopCfg.programs.firefox.enable;
assert !rpiDesktopCfg.services.quark-appliance.enforcePatentFreeClosure;
pkgs.writeText "quark-desktop-eval-check" (
  builtins.unsafeDiscardStringContext cfg.system.build.toplevel.drvPath
  + "\n"
  + builtins.unsafeDiscardStringContext rpiDesktopCfg.system.build.sdImage.drvPath
  + "\n"
)
