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

        # Bluetooth speakers (#5464, docs/design/frame-bluetooth-audio.md Decisions 2, 5 and 9).
        # The kiosk never advertises itself or accepts pairing on its own: the Quark backend
        # opens a short pairing window over D-Bus when an admin asks for one.
        hardware.bluetooth = {
          enable = true;
          powerOnBoot = true;
          settings = {
            General = {
              Discoverable = false;
              Pairable = false;
              JustWorksRepairing = "never";
            };
            Policy = {
              AutoEnable = true;
              ReconnectIntervals = "1,2,4,8,16,32,64";
            };
          };
        };

        # A2DP output only, patent-free codecs (SBC, SBC-XQ, Opus; no aptX or LDAC), no
        # headset profile, and no built-in HDMI or 3.5 mm output to fall back to when a
        # speaker disconnects.
        services.pipewire.wireplumber.extraConfig."51-quark-bluetooth" = {
          "monitor.bluez.properties" = {
            "bluez5.enable-sbc-xq" = true;
            "bluez5.roles" = [ "a2dp_sink" ];
            "bluez5.codecs" = [
              "sbc"
              "sbc_xq"
              "opus_05"
              "opus_g"
            ];
          };
          "wireplumber.settings" = {
            "bluetooth.autoswitch-to-headset-profile" = false;
          };
          "monitor.alsa.rules" = [
            {
              matches = [ { "node.name" = "~alsa_output.*"; } ];
              actions.update-props."node.disabled" = true;
            }
          ];
        };

        # With the ALSA outputs gone, streams park on this silent sink while no speaker is
        # connected instead of failing to open an audio device.
        services.pipewire.extraConfig.pipewire."51-quark-silent-sink"."context.objects" = [
          {
            factory = "adapter";
            args = {
              "factory.name" = "support.null-audio-sink";
              "node.name" = "quark-silent";
              "node.description" = "No speaker connected";
              "media.class" = "Audio/Sink";
              "audio.position" = "FL,FR";
              "priority.session" = 1;
            };
          }
        ];

        # BlueZ lets every user send to org.bluez by default. Scope the quark service user to
        # what adapter, device and agent management needs.
        services.dbus.packages = [
          (pkgs.writeTextFile {
            name = "quark-bluetooth-dbus-policy";
            destination = "/share/dbus-1/system.d/quark-bluetooth.conf";
            text = ''
              <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
               "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
              <busconfig>
                <policy user="quark">
                  <deny send_destination="org.bluez"/>
                  <allow send_destination="org.bluez" send_interface="org.bluez.Adapter1"/>
                  <allow send_destination="org.bluez" send_interface="org.bluez.Device1"/>
                  <allow send_destination="org.bluez" send_interface="org.bluez.AgentManager1"/>
                  <allow send_destination="org.bluez" send_interface="org.freedesktop.DBus.ObjectManager"/>
                  <allow send_destination="org.bluez" send_interface="org.freedesktop.DBus.Properties"/>
                  <allow send_destination="org.bluez" send_interface="org.freedesktop.DBus.Introspectable"/>
                </policy>
              </busconfig>
            '';
          })
        ];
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
