{
  self,
  pkgs,
  quarkPkg,
}:

pkgs.testers.runNixOSTest {
  name = "quark-appliance";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ self.nixosModules.quark-appliance ];

      virtualisation.memorySize = 1024;

      services.quark-appliance = {
        enable = true;
        package = quarkPkg;
      };

      environment.systemPackages = [
        pkgs.curl
        pkgs.util-linux
      ];

      system.stateVersion = "27.05";
    };

  testScript = ''
    import datetime

    wait_timeout = datetime.timedelta(seconds=60)

    start_all()

    for unit in [
        "postgresql.service",
        "avahi-daemon.service",
        "quark-avahi-hostname-sync.path",
        "udisks2.service",
        "tailscaled.service",
        "quark.service",
    ]:
        machine.wait_for_unit(unit)

    machine.wait_until_succeeds(
        "test \"$(systemctl show -p Result --value tailscaled-set.service)\" = success "
        "&& test \"$(systemctl show -p ActiveState --value tailscaled-set.service)\" = inactive",
        timeout=wait_timeout,
    )

    # Quark service serves HTTPS on :443 and reports healthy=true (PostgreSQL reachable).
    machine.wait_until_succeeds(
        "curl -skf https://127.0.0.1/api/v1/health | grep -q '\"healthy\":true'",
        timeout=wait_timeout,
    )

    # os-release names Quark to whatever reads it, and still identifies as nixos (#5142).
    machine.succeed("hostnamectl | grep -q 'Operating System: Quark '")
    machine.succeed("sh -c '. /etc/os-release && test \"$NAME\" = Quark && test \"$ID\" = nixos'")

    # Avahi advertises the _quark._tcp service expected by mobile/desktop discovery.
    machine.succeed("grep -q '<type>_quark._tcp</type>' /etc/avahi/services/quark.service")

    # SSH starts disabled and quark has a login shell in /etc/passwd.
    machine.fail("systemctl is-active --quiet sshd.service")
    machine.succeed("getent passwd quark | grep -vqE ':(/sbin/nologin|/bin/false|.*/nologin)$'")

    # Hostname starts as quark and user quark can rename it via hostname1 D-Bus.
    machine.succeed("test \"$(hostname)\" = quark")
    machine.succeed(
        "runuser -u quark -- busctl call org.freedesktop.hostname1 /org/freedesktop/hostname1 "
        "org.freedesktop.hostname1 SetStaticHostname sb kitchen false"
    )
    machine.wait_until_succeeds("test \"$(hostname)\" = kitchen", timeout=wait_timeout)
    machine.succeed("test \"$(tr -d '\\n' </etc/hostname)\" = kitchen")
    machine.wait_until_succeeds(
        "runuser -u quark -- busctl call org.freedesktop.Avahi / "
        "org.freedesktop.Avahi.Server GetHostName | grep -q kitchen",
        timeout=wait_timeout,
    )

    # User quark can persist ssh-enabled and start sshd via systemd1 D-Bus.
    machine.succeed(
        "runuser -u quark -- sh -c 'touch /var/lib/quark/ssh-enabled && "
        "busctl call org.freedesktop.systemd1 /org/freedesktop/systemd1 "
        "org.freedesktop.systemd1.Manager StartUnit ss sshd.service replace'"
    )
    machine.wait_for_unit("sshd.service")

    # Both hostname and enabled SSH survive reboot.
    machine.shutdown()
    machine.start()
    machine.wait_for_unit("quark.service")
    machine.wait_for_unit("sshd.service")
    machine.wait_until_succeeds("curl -skf https://127.0.0.1/api/v1/health", timeout=wait_timeout)
    machine.succeed("test \"$(hostname)\" = kitchen")
    machine.succeed("test \"$(tr -d '\\n' </etc/hostname)\" = kitchen")

    # User quark can remove ssh-enabled and stop sshd via systemd1 D-Bus.
    machine.succeed(
        "runuser -u quark -- sh -c 'rm -f /var/lib/quark/ssh-enabled && "
        "busctl call org.freedesktop.systemd1 /org/freedesktop/systemd1 "
        "org.freedesktop.systemd1.Manager StopUnit ss sshd.service replace'"
    )
    machine.wait_until_fails("systemctl is-active --quiet sshd.service", timeout=wait_timeout)

    # User quark can query udisks2 over system D-Bus.
    machine.succeed(
        "runuser -u quark -- busctl call org.freedesktop.UDisks2 /org/freedesktop/UDisks2 "
        "org.freedesktop.DBus.ObjectManager GetManagedObjects >/dev/null"
    )

    # User quark can read and mutate tailscaled LocalAPI over tailscaled.sock.
    machine.succeed(
        "runuser -u quark -- curl -sf --unix-socket /run/tailscale/tailscaled.sock "
        "-H 'Sec-Tailscale: localapi' http://local-tailscaled.sock/localapi/v0/status "
        "| grep -q BackendState"
    )
    machine.succeed(
        "runuser -u quark -- curl -sf --unix-socket /run/tailscale/tailscaled.sock "
        "-X PATCH -H 'Sec-Tailscale: localapi' -H 'Content-Type: application/json' "
        "-d '{\"Hostname\":\"kitchen\",\"HostnameSet\":true}' "
        "http://local-tailscaled.sock/localapi/v0/prefs"
    )

    # Required runtime tools exist on quark.service PATH and forbidden codecs are absent.
    unit_env = machine.succeed("systemctl show -p Environment --value quark.service")
    assert "QUARK_DATABASE_URL=postgres:///quark?host=/run/postgresql" in unit_env, unit_env
    unit_path = next(
        (tok[len("PATH="):] for tok in unit_env.split() if tok.startswith("PATH=")),
        "",
    )
    assert unit_path, f"PATH missing in quark.service Environment: {unit_env}"
    for tool in ["pg_dump", "pg_restore", "psql", "restic", "exiftool"]:
        machine.succeed(f"PATH='{unit_path}' command -v {tool}")
    # The quark user runs LiveKit, and it is a version Quark works with (#5936).
    as_quark = f"runuser -u quark -- env PATH='{unit_path}'"
    machine.succeed(f"{as_quark} livekit-server --version")
    doctor = machine.execute(f"{as_quark} ${pkgs.lib.getExe quarkPkg} doctor")[1]
    assert "[OK] Voice rooms" in doctor, doctor
    # quark.service can open libheif by the name it looks for (#4202).
    lib_path = next(
        (tok[len("LD_LIBRARY_PATH="):] for tok in unit_env.split() if tok.startswith("LD_LIBRARY_PATH=")),
        "",
    )
    assert lib_path, f"LD_LIBRARY_PATH missing in quark.service Environment: {unit_env}"
    machine.succeed(f"test -e '{lib_path}/libheif.so'")
    machine.fail("ls /nix/store | grep -E 'ffmpeg|x265'")
  '';
}
