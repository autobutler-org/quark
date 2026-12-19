# NixOS desktop kiosk module for Quark: layers quark-de (Sway + greetd autologin)
# and the Flutter Linux desktop client over the headless quark-appliance service.
{
  self,
  quark-de,
}:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.quark-desktop;
in
{
  imports = [
    self.nixosModules.quark-appliance
    quark-de.nixosModules.default
  ];

  options.services.quark-desktop = {
    enable = lib.mkEnableOption "the Quark desktop kiosk environment";

    user = lib.mkOption {
      type = lib.types.str;
      default = "kiosk";
      description = "Unprivileged user logged into the Quark DE Sway kiosk session via greetd.";
    };

    desktopPackage = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.quark-desktop;
      defaultText = lib.literalExpression "self.packages.\${pkgs.stdenv.hostPlatform.system}.quark-desktop";
      description = "The Quark Flutter desktop client package exposed on PATH as quark.";
    };

    enableBrowser = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether to enable Firefox in the desktop kiosk closure. Disabled by default
        to minimize image size and avoid bundling browser media codecs (#2378).
      '';
    };

    gpuProfile = lib.mkOption {
      type = lib.types.enum [
        "generic"
        "vc4"
        "panfrost"
      ];
      default = "generic";
      description = ''
        Board GPU driver profile: "generic" leaves kernel graphics defaults intact,
        "vc4" reserves 512M CMA for Raspberry Pi VC4 KMS, and "panfrost" blacklists
        simpledrm so Mesa Panfrost binds cleanly on Arm Mali boards.
      '';
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      {
        services.quark-appliance.enable = true;

        # Headless appliance images keep enforcePatentFreeClosure = true (#2378),
        # whereas the desktop kiosk variant bundles the Flutter Linux desktop client
        # (linux/AppImageBuilder.yml) which links libmpv/ffmpeg for client-side media playback.
        services.quark-appliance.enforcePatentFreeClosure = lib.mkForce false;

        # Desktop kiosk OTA channels are not published yet; keep OTA off so desktop
        # images never pull a headless board closure when importing a headless profile.
        services.quark-appliance.ota.enable = lib.mkOverride 900 false;

        services.quark-de = {
          enable = true;
          autologin.user = cfg.user;
        };

        # Priority 900 overrides quark-de's lib.mkDefault true while still letting
        # user configurations override programs.firefox.enable normally.
        programs.firefox.enable = lib.mkOverride 900 cfg.enableBrowser;

        users.users.${cfg.user} = {
          isNormalUser = true;
          extraGroups = [
            "video"
            "audio"
            "input"
            "render"
          ];
        };

        # Expose the Flutter desktop client on global PATH as quark while
        # quark.service keeps invoking the Go server by Nix store path (#3986).
        environment.systemPackages = [ cfg.desktopPackage ];

        hardware.graphics.enable = true;
        services.pipewire = {
          enable = true;
          alsa.enable = true;
          pulse.enable = true;
        };
        security.rtkit.enable = true;
      }

      (lib.mkIf (cfg.gpuProfile == "vc4") {
        boot.kernelParams = [ "cma=512M" ];
      })

      (lib.mkIf (cfg.gpuProfile == "panfrost") {
        boot.blacklistedKernelModules = [ "simpledrm" ];
      })
    ]
  );
}
