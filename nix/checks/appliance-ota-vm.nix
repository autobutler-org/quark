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
            # Far-future calendar keeps Persistent=true from firing during boot before testScript runs.
            schedule = "2099-01-01 00:00:00";
            randomizedDelaySec = "0s";
            autoReboot = false;
            healthTimeoutSeconds = 10;
            rollbackAction = "reboot";
          };
        };

        environment.systemPackages = [
          pkgs.curl
          pkgs.jq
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
              f"'{v2_good}' '{v2_bad}'"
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
      appliance.wait_for_unit("quark-ota-update.timer")
      appliance.wait_until_succeeds(
          "curl -skf https://127.0.0.1/api/v0/health | grep -q '\"healthy\":true'",
          timeout=wait_timeout,
      )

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

      # (b) Signed healthy v2Good closure is pulled, staged, booted, and blessed.
      publish_manifest("v2-good", v2_good, tamper=False)
      appliance.succeed("systemctl start quark-ota-update.service")
      appliance.succeed(f"test \"$(readlink -f /nix/var/nix/profiles/system)\" = '{v2_good}'")
      pending = json.loads(appliance.succeed("cat /var/lib/quark/ota/pending.json"))
      assert pending["previous_toplevel"] == v1, pending
      assert pending["target_toplevel"] == v2_good, pending
      assert pending["target_version"] == "v2-good", pending

      appliance.shutdown()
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
      appliance.succeed("test ! -e /var/lib/quark/ota/pending.json")
      last_good = json.loads(appliance.succeed("cat /var/lib/quark/ota/last-good.json"))
      assert last_good["toplevel"] == v2_good, last_good
      assert last_good["version"] == "v2-good", last_good
      appliance.wait_until_succeeds(
          "curl -skf https://127.0.0.1/api/v0/health | grep -q '\"healthy\":true'",
          timeout=wait_timeout,
      )
      appliance.fail("ls /nix/store | grep -E 'ffmpeg|libheif|libde265'")

      # (c) Signed broken v2Bad closure triggers healthcheck rollback back to v2Good.
      publish_manifest("v2-bad", v2_bad, tamper=False)
      appliance.succeed("systemctl start quark-ota-update.service")
      appliance.succeed(f"test \"$(readlink -f /nix/var/nix/profiles/system)\" = '{v2_bad}'")
      pending = json.loads(appliance.succeed("cat /var/lib/quark/ota/pending.json"))
      assert pending["previous_toplevel"] == v2_good, pending
      assert pending["target_toplevel"] == v2_bad, pending

      appliance.shutdown()
      appliance.start()
      appliance.wait_for_shutdown(timeout=reboot_timeout)

      appliance.start()
      appliance.wait_for_unit("multi-user.target")
      appliance.wait_for_unit("quark.service")
      appliance.succeed(f"test \"$(readlink -f /run/current-system)\" = '{v2_good}'")
      appliance.succeed(f"test \"$(readlink -f /nix/var/nix/profiles/system)\" = '{v2_good}'")
      appliance.succeed("test \"$(tr -d '\\n' </etc/quark-ota-generation)\" = v2-good")
      appliance.succeed(f"test \"$(tr -d '\\n' </var/lib/quark/ota/failed-toplevel)\" = '{v2_bad}'")
      appliance.succeed("test ! -e /var/lib/quark/ota/pending.json")
      appliance.wait_until_succeeds(
          "curl -skf https://127.0.0.1/api/v0/health | grep -q '\"healthy\":true'",
          timeout=wait_timeout,
      )

      # (d) Running quark-ota-update while v2Bad is still advertised skips cleanly (no boot loop).
      appliance.succeed("systemctl start quark-ota-update.service")
      appliance.succeed(f"test \"$(readlink -f /nix/var/nix/profiles/system)\" = '{v2_good}'")
      appliance.succeed("test ! -e /var/lib/quark/ota/pending.json")
    '';
}
