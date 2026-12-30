# NixOS appliance module for Quark: provisions the unprivileged quark service,
# local Unix-socket PostgreSQL, udisks2, Tailscale, Avahi, SSH, polkit rules,
# mutable hostname support, and the #2378 media codec closure guard.
self:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.quark-appliance;
  quarkVersion = lib.getVersion cfg.package;
  runtime = import ./runtime.nix { inherit lib pkgs; };
  initrdRelease = pkgs.writeText "initrd-release" ''
    ID=nixos
    NAME=Quark
    PRETTY_NAME="Quark (Initrd)"
    VERSION_ID="${config.system.nixos.release}"
  '';
in
{
  imports = [ ./ota.nix ];

  options.services.quark-appliance = {
    enable = lib.mkEnableOption "the Quark personal cloud appliance";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.quark;
      defaultText = lib.literalExpression "self.packages.\${pkgs.stdenv.hostPlatform.system}.quark";
      description = "The Quark server package to run.";
    };

    httpsPort = lib.mkOption {
      type = lib.types.port;
      default = 443;
      description = "TCP port Quark listens on for HTTPS traffic.";
    };

    defaultHostname = lib.mkOption {
      type = lib.types.str;
      default = "quark";
      description = "Initial hostname seeded into /etc/hostname when no hostname exists yet.";
    };

    dataDir = lib.mkOption {
      type = lib.types.strMatching "/[A-Za-z0-9_./-]+";
      default = "/var/lib/quark/data";
      example = "/mnt/disk/quark";
      description = ''
        Directory Quark keeps its files, keys and working state in
        (`QUARK_DATA_DIR`), for example on a second disk. It is made if it is
        missing and must be empty or already Quark's. Changing it does not
        move what is in the old one.
      '';
    };

    enableSSHByDefault = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether to seed /var/lib/quark/ssh-enabled on first boot (for dev builds).";
    };

    postgresql = {
      package = lib.mkOption {
        type = lib.types.package;
        default = pkgs.postgresql_19;
        defaultText = lib.literalExpression "pkgs.postgresql_19";
        description = "Pinned PostgreSQL package to prevent silent major-version PGDATA mismatches.";
      };

      sharedBuffers = lib.mkOption {
        type = lib.types.str;
        default = "64MB";
        description = "PostgreSQL shared_buffers setting tuned for constrained SBCs.";
      };
    };

    enforcePatentFreeClosure = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Reject ffmpeg and the x265 encoder (#2378) from the NixOS system closure. libheif and its HEVC decoder are allowed, to show HEIC photos (#4202).";
    };
  };

  config = lib.mkIf cfg.enable {
    # Only the display fields name Quark. ID and VERSION_ID stay NixOS's, because
    # software branches on them, switch-to-configuration included (#5142).
    system.nixos.extraOSReleaseArgs = {
      NAME = "Quark";
      PRETTY_NAME = "Quark ${quarkVersion}";
      VERSION = quarkVersion;
      HOME_URL = "https://github.com/autobutler-org/quark";
      LOGO = "quark";
    };
    # The initrd carries its own copy. Leaving the Quark version out of it keeps a
    # Quark release from rebuilding the initrd and adding it to every OTA download.
    boot.initrd.systemd.contents = {
      "/etc/os-release".source = lib.mkForce initrdRelease;
      "/etc/initrd-release".source = lib.mkForce initrdRelease;
    };

    users.groups.quark = { };
    users.users.quark = {
      isSystemUser = true;
      group = "quark";
      home = "/var/lib/quark";
      createHome = true;
      # ssh_platform_linux.go checks /etc/passwd for a valid login shell so
      # admin-managed SSH access with authorized_keys can sign in as quark.
      shell = pkgs.bashInteractive;
    };

    systemd.tmpfiles.rules = [
      "d /var/lib/quark 0750 quark quark -"
      "d ${cfg.dataDir} 0750 quark quark -"
      "d /var/lib/quark/.ssh 0700 quark quark -"
    ]
    ++ lib.optional cfg.enableSSHByDefault "f /var/lib/quark/ssh-enabled 0644 quark quark - enabled";

    # Keep /etc/hostname mutable so org.freedesktop.hostname1.SetStaticHostname
    # persists across reboots while seeding defaultHostname before systemd starts.
    networking.hostName = "";
    system.activationScripts.quarkHostname = lib.stringAfter [ "etc" ] ''
      if [ ! -s /etc/hostname ]; then
        printf '%s\n' ${lib.escapeShellArg cfg.defaultHostname} > /etc/hostname
      fi
    '';
    systemd.services."systemd-hostnamed".environment.SYSTEMD_ETC_HOSTNAME = lib.mkForce "/etc/hostname";

    services.avahi = {
      enable = true;
      nssmdns4 = true;
      openFirewall = true;
      settings.publish = {
        disable-publishing = false;
        disable-user-service-publishing = false;
        publish-addresses = true;
      };
      extraServiceFiles.quark = ''
        <?xml version="1.0" standalone='no'?>
        <!DOCTYPE service-group SYSTEM "avahi-service.dtd">
        <service-group>
          <name replace-wildcards="yes">Quark on %h</name>
          <service>
            <type>_quark._tcp</type>
            <port>${toString cfg.httpsPort}</port>
          </service>
        </service-group>
      '';
    };

    # avahi-daemon runs with ProtectHostname=true (isolated UTS namespace) and
    # reads the hostname only at startup, so restart it whenever /etc/hostname changes.
    systemd.paths.quark-avahi-hostname-sync = {
      description = "Watch /etc/hostname to sync Avahi mDNS hostname";
      wantedBy = [ "multi-user.target" ];
      pathConfig = {
        PathChanged = "/etc/hostname";
        Unit = "quark-avahi-hostname-sync.service";
      };
    };
    systemd.services.quark-avahi-hostname-sync = {
      description = "Restart Avahi after hostname change";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${config.systemd.package}/bin/systemctl try-restart avahi-daemon.service";
      };
    };

    services.openssh = {
      enable = true;
      openFirewall = true;
      authorizedKeysInHomedir = false;
      authorizedKeysFiles = lib.mkForce [ "/var/lib/quark/.ssh/authorized_keys" ];
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "no";
        AllowUsers = [ "quark" ];
      };
    };

    # Gate sshd startup on a writable flag file instead of mutating read-only
    # /etc/systemd/system symlinks via EnableUnitFiles/DisableUnitFiles.
    systemd.services.sshd.unitConfig.ConditionPathExists = "/var/lib/quark/ssh-enabled";

    # fastfetch prints the Quark logo beside the board details (#5141).
    # fastfetch-unwrapped loads its optional libraries only when present, which
    # keeps the wrapped package's imagemagick out of the closure.
    # Every module reads /proc, /sys or disk usage: none spawns a process or touches
    # the network, and none names the household (user, hostname, address, tailnet).
    environment.systemPackages = [ pkgs.fastfetch-unwrapped ];
    environment.etc."xdg/fastfetch/config.jsonc".text = builtins.toJSON {
      logo = {
        type = "file";
        source = "${./quark-logo.txt}";
        color = {
          "1" = "38;2;108;92;214";
          "2" = "38;2;58;134;214";
          "3" = "38;2;38;184;196";
        };
        padding.right = 2;
      };
      display.color = "cyan";
      modules = [
        {
          type = "custom";
          format = "Quark ${quarkVersion}";
          outputColor = "cyan";
        }
        "separator"
        "host"
        "kernel"
        "uptime"
        "memory"
        {
          type = "disk";
          key = "Disk";
          folders = "/";
          format = "{size-used} / {size-total} ({size-percentage})";
        }
        "cpu"
      ];
    };
    # Login shells only, and only with a terminal on both ends: scp, sftp,
    # rsync and `ssh host command` never see the output.
    programs.bash.loginShellInit = ''
      if [[ $- == *i* && -t 0 && -t 1 ]]; then
        ${lib.getExe pkgs.fastfetch-unwrapped}
      fi
    '';

    services.postgresql = {
      enable = true;
      package = cfg.postgresql.package;
      ensureDatabases = [ "quark" ];
      ensureUsers = [
        {
          name = "quark";
          ensureDBOwnership = true;
        }
      ];
      settings = {
        fsync = "on";
        synchronous_commit = "on";
        shared_buffers = cfg.postgresql.sharedBuffers;
        work_mem = "4MB";
        maintenance_work_mem = "32MB";
        effective_cache_size = "256MB";
        max_connections = 32;
      };
    };

    services.tailscale = {
      enable = true;
      openFirewall = true;
      disableUpstreamLogging = true;
      extraSetFlags = [ "--operator=quark" ];
    };

    services.udisks2.enable = true;
    # The SanDisk Extreme 55DD can stop responding over UAS, so it uses the slower
    # usb-storage driver (#5954). A kernel parameter, because usb_storage can be built in.
    boot.kernelParams = [ "usb-storage.quirks=0781:55dd:u" ];
    boot.supportedFilesystems = [
      "vfat"
      "exfat"
      "ntfs"
      "ext4"
      "btrfs"
    ];

    security.polkit.enable = true;
    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (subject.user !== "quark") {
          return polkit.Result.NOT_HANDLED;
        }
        if (action.id === "org.freedesktop.hostname1.set-static-hostname") {
          return polkit.Result.YES;
        }
        if (action.id === "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") === "sshd.service") {
          var verb = action.lookup("verb");
          if (verb === "start" || verb === "stop") {
            return polkit.Result.YES;
          }
        }
        if (action.id === "org.freedesktop.udisks2.filesystem-mount" ||
            action.id === "org.freedesktop.udisks2.filesystem-mount-other-seat" ||
            action.id === "org.freedesktop.udisks2.filesystem-unmount-others" ||
            action.id === "org.freedesktop.udisks2.ata-smart-update" ||
            action.id === "org.freedesktop.udisks2.ata-smart-selftest" ||
            action.id === "org.freedesktop.udisks2.nvme-smart-update") {
          return polkit.Result.YES;
        }
        return polkit.Result.NOT_HANDLED;
      });
    '';

    networking.firewall = {
      enable = true;
      # Casting to a TV (#4191, serverutil.DefaultCastPort): the TV fetches photos over TCP, only
      # while something is cast, and answers a search over UDP. The backend runs
      # unprivileged, so it cannot open these itself.
      allowedTCPPorts = [
        cfg.httpsPort
        41910
      ];
      allowedUDPPorts = [
        41910
        # Voice rooms (#5936, serverutil.DefaultVoicePort).
        41911
      ];
      trustedInterfaces = [ "tailscale0" ];
    };

    zramSwap.enable = true;

    systemd.services.quark = {
      description = "Quark personal cloud server";
      wantedBy = [ "multi-user.target" ];
      requires = [ "postgresql.service" ];
      wants = [
        "network-online.target"
        "avahi-daemon.service"
        "udisks2.service"
        "tailscaled.service"
        "tailscaled-set.service"
      ];
      after = [
        "network-online.target"
        "postgresql.service"
        "avahi-daemon.service"
        "udisks2.service"
        "tailscaled.service"
        "tailscaled-set.service"
      ];
      path = [ cfg.postgresql.package ] ++ runtime.tools;
      environment = {
        QUARK_DATABASE_URL = "postgres:///quark?host=/run/postgresql";
        HTTPS_PORT = toString cfg.httpsPort;
        GIN_MODE = "release";
        LD_LIBRARY_PATH = runtime.libraryPath;
      }
      // lib.optionalAttrs (cfg.dataDir != "/var/lib/quark/data") {
        QUARK_DATA_DIR = cfg.dataDir;
      };
      # A disk that is not mounted yet must not look like an empty Quark.
      unitConfig.RequiresMountsFor = [ cfg.dataDir ];
      serviceConfig = {
        User = "quark";
        Group = "quark";
        WorkingDirectory = "/var/lib/quark";
        ExecStart = "${lib.getExe cfg.package} serve";
        Restart = "always";
        RestartSec = "2s";
        AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
        CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
        NoNewPrivileges = true;
        MemoryHigh = "80%";
        MemoryMax = "90%";
      };
    };

    system.forbiddenDependenciesRegexes = lib.mkIf cfg.enforcePatentFreeClosure [
      "ffmpeg"
      "x265"
    ];
  };
}
