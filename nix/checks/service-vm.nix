# Boots services.quark (nix/modules/service.nix) on two hosts that already run
# other things: one with the defaults behind nginx, and one that points Quark at
# a second PostgreSQL server with a password kept in a file and serves the
# other machines on its network. The first signs in through the proxy, checks
# that the machine's own settings are not offered and, given a web build, loads
# the web app.
{
  self,
  pkgs,
  quarkPkg,
  # internal/server/public of a `make build/frontend/web`, or null: the source
  # build has only the stub, and Flutter does not build inside Nix here.
  webPublic ? null,
}:

let
  secondPort = 5433;
  package = if webPublic == null then quarkPkg else quarkPkg.override { inherit webPublic; };
  common =
    { pkgs, ... }:
    {
      imports = [ self.nixosModules.quark ];
      virtualisation.memorySize = 1024;
      services.quark.package = package;
      # The host's own database, which Quark must leave alone.
      services.postgresql = {
        enable = true;
        ensureDatabases = [ "wiki" ];
      };
      environment.systemPackages = [
        pkgs.curl
        package
      ];
      system.stateVersion = "27.05";
    };
in
pkgs.testers.runNixOSTest {
  name = "quark-service";

  nodes.beside = {
    imports = [ common ];
    services.quark.enable = true;
    services.nginx = {
      enable = true;
      virtualHosts."cloud.test".locations."/" = {
        proxyPass = "http://127.0.0.1:8080";
        proxyWebsockets = true;
      };
      virtualHosts."other.test".locations."/".return = "200 other";
    };
    networking.extraHosts = "127.0.0.1 cloud.test";
  };

  nodes.external =
    { config, pkgs, ... }:
    {
      imports = [ common ];
      services.quark = {
        enable = true;
        port = 8090;
        listenAddress = "0.0.0.0";
        openFirewall = true;
        database = {
          createLocally = false;
          host = "127.0.0.1";
          port = secondPort;
          name = "family_cloud";
          user = "family_cloud";
        };
        environmentFile = "/etc/quark.env";
      };
      # A real host writes this with its secrets tool. Here it only has to stay
      # out of the unit, which is what the test reads.
      environment.etc."quark.env" = {
        text = "PGPASSWORD=cloud-secret\n";
        mode = "0400";
      };
      # A second PostgreSQL server, which takes a password over TCP.
      systemd.services.postgresql-second = {
        wantedBy = [ "multi-user.target" ];
        path = [ config.services.postgresql.package ];
        preStart = ''
          if [ ! -e "$STATE_DIRECTORY/PG_VERSION" ]; then
            initdb -D "$STATE_DIRECTORY" -U postgres --auth=scram-sha-256 \
              --pwfile=${pkgs.writeText "admin-password" "admin-secret"}
          fi
        '';
        script = ''
          exec postgres -D "$STATE_DIRECTORY" -p ${toString secondPort} \
            -c listen_addresses=127.0.0.1 -c unix_socket_directories="$RUNTIME_DIRECTORY"
        '';
        serviceConfig = {
          User = "postgres";
          StateDirectory = "postgresql-second";
          StateDirectoryMode = "0700";
          RuntimeDirectory = "postgresql-second";
        };
      };
    };

  testScript = ''
    import datetime
    import json
    import shlex

    wait_timeout = datetime.timedelta(seconds=120)
    proxy = "http://cloud.test"
    web_app = ${if webPublic == null then "False" else "True"}
    second = "PGPASSWORD=admin-secret psql -h 127.0.0.1 -p ${toString secondPort} -U postgres"

    def listeners(machine, port):
        """The local addresses of the TCP listeners on port."""
        lines = machine.succeed(f"ss --no-header --listening --tcp --numeric 'sport = :{port}'").splitlines()
        return sorted(line.split()[3] for line in lines if line.strip())

    def unit_environment(machine):
        return dict(
            tok.split("=", 1)
            for tok in shlex.split(machine.succeed("systemctl show -p Environment --value quark.service"))
        )

    start_all()

    # The defaults: Quark on 8080 with a database in the host's PostgreSQL,
    # reached through nginx beside another virtual host.
    beside.wait_for_unit("quark.service")
    beside.wait_for_unit("nginx.service")
    beside.wait_until_succeeds(
        "curl -sf -H 'Host: cloud.test' http://127.0.0.1/api/v1/health | grep -q '\"healthy\":true'",
        timeout=wait_timeout,
    )
    beside.succeed("test \"$(curl -sf -H 'Host: other.test' http://127.0.0.1/)\" = other")
    # Loopback and no other address, so only the proxy reaches it.
    bound = listeners(beside, 8080)
    assert bound == ["127.0.0.1:8080"], bound
    databases = beside.succeed("runuser -u postgres -- psql -Atc 'SELECT datname FROM pg_database'").split()
    assert "wiki" in databases and "quark" in databases, databases
    beside.succeed("test -d /var/lib/quark/data")

    # The host stays the host's: its name, and none of what the appliance adds.
    beside.succeed("test \"$(hostname)\" = beside")
    for unit in ["sshd.service", "avahi-daemon.service", "tailscaled.service", "udisks2.service"]:
        beside.fail(f"systemctl cat {unit}")

    # The helpers backup and photos need are where quark.service looks for them.
    env = unit_environment(beside)
    for tool in ["pg_dump", "pg_restore", "psql", "restic", "exiftool"]:
        beside.succeed(f"PATH='{env['PATH']}' command -v {tool}")
    # The quark user runs LiveKit, and it is a version Quark works with (#5936).
    as_quark = f"runuser -u quark -- env PATH='{env['PATH']}'"
    beside.succeed(f"{as_quark} livekit-server --version")
    doctor = beside.execute(f"{as_quark} ${pkgs.lib.getExe package} doctor")[1]
    assert "[OK] Voice rooms" in doctor, doctor
    beside.succeed(f"test -e '{env['LD_LIBRARY_PATH']}/libheif.so'")

    # A restart, as after a rebuild onto a newer release, keeps the data.
    tables = "runuser -u postgres -- psql -At quark -c \"SELECT count(*) FROM pg_tables WHERE schemaname = 'public'\""
    before = int(beside.succeed(tables))
    assert before > 0, before
    beside.succeed("systemctl restart quark.service")
    beside.wait_until_succeeds("curl -sf http://127.0.0.1:8080/api/v1/health", timeout=wait_timeout)
    assert int(beside.succeed(tables)) == before

    # Signing in through the proxy: the first account is the owner, an admin.
    # From here on the server answers only a session, /health included.
    key = beside.succeed(f"quark auth-key --host {proxy} -u owner <<< vm-check-password").strip()
    credentials = shlex.quote(json.dumps({"username": "owner", "authKey": key}))
    post_json = "curl -sf -X POST -H 'Content-Type: application/json'"
    beside.succeed(f"{post_json} -d {credentials} {proxy}/api/v1/auth/setup")
    token = json.loads(beside.succeed(f"{post_json} -d {credentials} {proxy}/api/v1/auth/login"))["token"]
    signed_in = f"-H 'Authorization: Bearer {token}'"

    def api(path):
        return json.loads(beside.succeed(f"curl -sf {signed_in} {proxy}/api/v1{path}"))

    assert api("/auth/status")["isAdmin"] is True

    # The machine's own settings are not Quark's here: each says so, and a
    # change is refused instead of failing halfway.
    for path in ["/ssh/status", "/hostname", "/system/bluetooth"]:
        status = api(path)
        assert status["available"] is False and status["reason"] == "shared_host", (path, status)
    hardware = api("/storage/devices/status")["hardware"]
    assert hardware == {"available": False, "reason": "shared_host"}, hardware
    renamed = beside.succeed(
        f"curl -s -o /dev/null -w '%{{http_code}}' -X PUT {signed_in} -H 'Content-Type: application/json' "
        f"-d '{{\"hostname\":\"renamed\"}}' {proxy}/api/v1/hostname"
    )
    assert renamed == "409", renamed
    beside.succeed("test \"$(hostname)\" = beside")

    # Restart is Quark's own: it exits, systemd starts it again, and the host
    # is not rebooted (#5930).
    restart_status = api("/admin/restart")
    assert restart_status["available"] is True and restart_status["restarts"] == "quark", restart_status
    boot_id = "cat /proc/sys/kernel/random/boot_id"
    before_boot = beside.succeed(boot_id)
    main_pid = "systemctl show -p MainPID --value quark.service"
    before_restart = beside.succeed(main_pid).strip()
    beside.succeed(f"curl -sf -X POST {signed_in} {proxy}/api/v1/admin/restart")
    beside.wait_until_succeeds(
        f"test \"$({main_pid})\" != {before_restart} && curl -sf {signed_in} {proxy}/api/v1/health",
        timeout=wait_timeout,
    )
    assert api("/auth/status")["username"] == "owner"
    assert beside.succeed(boot_id) == before_boot

    # The web app, when the package was built with one: its page, the scripts
    # that start it, and the same page for a route only the app knows.
    if web_app:
        index = beside.succeed(f"curl -sf {proxy}/")
        assert "flutter_bootstrap.js" in index, index
        for asset in ["flutter_bootstrap.js", "main.dart.js", "manifest.json"]:
            size = beside.succeed(f"curl -sf -o /dev/null -w '%{{size_download}}' {proxy}/{asset}")
            assert int(size) > 0, (asset, size)
        assert beside.succeed(f"curl -sf {proxy}/files") == index
    else:
        print("no web build was given (QUARK_WEB_PUBLIC): the web app is not loaded")

    # Another server, port, database and role. Quark keeps restarting until the
    # database exists, as it would while a remote server comes up.
    external.wait_for_unit("postgresql-second.service")
    external.wait_until_succeeds(f"{second} -c 'SELECT 1'", timeout=wait_timeout)
    external.succeed(
        f"{second} -c \"CREATE ROLE family_cloud LOGIN PASSWORD 'cloud-secret'\" "
        "-c 'CREATE DATABASE family_cloud OWNER family_cloud'"
    )
    external.wait_until_succeeds(
        "curl -sf http://127.0.0.1:8090/api/v1/health | grep -q '\"healthy\":true'",
        timeout=wait_timeout,
    )
    count = external.succeed(
        f"{second} -At family_cloud -c \"SELECT count(*) FROM pg_tables WHERE tableowner = 'family_cloud'\""
    )
    assert int(count) > 0, count

    # listenAddress and openFirewall together serve the rest of the network.
    # 0.0.0.0 is every interface, which ss writes as *.
    bound = listeners(external, 8090)
    assert bound == ["*:8090"], bound
    beside.succeed("curl -sf http://external:8090/api/v1/health | grep -q '\"healthy\":true'")

    # The first server is not touched, and nothing listens on the default port.
    databases = external.succeed("runuser -u postgres -- psql -Atc 'SELECT datname FROM pg_database'").split()
    assert "wiki" in databases, databases
    assert "quark" not in databases and "family_cloud" not in databases, databases
    external.fail("curl -sf http://127.0.0.1:8080/api/v1/health")

    # The password is in the file only: not in the unit, so not in the Nix store.
    env = unit_environment(external)
    assert "PGPASSWORD" not in env, env
    external.fail("grep -r cloud-secret /etc/systemd/system/quark.service")

    # The backup tools reach that same server with the password from the file.
    external.succeed(
        "systemd-run --wait --collect --quiet -p User=quark -p EnvironmentFile=/etc/quark.env "
        f"-E PATH='{env['PATH']}' -E QUARK_DATABASE_URL='{env['QUARK_DATABASE_URL']}' "
        "quark bundle export --out /var/lib/quark/bundle.tar"
    )
    external.succeed("test -s /var/lib/quark/bundle.tar")
  '';
}
