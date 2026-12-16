{
  self,
  pkgs,
  quarkPkg,
  quarkDesktopPkg,
}:

pkgs.testers.runNixOSTest {
  name = "quark-desktop";

  nodes.machine =
    { pkgs, ... }:
    {
      imports = [ self.nixosModules.quark-desktop ];

      virtualisation.memorySize = 2048;

      services.quark-appliance.package = quarkPkg;
      services.quark-desktop = {
        enable = true;
        desktopPackage = quarkDesktopPkg;
      };

      environment.systemPackages = [ pkgs.curl ];

      system.stateVersion = "27.05";
    };

  testScript = ''
    import datetime
    import re

    wait_timeout = datetime.timedelta(seconds=60)

    start_all()

    for unit in [
        "postgresql.service",
        "quark.service",
        "greetd.service",
    ]:
        machine.wait_for_unit(unit)

    # Quark Go server serves HTTPS on :443 and reports healthy=true.
    machine.wait_until_succeeds(
        "curl -skf https://127.0.0.1/api/v0/health | grep -q '\"healthy\":true'",
        timeout=wait_timeout,
    )

    # Global PATH resolves quark to quark-desktop, while quark.service runs the Go server.
    root_quark = machine.succeed('readlink -f "$(command -v quark)"').strip()
    assert "quark-desktop" in root_quark, f"Expected quark-desktop on root PATH, got {root_quark}"
    kiosk_quark = machine.succeed("su -l kiosk -c 'readlink -f \"$(command -v quark)\"'").strip()
    assert "quark-desktop" in kiosk_quark, f"Expected quark-desktop on kiosk PATH, got {kiosk_quark}"
    machine.succeed("test -f /run/current-system/sw/share/applications/org.autobutler.quark.desktop")

    quark_exec = machine.succeed("systemctl show -p ExecStart --value quark.service")
    assert "quark-desktop" not in quark_exec, quark_exec
    assert "/bin/quark serve" in quark_exec, quark_exec

    # Browser is disabled by default (#2378 / image size).
    machine.fail("command -v firefox")
    machine.fail("command -v firefox-esr")

    # greetd is configured for kiosk autologin into quark-de.
    greetd_exec = machine.succeed("systemctl show -p ExecStart --value greetd.service")
    config_match = re.search(r"--config\s+([^\s;]+)", greetd_exec)
    assert config_match, f"Could not locate greetd --config in: {greetd_exec}"
    greetd_cfg = machine.succeed(f"cat {config_match.group(1)}")
    assert "[initial_session]" in greetd_cfg, greetd_cfg
    assert 'user = "kiosk"' in greetd_cfg, greetd_cfg
    assert "quark-de" in greetd_cfg, greetd_cfg

    # Kiosk user has hardware access groups required for Sway + PipeWire.
    kiosk_groups = machine.succeed("id -nG kiosk").split()
    for group in ["video", "audio", "input", "render"]:
        assert group in kiosk_groups, f"kiosk missing group {group}: {kiosk_groups}"

    # quark-de --check finds quark and all Sway session tools (and reports firefox missing).
    status, check_output = machine.execute("su -l kiosk -c 'quark-de --check' 2>&1")
    assert status != 0, f"Expected quark-de --check to exit non-zero without firefox:\n{check_output}"
    assert re.search(r"^missing\s+firefox\b", check_output, re.MULTILINE), check_output
    for want in [
        "quark",
        "sway",
        "foot",
        "swayidle",
        "swaylock",
        "mako",
        "wpctl",
        "wl-copy",
        "grim",
        "socat",
        "polkit-agent",
    ]:
        assert re.search(rf"^ok\s+{re.escape(want)}(\s|$)", check_output, re.MULTILINE), (
            f"quark-de --check did not report ok for {want}:\n{check_output}"
        )
  '';
}
