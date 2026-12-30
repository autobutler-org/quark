{
  self,
  pkgs,
  quarkPkg,
}:

let
  # Deterministic test-only Ed25519 key metadata (derived from fixed 0x01 / 0x02 seeds).
  manifestPubHex = "8a88e3dd7409f195fd52db2d3cba5d72ca6709bf1d94121bf3748801b40f6f5c";
  testManifestPubKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIqI4910CfGV/VLbLTy6XXLKZwm/HZQSG/N0iAG0D29c quark-ota-manifest-test";

  cachePubHex = "8139770ea87d175f56a35466c34c7ecccb8d8a91b4ee37a25df60f5b8fc9b394";
  testCachePubKey = "quark-ota-cache-test-1:gTl3Dqh9F19Wo1Rmw0x+zMuNipG07jeiXfYPW4/Js5Q=";
in
pkgs.testers.runNixOSTest {
  name = "quark-appliance-ota";

  nodes = {
    appliance =
      {
        lib,
        pkgs,
        extendModules,
        ...
      }:
      let
        v2Good = extendModules {
          modules = [
            {
              environment.etc."quark-ota-generation".text = lib.mkForce "v2-good\n";

              # On the first boot after the update, the clock jumps an hour while
              # the health check waits, and Quark only answers afterward (#5929).
              systemd.services.clock-jump = {
                wantedBy = [ "multi-user.target" ];
                unitConfig.ConditionPathExists = "/var/lib/quark/ota/pending.json";
                serviceConfig.Type = "oneshot";
                script = ''
                  until [ "$(systemctl show -p ActiveState --value quark-ota-healthcheck.service)" = activating ]; do
                    sleep 0.2
                  done
                  sleep 2
                  date -s "+1 hour"
                  touch /run/clock-jumped
                '';
              };
              systemd.services.quark.serviceConfig.ExecStart = lib.mkForce (
                pkgs.writeShellScript "quark-after-clock-jump" ''
                  if [ -e /var/lib/quark/ota/pending.json ]; then
                    until [ -e /run/clock-jumped ]; do
                      sleep 0.2
                    done
                    sleep 3
                  fi
                  exec ${lib.getExe quarkPkg} serve
                ''
              );
            }
          ];
        };

        v2Bad = extendModules {
          modules = [
            {
              environment.etc."quark-ota-generation".text = lib.mkForce "v2-bad\n";
              systemd.services.quark.serviceConfig.ExecStart = lib.mkForce "${pkgs.coreutils}/bin/false";
            }
          ];
        };
      in
      {
        imports = [ self.nixosModules.quark-appliance ];

        virtualisation.useBootLoader = true;
        virtualisation.useEFIBoot = true;
        virtualisation.memorySize = 1536;
        virtualisation.diskSize = 4096;
        virtualisation.fileSystems."/".autoResize = true;

        boot.growPartition = true;
        boot.loader.systemd-boot.enable = true;
        boot.loader.efi.canTouchEfiVariables = true;
        boot.loader.timeout = 1;
        system.switch.enable = true;

        nix.enable = true;
        nix.settings.substituters = lib.mkForce [ ];

        environment.etc."machine-id".text = "1234567890abcdef1234567890abcdef\n";
        environment.etc."quark-ota-generation".text = lib.mkDefault "v1\n";

        services.quark-appliance = {
          enable = true;
          package = quarkPkg;
          ota = {
            enable = true;
            board = "test";
            channelBaseUrl = "http://cache:8080";
            manifestPublicKey = testManifestPubKey;
            trustedPublicKeys = [ testCachePubKey ];
            autoReboot = false;
            healthTimeoutSeconds = 30;
            rollbackAction = "reboot";
          };
        };

        environment.systemPackages = [
          pkgs.curl
          pkgs.jq
          pkgs.util-linux
        ];

        system.build = {
          otaV2Good = v2Good.config.system.build.toplevel;
          otaV2Bad = v2Bad.config.system.build.toplevel;
        };

        system.stateVersion = "27.05";
      };

    cache =
      {
        lib,
        pkgs,
        nodes,
        ...
      }:
      {
        virtualisation.memorySize = 1024;
        virtualisation.diskSize = 6144;

        nix.enable = true;
        nix.settings.experimental-features = [ "nix-command" ];
        nix.settings.substituters = lib.mkForce [ ];
        virtualisation.additionalPaths = [
          nodes.appliance.system.build.toplevel
          nodes.appliance.system.build.otaV2Good
          nodes.appliance.system.build.otaV2Bad
        ];

        services.nginx = {
          enable = true;
          virtualHosts.cache = {
            listen = [
              {
                addr = "0.0.0.0";
                port = 8080;
              }
            ];
            root = "/var/lib/ota-cache";
          };
        };

        networking.firewall.allowedTCPPorts = [ 8080 ];

        environment.systemPackages = [
          pkgs.jq
          pkgs.openssh
          pkgs.python3
        ];

        system.stateVersion = "27.05";
      };
  };

  testScript =
    { nodes, ... }:
    let
      v1 = "${nodes.appliance.system.build.toplevel}";
      v2Good = "${nodes.appliance.system.build.otaV2Good}";
      v2Bad = "${nodes.appliance.system.build.otaV2Bad}";
    in
    ''
      import base64
      import datetime
      import json
      import re

      wait_timeout = datetime.timedelta(seconds=60)
      reboot_timeout = datetime.timedelta(seconds=240)

      v1 = "${v1}"
      v2_good = "${v2Good}"
      v2_bad = "${v2Bad}"

      def init_cache():
          cache.succeed("mkdir -p /run/ota-keys /var/lib/ota-cache/boards/test /var/lib/ota-cache/cache")
          cache.succeed("""python3 - <<'PY'
      import base64, os, struct

      def encode_str(b: bytes) -> bytes:
          return struct.pack(">I", len(b)) + b

      manifest_seed = bytes([1]) * 32
      manifest_pub = bytes.fromhex("${manifestPubHex}")
      pub_blob = encode_str(b"ssh-ed25519") + encode_str(manifest_pub)
      priv = struct.pack(">II", 0x12345678, 0x12345678)
      priv += encode_str(b"ssh-ed25519") + encode_str(manifest_pub) + encode_str(manifest_seed + manifest_pub) + encode_str(b"quark-ota-manifest-test")
      pad_len = (-len(priv)) % 8
      priv += bytes(range(1, pad_len + 1))
      body = (
          b"openssh-key-v1\\x00"
          + encode_str(b"none")
          + encode_str(b"none")
          + encode_str(b"")
          + struct.pack(">I", 1)
          + encode_str(pub_blob)
          + encode_str(priv)
      )
      b64 = base64.b64encode(body).decode()
      lines = [b64[i:i+70] for i in range(0, len(b64), 70)]
      dash = "-" * 5
      header_tag = "OPENSSH " + "PRIVATE KEY"
      pem = f"{dash}BEGIN {header_tag}{dash}\\n" + "\\n".join(lines) + f"\\n{dash}END {header_tag}{dash}\\n"
      with open("/run/ota-keys/manifest_ed25519", "w") as f:
          f.write(pem)
      os.chmod("/run/ota-keys/manifest_ed25519", 0o600)

      cache_seed = bytes([2]) * 32
      cache_pub = bytes.fromhex("${cachePubHex}")
      with open("/run/ota-keys/nix-cache.sec", "w") as f:
          f.write("quark-ota-cache-test-1:" + base64.b64encode(cache_seed + cache_pub).decode() + "\\n")
      os.chmod("/run/ota-keys/nix-cache.sec", 0o600)
      PY""")
          cache.succeed(
              f"nix --extra-experimental-features nix-command copy "
              f"--to 'file:///var/lib/ota-cache/cache?compression=none&secret-key=/run/ota-keys/nix-cache.sec' "
              f"'{v1}' '{v2_good}' '{v2_bad}'"
          )
          cache.succeed("grep -q 'Sig: quark-ota-cache-test-1:' /var/lib/ota-cache/cache/*.narinfo")
          cache.succeed("chmod -R a+rX /var/lib/ota-cache")

      def publish_manifest(version: str, toplevel: str, tamper: bool = False):
          manifest = json.dumps({"version": version, "toplevel": toplevel})
          cache.succeed(
              f"cat <<'EOF' > /var/lib/ota-cache/boards/test/latest.json\n{manifest}\nEOF"
          )
          cache.succeed(
              "rm -f /var/lib/ota-cache/boards/test/latest.json.sig && "
              "ssh-keygen -Y sign -f /run/ota-keys/manifest_ed25519 -n quark-ota "
              "/var/lib/ota-cache/boards/test/latest.json"
          )
          if tamper:
              cache.succeed("""python3 - <<'PY'
      path = "/var/lib/ota-cache/boards/test/latest.json.sig"
      lines = open(path).read().splitlines()
      assert len(lines) >= 4, lines
      mid = len(lines) // 2
      ch = "B" if lines[mid][0] != "B" else "A"
      lines[mid] = ch + lines[mid][1:]
      open(path, "w").write("\\n".join(lines) + "\\n")
      PY""")
          cache.succeed("chmod -R a+rX /var/lib/ota-cache/boards")

      start_all()

      cache.wait_for_unit("multi-user.target")
      cache.wait_for_unit("nginx.service")
      cache.wait_for_open_port(8080)

      appliance.wait_for_unit("multi-user.target")
      appliance.wait_for_unit("quark.service")
      appliance.fail("systemctl is-active --quiet quark-ota-update.timer")
      appliance.wait_until_succeeds(
          "curl -skf https://127.0.0.1/api/v1/health | grep -q '\"healthy\":true'",
          timeout=wait_timeout,
      )

      # Unprivileged quark can read /var/lib/quark/ota but never write or forge state files.
      appliance.succeed("test \"$(stat -c '%U:%G:%a' /var/lib/quark/ota)\" = 'root:quark:750'")
      appliance.fail("runuser -u quark -- sh -c 'touch /var/lib/quark/ota/forged'")

      # Create an admin account and verify the updates status & settings API.
      auth_key = base64.b64encode(bytes([1]) * 32).decode()
      setup_out = appliance.succeed(
          "curl -skf -X POST -H 'Content-Type: application/json' "
          f"-d '{{\"username\":\"admin\",\"authKey\":\"{auth_key}\"}}' "
          "https://127.0.0.1/api/v1/auth/setup"
      )
      admin_token = json.loads(setup_out)["token"]
      assert admin_token, setup_out

      def api_json(method: str, path: str, body=None):
          cmd = f"curl -skf -X {method} -H 'Authorization: Bearer {admin_token}'"
          if body is not None:
              payload = json.dumps(body)
              cmd += f" -H 'Content-Type: application/json' -d '{payload}'"
          cmd += f" https://127.0.0.1{path}"
          return json.loads(appliance.succeed(cmd))

      initial_status = api_json("GET", "/api/v1/updates/status")
      assert initial_status["available"] is True, initial_status
      assert initial_status["enabled"] is False, initial_status
      assert initial_status["quietHour"] == 3, initial_status
      assert initial_status["state"] == "idle", initial_status

      # Half a day away, so the schedule restarts the device only where (c) moves the clock to it.
      chosen_hour = (int(appliance.succeed("date -u +%H")) + 12) % 24
      updated_status = api_json(
          "PUT", "/api/v1/updates/settings", {"enabled": True, "quietHour": chosen_hour, "timeZone": "Etc/UTC"}
      )
      assert updated_status["enabled"] is True, updated_status
      assert updated_status["quietHour"] == chosen_hour, updated_status
      assert updated_status["timeZone"] == "Etc/UTC", updated_status

      # Initial state: running v1, target closures not pre-populated, no --no-check-sigs.
      appliance.succeed(f"test \"$(readlink -f /run/current-system)\" = '{v1}'")
      appliance.succeed(f"test ! -e '{v2_good}' && test ! -e '{v2_bad}'")
      appliance.succeed("test ! -e /var/lib/quark/ota/pending.json")
      unit_text = appliance.succeed("systemctl cat quark-ota-update.service")
      match = re.search(r"^ExecStart=(/\S+)", unit_text, re.MULTILINE)
      assert match, f"Missing ExecStart in unit: {unit_text}"
      appliance.fail(f"grep -q -- '--no-check-sigs' '{match.group(1)}'")

      init_cache()

      # (a) Tampered manifest signature is rejected without modifying system profile or store.
      publish_manifest("v2-good", v2_good, tamper=True)
      appliance.fail("systemctl start quark-ota-update.service")
      appliance.succeed(f"test \"$(readlink -f /nix/var/nix/profiles/system)\" = '{v1}'")
      appliance.succeed("test ! -e /var/lib/quark/ota/pending.json")
      appliance.succeed(f"test ! -e '{v2_good}'")

      # (b) Signed healthy v2Good closure is pulled, staged via Quark's unprivileged D-Bus/polkit API, booted, and blessed.
      publish_manifest("v2-good", v2_good, tamper=False)
      check_resp = api_json("POST", "/api/v1/updates/check")
      check_job_id = check_resp["jobId"]
      assert check_job_id > 0, check_resp
      appliance.wait_until_succeeds(
          f"curl -skf -H 'Authorization: Bearer {admin_token}' "
          f"https://127.0.0.1/api/v1/jobs/{check_job_id} | grep -q '\"status\":\"completed\"'",
          timeout=wait_timeout,
      )
      appliance.succeed(f"test \"$(readlink -f /nix/var/nix/profiles/system)\" = '{v2_good}'")
      pending = json.loads(appliance.succeed("runuser -u quark -- cat /var/lib/quark/ota/pending.json"))
      assert pending["previous_toplevel"] == v1, pending
      assert pending["target_toplevel"] == v2_good, pending
      assert pending["target_version"] == "v2-good", pending
      staged_status = api_json("GET", "/api/v1/updates/status")
      assert staged_status["state"] == "staged", staged_status
      assert staged_status["stagedVersion"] == "v2-good", staged_status

      # The quark user may reboot to finish the update, but not power off, and
      # restarting quark.service alone leaves the old generation running (#5276).
      # An admin restart reboots the device here, so it finishes the update (#5930).
      appliance.succeed("systemctl restart quark.service")
      appliance.wait_until_succeeds(
          f"curl -skf -H 'Authorization: Bearer {admin_token}' "
          "https://127.0.0.1/api/v1/health | grep -q '\"healthy\":true'",
          timeout=wait_timeout,
      )
      appliance.succeed(f"test \"$(readlink -f /run/current-system)\" = '{v1}'")
      appliance.fail(
          "runuser -u quark -- busctl call org.freedesktop.login1 /org/freedesktop/login1 "
          "org.freedesktop.login1.Manager PowerOff b false"
      )
      restart_status = api_json("GET", "/api/v1/admin/restart")
      assert restart_status["available"] is True, restart_status
      assert restart_status["restarts"] == "device", restart_status
      appliance.succeed(
          f"curl -skf -X POST -H 'Authorization: Bearer {admin_token}' "
          "https://127.0.0.1/api/v1/admin/restart"
      )
      appliance.wait_for_shutdown(timeout=reboot_timeout)
      appliance.start()
      appliance.wait_for_unit("multi-user.target")
      appliance.wait_for_unit("quark.service")
      appliance.wait_until_succeeds(
          "test \"$(systemctl show -p Result --value quark-ota-healthcheck.service)\" = success "
          "&& test \"$(systemctl show -p ActiveState --value quark-ota-healthcheck.service)\" = inactive",
          timeout=wait_timeout,
      )
      appliance.succeed(f"test \"$(readlink -f /run/current-system)\" = '{v2_good}'")
      appliance.succeed("test \"$(tr -d '\\n' </etc/quark-ota-generation)\" = v2-good")
      appliance.succeed("test -e /run/clock-jumped")
      appliance.succeed("test ! -e /var/lib/quark/ota/pending.json")
      last_good = json.loads(appliance.succeed("runuser -u quark -- cat /var/lib/quark/ota/last-good.json"))
      assert last_good["toplevel"] == v2_good, last_good
      assert last_good["version"] == "v2-good", last_good
      appliance.wait_until_succeeds(
          f"curl -skf -H 'Authorization: Bearer {admin_token}' "
          "https://127.0.0.1/api/v1/health | grep -q '\"healthy\":true'",
          timeout=wait_timeout,
      )
      post_boot_status = api_json("GET", "/api/v1/updates/status")
      assert post_boot_status["state"] == "up_to_date", post_boot_status
      assert post_boot_status["lastGoodVersion"] == "v2-good", post_boot_status
      assert post_boot_status["enabled"] is True, post_boot_status
      assert post_boot_status["quietHour"] == chosen_hour, post_boot_status
      appliance.fail("ls /nix/store | grep -E 'ffmpeg|x265'")

      # (c) At the chosen hour the device downloads v3 (v1's closure under a new version) and
      # restarts into it by itself. No request asks for either (#5931).
      publish_manifest("v3", v1, tamper=False)
      appliance.succeed(f"date -u -s \"$(date -u -d tomorrow +%F) {chosen_hour:02d}:02:00\"")
      # The scheduler looks every 30 seconds, and waits out any nightly job the jump makes due.
      appliance.wait_for_shutdown(timeout=datetime.timedelta(seconds=600))
      appliance.start()
      appliance.wait_for_unit("multi-user.target")
      appliance.wait_for_unit("quark.service")
      appliance.wait_until_succeeds("test ! -e /var/lib/quark/ota/pending.json", timeout=wait_timeout)
      appliance.succeed(f"test \"$(readlink -f /run/current-system)\" = '{v1}'")
      last_good = json.loads(appliance.succeed("runuser -u quark -- cat /var/lib/quark/ota/last-good.json"))
      assert last_good["version"] == "v3", last_good
      appliance.wait_until_succeeds(
          f"curl -skf -H 'Authorization: Bearer {admin_token}' "
          "https://127.0.0.1/api/v1/health | grep -q '\"healthy\":true'",
          timeout=wait_timeout,
      )
      scheduled_status = api_json("GET", "/api/v1/updates/status")
      assert scheduled_status["state"] == "up_to_date", scheduled_status
      assert scheduled_status["lastGoodVersion"] == "v3", scheduled_status

      # (d) Signed broken v2Bad closure triggers healthcheck rollback back to v3.
      publish_manifest("v2-bad", v2_bad, tamper=False)
      appliance.succeed("systemctl start quark-ota-update.service")
      appliance.succeed(f"test \"$(readlink -f /nix/var/nix/profiles/system)\" = '{v2_bad}'")
      pending = json.loads(appliance.succeed("cat /var/lib/quark/ota/pending.json"))
      assert pending["previous_toplevel"] == v1, pending
      assert pending["target_toplevel"] == v2_bad, pending

      appliance.shutdown()
      appliance.start()
      appliance.wait_for_shutdown(timeout=reboot_timeout)

      appliance.start()
      appliance.wait_for_unit("multi-user.target")
      appliance.wait_for_unit("quark.service")
      appliance.succeed(f"test \"$(readlink -f /run/current-system)\" = '{v1}'")
      appliance.succeed(f"test \"$(readlink -f /nix/var/nix/profiles/system)\" = '{v1}'")
      appliance.succeed("test \"$(tr -d '\\n' </etc/quark-ota-generation)\" = v1")
      appliance.succeed(f"test \"$(runuser -u quark -- cat /var/lib/quark/ota/failed-toplevel | tr -d '\\n')\" = '{v2_bad}'")
      appliance.succeed("test ! -e /var/lib/quark/ota/pending.json")
      appliance.wait_until_succeeds(
          f"curl -skf -H 'Authorization: Bearer {admin_token}' "
          "https://127.0.0.1/api/v1/health | grep -q '\"healthy\":true'",
          timeout=wait_timeout,
      )
      rolled_back_status = api_json("GET", "/api/v1/updates/status")
      assert rolled_back_status["rolledBack"] is True, rolled_back_status
      assert rolled_back_status["state"] == "rolled_back", rolled_back_status

      # (e) Running quark-ota-update while v2Bad is still advertised skips cleanly (no boot loop).
      appliance.succeed("systemctl start quark-ota-update.service")
      appliance.succeed(f"test \"$(readlink -f /nix/var/nix/profiles/system)\" = '{v1}'")
      appliance.succeed("test ! -e /var/lib/quark/ota/pending.json")
    '';
}
