# Evaluates services.quark (nix/modules/service.nix) on a host that already
# runs other things, and checks what it sets, what it leaves alone, and that a
# mistake in its options is reported by name.
{
  self,
  pkgs,
  nixpkgs,
}:

let
  inherit (nixpkgs) lib;

  host =
    modules:
    nixpkgs.lib.nixosSystem {
      inherit (pkgs.stdenv.hostPlatform) system;
      modules = [
        self.nixosModules.quark
        {
          networking.hostName = "homeserver";
          services.openssh.enable = true;
          services.postgresql = {
            enable = true;
            ensureDatabases = [ "wiki" ];
          };
          boot.loader.grub.enable = false;
          fileSystems."/" = {
            device = "/dev/null";
            fsType = "ext4";
          };
          system.stateVersion = "27.05";
        }
      ]
      ++ modules;
    };

  without = (host [ ]).config;
  cfg = (host [ { services.quark.enable = true; } ]).config;
  unit = cfg.systemd.services.quark;

  external =
    (host [
      {
        services.quark = {
          enable = true;
          port = 8090;
          listenAddress = "0.0.0.0";
          castPort = 41920;
          voicePort = 41921;
          voiceAddress = "quark.example.com";
          openFirewall = true;
          trustedProxies = [
            "127.0.0.1"
            "10.0.0.5"
          ];
          database = {
            createLocally = false;
            host = "127.0.0.1";
            port = 5433;
            name = "family_cloud";
            user = "family_cloud";
          };
          environmentFile = "/run/secrets/quark.env";
          dataDir = "/mnt/disk/quark";
        };
      }
    ]).config;
  externalUnit = external.systemd.services.quark;

  direct =
    (host [
      {
        services.quark = {
          enable = true;
          port = 443;
          tls = {
            enable = true;
            certificate = "/var/lib/acme/cloud/fullchain.pem";
            key = "/var/lib/acme/cloud/key.pem";
          };
        };
      }
    ]).config.systemd.services.quark;

  # The messages of the assertions a configuration fails.
  failures =
    quark:
    map (a: a.message) (
      builtins.filter (a: !a.assertion) (host [ { services.quark = quark; } ]).config.assertions
    );
  failsNaming = option: quark: builtins.any (lib.hasInfix option) (failures quark);

  # What a host set for itself, which Quark has no business changing.
  untouched = config: {
    inherit (config.networking) hostName;
    inherit (config.networking.firewall) allowedTCPPorts allowedUDPPorts;
    ssh = config.services.openssh.settings;
    avahi = config.services.avahi.enable;
    tailscale = config.services.tailscale.enable;
    zram = config.zramSwap.enable;
    osRelease = config.environment.etc."os-release".text;
    polkit = config.security.polkit.extraConfig;
    postgresql = config.services.postgresql.package.drvPath;
    postgresqlSettings = config.services.postgresql.settings;
  };
in
assert untouched cfg == untouched without;
assert failures { enable = true; } == [ ];
assert builtins.elem "wiki" cfg.services.postgresql.ensureDatabases;
assert builtins.elem "quark" cfg.services.postgresql.ensureDatabases;
assert
  unit.environment.QUARK_DATABASE_URL
  == "postgres:///quark?host=/run/postgresql&port=5432&user=quark";
assert unit.environment.PORT == "8080";
assert unit.environment.QUARK_LISTEN_ADDRESS == "127.0.0.1";
assert unit.environment.QUARK_CAST_PORT == "41910";
assert unit.environment.QUARK_VOICE_PORT == "41911";
assert !(unit.environment ? QUARK_VOICE_ADDRESS);
assert unit.environment.QUARK_SHARED_HOST == "true";
assert !(unit.environment ? HTTPS_PORT);
assert !(unit.environment ? QUARK_TRUSTED_PROXIES);
assert !(unit.environment ? QUARK_DATA_DIR);
assert unit.serviceConfig.ReadWritePaths == [ ];
assert lib.hasSuffix "/bin/quark serve --insecure" unit.serviceConfig.ExecStart;
assert lib.hasInfix "libheif" unit.environment.LD_LIBRARY_PATH;
assert builtins.elem cfg.services.postgresql.package unit.path;
assert unit.serviceConfig.User == "quark";
assert unit.serviceConfig.ProtectSystem == "strict";
assert unit.serviceConfig.CapabilityBoundingSet == "";
assert unit.serviceConfig.EnvironmentFile == [ ];
assert builtins.elem "postgresql.target" unit.requires;

# Another server, port, database and role, with the password in a file.
assert failures external.services.quark == [ ];
assert
  externalUnit.environment.QUARK_DATABASE_URL
  == "postgres:///family_cloud?host=127.0.0.1&port=5433&user=family_cloud";
assert externalUnit.environment.PORT == "8090";
assert externalUnit.environment.QUARK_LISTEN_ADDRESS == "0.0.0.0";
assert externalUnit.environment.QUARK_CAST_PORT == "41920";
assert externalUnit.environment.QUARK_VOICE_PORT == "41921";
assert externalUnit.environment.QUARK_VOICE_ADDRESS == "quark.example.com";
assert externalUnit.environment.QUARK_TRUSTED_PROXIES == "127.0.0.1,10.0.0.5";
assert externalUnit.serviceConfig.EnvironmentFile == [ "/run/secrets/quark.env" ];
assert externalUnit.requires == [ ];
assert externalUnit.environment.QUARK_DATA_DIR == "/mnt/disk/quark";
assert externalUnit.serviceConfig.ReadWritePaths == [ "/mnt/disk/quark" ];
assert externalUnit.unitConfig.RequiresMountsFor == [ "/mnt/disk/quark" ];
assert builtins.elem "d /mnt/disk/quark 0750 quark quark -" external.systemd.tmpfiles.rules;
assert !(builtins.elem "family_cloud" external.services.postgresql.ensureDatabases);
assert external.services.postgresql.ensureUsers == [ ];
assert builtins.elem 8090 external.networking.firewall.allowedTCPPorts;
# The configured cast port is the one opened, not the default.
assert builtins.elem 41920 external.networking.firewall.allowedTCPPorts;
assert builtins.elem 41920 external.networking.firewall.allowedUDPPorts;
assert !(builtins.elem 41910 external.networking.firewall.allowedTCPPorts);
assert !(builtins.elem 41910 external.networking.firewall.allowedUDPPorts);
# So is the voice port, over UDP only.
assert builtins.elem 41921 external.networking.firewall.allowedUDPPorts;
assert !(builtins.elem 41921 external.networking.firewall.allowedTCPPorts);
assert !(builtins.elem 41911 external.networking.firewall.allowedUDPPorts);

# HTTPS served directly, on a port that needs the capability.
assert direct.environment.HTTPS_PORT == "443";
assert !(direct.environment ? PORT);
assert direct.environment.QUARK_TLS_CERT == "/var/lib/acme/cloud/fullchain.pem";
assert direct.environment.QUARK_TLS_KEY == "/var/lib/acme/cloud/key.pem";
assert lib.hasSuffix "/bin/quark serve" direct.serviceConfig.ExecStart;
assert direct.serviceConfig.AmbientCapabilities == [ "CAP_NET_BIND_SERVICE" ];

# Mistakes are reported at build time, naming the option to change.
assert failsNaming "database.createLocally = false" {
  enable = true;
  database.host = "db.example.org";
};
assert failsNaming "database.createLocally = false" {
  enable = true;
  database.port = 5433;
};
assert failsNaming "database.name (family_cloud) and database.user (quark)" {
  enable = true;
  database.name = "family_cloud";
};
assert failsNaming "tls.key" {
  enable = true;
  tls.enable = true;
  tls.certificate = "/etc/cert.pem";
};
assert failsNaming "tls.enable = true" {
  enable = true;
  tls.certificate = "/etc/cert.pem";
  tls.key = "/etc/key.pem";
};
pkgs.writeText "quark-service-eval-check" (
  builtins.unsafeDiscardStringContext cfg.system.build.toplevel.drvPath + "\n"
)
