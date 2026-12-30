# services.quark: Quark as one more service on a NixOS host that already runs
# other things (#5319). It adds the quark user, a hardened quark.service and,
# unless told otherwise, a database in the host's PostgreSQL. It leaves the
# hostname, SSH, firewall, Avahi and Tailscale alone, and tells Quark to leave
# them out of its settings: a dedicated device uses appliance.nix instead. The two both define quark.service, so a host enables one.
self:
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.quark;
  db = cfg.database;
  postgres = config.services.postgresql;
  runtime = import ./runtime.nix { inherit lib pkgs; };
  # Every part is a query parameter, so a socket directory, a host name and an
  # IPv6 address are all written the same way. Nothing is percent-encoded,
  # because systemd reads a % in a unit as a specifier: the option types only
  # take characters that need no encoding.
  databaseUrl = "postgres:///${db.name}?host=${db.host}&port=${toString db.port}&user=${db.user}";
  defaultDataDir = "/var/lib/quark/data";
  plainName = lib.types.strMatching "[A-Za-z0-9_.-]+";
in
{
  options.services.quark = {
    enable = lib.mkEnableOption "the Quark personal cloud server";

    package = lib.mkOption {
      type = lib.types.package;
      default = self.packages.${pkgs.stdenv.hostPlatform.system}.quark;
      defaultText = lib.literalExpression "the quark package of the flake this module came from";
      description = "The Quark server package to run.";
    };

    port = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "TCP port the web server binds, on {option}`listenAddress`.";
    };

    listenAddress = lib.mkOption {
      type = lib.types.strMatching "[0-9A-Fa-f:.]+";
      default = "127.0.0.1";
      example = "0.0.0.0";
      description = ''
        The one IP address the web server binds (`QUARK_LISTEN_ADDRESS`). The
        default is loopback, where a reverse proxy on this machine reaches it.
        `0.0.0.0` or `::` is every interface, over IPv4 and IPv6. Casting to a
        TV and voice rooms do not follow it: see {option}`castPort` and
        {option}`voicePort`.
      '';
    };

    castPort = lib.mkOption {
      type = lib.types.port;
      default = 41910;
      description = ''
        Port for casting to a TV (`QUARK_CAST_PORT`): the TV fetches photos on
        it over TCP, only while something is cast, and answers a search over
        UDP. It is bound on every interface, because the TV is on the home
        network, and kept to this machine by the host firewall unless
        {option}`openFirewall` is set.
      '';
    };

    voicePort = lib.mkOption {
      type = lib.types.port;
      default = 41911;
      description = ''
        UDP port for the sound of chat's voice rooms (`QUARK_VOICE_PORT`). It
        is bound on every interface once somebody joins a room, and kept to
        this machine by the host firewall unless {option}`openFirewall` is
        set. For people at home, or away through Quark's remote access,
        forward nothing on the router. For people who open this Quark at a
        public web address, this port has to be reachable from the internet
        too: behind a router, forward it and set {option}`voiceAddress`.
      '';
    };

    voiceAddress = lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "[A-Za-z0-9.-]+");
      default = null;
      example = "quark.example.com";
      description = ''
        The public IPv4 address, or a hostname that resolves to it, where
        people outside reach {option}`voicePort` (`QUARK_VOICE_ADDRESS`). Set
        it when this machine is behind a router or NAT that forwards the port.
        Quark offers it to callers beside its home network address. A server
        with the public address on its own interface does not need it.
      '';
    };

    tls = {
      enable = lib.mkEnableOption ''
        serving HTTPS directly on {option}`port`. Off, Quark serves plain
        HTTP for a reverse proxy that terminates TLS
      '';

      certificate = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        example = "/var/lib/acme/cloud.example.org/fullchain.pem";
        description = ''
          PEM certificate to serve, readable by the quark user and reloaded
          when it changes. Unset, Quark generates a self-signed one.
        '';
      };

      key = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        example = "/var/lib/acme/cloud.example.org/key.pem";
        description = "PEM private key for {option}`tls.certificate`.";
      };
    };

    trustedProxies = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      example = [
        "127.0.0.1"
        "10.0.0.5"
      ];
      description = ''
        IP addresses and CIDRs whose `X-Forwarded-For` and `X-Forwarded-Proto`
        headers Quark believes (`QUARK_TRUSTED_PROXIES`). Empty means loopback
        only. A list replaces that default, so keep `127.0.0.1` in it when a
        proxy on this machine still forwards requests.
      '';
    };

    openFirewall = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Open {option}`port`, {option}`castPort` (TCP and UDP) for casting to a
        TV, and {option}`voicePort` (UDP) for voice rooms, in the host firewall. Another machine reaches {option}`port`
        only when {option}`listenAddress` is not loopback.
      '';
    };

    database = {
      createLocally = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Enable the host's {option}`services.postgresql` and create
          {option}`database.name` and its owner there. Other databases and
          the host's choice of PostgreSQL package are left alone.
        '';
      };

      host = lib.mkOption {
        type = lib.types.strMatching "[A-Za-z0-9_./:-]+";
        default = "/run/postgresql";
        example = "db.example.org";
        description = "Directory of the PostgreSQL Unix socket, or a host name or address.";
      };

      port = lib.mkOption {
        type = lib.types.port;
        default = postgres.settings.port;
        defaultText = lib.literalExpression "config.services.postgresql.settings.port";
        description = "Port of the PostgreSQL server.";
      };

      name = lib.mkOption {
        type = plainName;
        default = "quark";
        description = "Database Quark keeps its state in.";
      };

      user = lib.mkOption {
        type = plainName;
        default = "quark";
        description = "PostgreSQL role Quark connects as.";
      };

      package = lib.mkOption {
        type = lib.types.package;
        default = if postgres.enable then postgres.package else pkgs.postgresql;
        defaultText = lib.literalExpression ''
          if config.services.postgresql.enable
          then config.services.postgresql.package
          else pkgs.postgresql
        '';
        description = ''
          Where `pg_dump`, `pg_restore` and `psql` come from for backup and
          restore. It must be at least as new as the server.
        '';
      };
    };

    dataDir = lib.mkOption {
      type = lib.types.strMatching "/[A-Za-z0-9_./-]+";
      default = defaultDataDir;
      example = "/mnt/disk/quark";
      description = ''
        Directory Quark keeps its files, keys and working state in
        (`QUARK_DATA_DIR`), for example on a second disk. It is made if it is
        missing and must be empty or already Quark's. Changing it does not
        move what is in the old one. It cannot be under
        `/home`, `/root` or `/run/user`, which the service cannot see.
      '';
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      example = "/run/secrets/quark.env";
      description = ''
        File of `NAME=value` lines added to the service's environment and
        kept out of the Nix store. Put the database password here as
        `PGPASSWORD`, or a whole `QUARK_DATABASE_URL`, which overrides
        {option}`database` and can carry what its options do not take.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = (cfg.tls.certificate == null) == (cfg.tls.key == null);
        message = "services.quark.tls.certificate and services.quark.tls.key go together: set both or neither.";
      }
      {
        assertion = cfg.tls.enable || cfg.tls.certificate == null;
        message = "services.quark.tls.certificate is set, so set services.quark.tls.enable = true too.";
      }
      {
        assertion = db.createLocally -> lib.hasPrefix "/" db.host && db.port == postgres.settings.port;
        message = ''
          services.quark.database.createLocally creates the database in this host's services.postgresql,
          but database.host (${db.host}) and database.port (${toString db.port}) name another server.
          Set services.quark.database.createLocally = false and create the database there yourself.
        '';
      }
      {
        assertion = db.createLocally -> db.name == db.user;
        message = ''
          services.quark.database.createLocally needs database.name (${db.name}) and database.user (${db.user})
          to be the same, because NixOS only gives a role a database of its own name. Make them match, or set
          services.quark.database.createLocally = false and create the database yourself.
        '';
      }
      {
        assertion = db.createLocally -> lib.versionAtLeast postgres.package.version "14";
        message = "Quark needs PostgreSQL 14 or newer; services.postgresql.package is ${postgres.package.version}.";
      }
    ];

    # Unset, the server keeps its data in /var/lib/quark/data because it runs as
    # a user named quark (pkg/util/storageutil/dir.go).
    users.groups.quark = { };
    users.users.quark = {
      isSystemUser = true;
      group = "quark";
      home = "/var/lib/quark";
    };
    systemd.tmpfiles.rules = lib.optional (
      cfg.dataDir != defaultDataDir
    ) "d ${cfg.dataDir} 0750 quark quark -";

    services.postgresql = lib.mkIf db.createLocally {
      enable = true;
      ensureDatabases = [ db.name ];
      ensureUsers = [
        {
          name = db.user;
          ensureDBOwnership = true;
        }
      ];
    };

    networking.firewall = lib.mkIf cfg.openFirewall {
      allowedTCPPorts = [
        cfg.port
        cfg.castPort
      ];
      allowedUDPPorts = [
        cfg.castPort
        cfg.voicePort
      ];
    };

    systemd.services.quark = {
      description = "Quark personal cloud server";
      wantedBy = [ "multi-user.target" ];
      wants = [ "network-online.target" ];
      requires = lib.optional db.createLocally "postgresql.target";
      after = [ "network-online.target" ] ++ lib.optional db.createLocally "postgresql.target";
      path = [ db.package ] ++ runtime.tools;
      environment = {
        QUARK_DATABASE_URL = databaseUrl;
        QUARK_LISTEN_ADDRESS = cfg.listenAddress;
        QUARK_CAST_PORT = toString cfg.castPort;
        QUARK_VOICE_PORT = toString cfg.voicePort;
        # The machine is not Quark's to manage: no USB drives, SSH, hostname or
        # Bluetooth in its settings (#5458).
        QUARK_SHARED_HOST = "true";
        GIN_MODE = "release";
        LD_LIBRARY_PATH = runtime.libraryPath;
        ${if cfg.tls.enable then "HTTPS_PORT" else "PORT"} = toString cfg.port;
      }
      // lib.optionalAttrs (cfg.trustedProxies != [ ]) {
        QUARK_TRUSTED_PROXIES = lib.concatStringsSep "," cfg.trustedProxies;
      }
      // lib.optionalAttrs (cfg.voiceAddress != null) {
        QUARK_VOICE_ADDRESS = cfg.voiceAddress;
      }
      // lib.optionalAttrs (cfg.tls.certificate != null) {
        QUARK_TLS_CERT = toString cfg.tls.certificate;
        QUARK_TLS_KEY = toString cfg.tls.key;
      }
      // lib.optionalAttrs (cfg.dataDir != defaultDataDir) {
        QUARK_DATA_DIR = cfg.dataDir;
      };
      # A disk that is not mounted yet must not look like an empty Quark.
      unitConfig.RequiresMountsFor = [ cfg.dataDir ];
      serviceConfig = {
        User = "quark";
        Group = "quark";
        StateDirectory = "quark";
        StateDirectoryMode = "0750";
        WorkingDirectory = "/var/lib/quark";
        ExecStart = "${lib.getExe cfg.package} serve" + lib.optionalString (!cfg.tls.enable) " --insecure";
        EnvironmentFile = lib.optional (cfg.environmentFile != null) cfg.environmentFile;
        Restart = "always";
        RestartSec = "2s";
        UMask = "0027";

        # Only /var/lib/quark and dataDir are writable, and nothing of the
        # host's hardware, kernel or other users' files is in reach.
        AmbientCapabilities = lib.optional (cfg.port < 1024) "CAP_NET_BIND_SERVICE";
        CapabilityBoundingSet = if cfg.port < 1024 then [ "CAP_NET_BIND_SERVICE" ] else "";
        NoNewPrivileges = true;
        ProtectSystem = "strict";
        ReadWritePaths = lib.optional (cfg.dataDir != defaultDataDir) cfg.dataDir;
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        ProtectClock = true;
        ProtectControlGroups = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        RestrictAddressFamilies = [
          "AF_UNIX"
          "AF_INET"
          "AF_INET6"
          "AF_NETLINK"
        ];
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        SystemCallArchitectures = "native";
      };
    };
  };
}
