# Atomic signed NixOS OTA updates with post-boot health verification and
# automatic rollback for Quark appliances.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  cfg = config.services.quark-appliance;
  otaCfg = cfg.ota;

  stateDir = "/var/lib/quark/ota";

  updateScript = pkgs.writeShellScript "quark-ota-update" ''
    set -euo pipefail
    umask 0027
    export HOME="''${HOME:-/root}"

    state_dir=${lib.escapeShellArg stateDir}
    install -d -m 0750 -o root -g quark "$state_dir"

    workdir="$(mktemp -d)"
    trap 'rm -rf "$workdir"' EXIT

    curl -fsSL ${lib.escapeShellArg otaCfg.manifestUrl} -o "$workdir/latest.json"
    curl -fsSL ${lib.escapeShellArg "${otaCfg.manifestUrl}.sig"} -o "$workdir/latest.json.sig"

    allowed_signers="$workdir/allowed_signers"
    printf 'quark-release %s\n' ${lib.escapeShellArg otaCfg.manifestPublicKey} > "$allowed_signers"

    ssh-keygen -Y verify \
      -f "$allowed_signers" \
      -I quark-release \
      -n quark-ota \
      -s "$workdir/latest.json.sig" \
      < "$workdir/latest.json"

    version="$(jq -er '.version | strings' "$workdir/latest.json")"
    toplevel="$(jq -er '.toplevel | strings' "$workdir/latest.json")"

    if [ -z "$version" ]; then
      echo "OTA manifest missing non-empty version" >&2
      exit 1
    fi

    if ! printf '%s\n' "$toplevel" | grep -Eq '^/nix/store/[a-z0-9]{32}-nixos-system-[A-Za-z0-9+._?=-]+$'; then
      echo "OTA manifest toplevel path is invalid: $toplevel" >&2
      exit 1
    fi

    current="$(readlink -f /run/current-system)"
    if [ "$toplevel" = "$current" ]; then
      echo "Already running target toplevel $toplevel ($version); skipping."
      exit 0
    fi

    if [ -f "$state_dir/failed-toplevel" ] && [ "$(tr -d '\n' < "$state_dir/failed-toplevel")" = "$toplevel" ]; then
      echo "Skipping previously failed toplevel $toplevel ($version) to prevent a boot loop."
      exit 0
    fi

    nix --extra-experimental-features nix-command copy \
      --from ${lib.escapeShellArg otaCfg.cacheUrl} \
      "$toplevel"

    pending_tmp="$(mktemp "$state_dir/.pending.json.XXXXXX")"
    jq -n \
      --arg previous_toplevel "$current" \
      --arg target_toplevel "$toplevel" \
      --arg target_version "$version" \
      '{
        previous_toplevel: $previous_toplevel,
        target_toplevel: $target_toplevel,
        target_version: $target_version
      }' > "$pending_tmp"
    chmod 0640 "$pending_tmp"
    chown root:quark "$pending_tmp"
    sync
    mv -f "$pending_tmp" "$state_dir/pending.json"
    sync

    if ! nix-env -p /nix/var/nix/profiles/system --set "$toplevel"; then
      rm -f "$state_dir/pending.json"
      exit 1
    fi

    if ! "$toplevel/bin/switch-to-configuration" boot; then
      nix-env -p /nix/var/nix/profiles/system --set "$current" || true
      rm -f "$state_dir/pending.json"
      exit 1
    fi
    sync

    ${lib.optionalString otaCfg.autoReboot ''
      systemctl --no-block reboot
    ''}
  '';

  healthcheckScript = pkgs.writeShellScript "quark-ota-healthcheck" ''
    set -euo pipefail
    umask 0027
    export HOME="''${HOME:-/root}"

    state_dir=${lib.escapeShellArg stateDir}
    if [ ! -f "$state_dir/pending.json" ]; then
      exit 0
    fi

    previous_toplevel="$(jq -er '.previous_toplevel | strings' "$state_dir/pending.json")"
    target_toplevel="$(jq -er '.target_toplevel | strings' "$state_dir/pending.json")"
    target_version="$(jq -er '.target_version | strings' "$state_dir/pending.json")"
    current="$(readlink -f /run/current-system)"

    record_failed() {
      install -d -m 0750 -o root -g quark "$state_dir"
      failed_tmp="$(mktemp "$state_dir/.failed-toplevel.XXXXXX")"
      printf '%s\n' "$target_toplevel" > "$failed_tmp"
      chmod 0640 "$failed_tmp"
      chown root:quark "$failed_tmp"
      sync
      mv -f "$failed_tmp" "$state_dir/failed-toplevel"
      sync
    }

    if [ "$current" != "$target_toplevel" ]; then
      echo "Current system ($current) does not match pending target ($target_toplevel); recording failed toplevel."
      record_failed
      rm -f "$state_dir/pending.json"
      sync
      exit 0
    fi

    healthy=0
    # Uptime, not the wall clock: a board without a clock battery jumps forward
    # when it first reaches a time server (#5929).
    deadline=$(( $(cut -d. -f1 /proc/uptime) + ${toString otaCfg.healthTimeoutSeconds} ))
    while true; do
      if systemctl is-active --quiet quark.service; then
        # /api/v1/auth/status is auth-exempt and queries PostgreSQL, so it
        # verifies both HTTPS serving and database health on configured devices.
        status_json="$(curl -skf --max-time 5 "https://127.0.0.1:${toString cfg.httpsPort}/api/v1/auth/status" || true)"
        if printf '%s' "$status_json" | grep -q '"setup":'; then
          healthy=1
          break
        fi
      fi
      if [ "$(cut -d. -f1 /proc/uptime)" -ge "$deadline" ]; then
        break
      fi
      sleep 1
    done

    if [ "$healthy" -eq 1 ]; then
      last_good_tmp="$(mktemp "$state_dir/.last-good.json.XXXXXX")"
      verified_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
      jq -n \
        --arg toplevel "$target_toplevel" \
        --arg version "$target_version" \
        --arg verified_at "$verified_at" \
        '{
          toplevel: $toplevel,
          version: $version,
          verified_at: $verified_at
        }' > "$last_good_tmp"
      chmod 0640 "$last_good_tmp"
      chown root:quark "$last_good_tmp"
      sync
      mv -f "$last_good_tmp" "$state_dir/last-good.json"
      rm -f "$state_dir/pending.json"
      sync
      echo "Verified healthy OTA generation $target_version ($target_toplevel)."
      exit 0
    fi

    echo "Health check timed out after ${toString otaCfg.healthTimeoutSeconds}s for $target_version ($target_toplevel); rolling back to $previous_toplevel." >&2
    record_failed
    rm -f "$state_dir/pending.json"
    nix-env -p /nix/var/nix/profiles/system --set "$previous_toplevel"
    "$previous_toplevel/bin/switch-to-configuration" boot
    sync

    ${
      if otaCfg.rollbackAction == "reboot" then
        ''
          systemctl --no-block reboot
        ''
      else
        ''
          "$previous_toplevel/bin/switch-to-configuration" switch
        ''
    }
  '';
in
{
  options.services.quark-appliance.ota = {
    enable = lib.mkEnableOption "atomic signed NixOS OTA closure updates for the Quark appliance";

    board = lib.mkOption {
      type = lib.types.str;
      default = "generic";
      description = "Board identifier used to resolve the OTA manifest path under channelBaseUrl.";
    };

    channelBaseUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://quark.releases.autobutler.org/nixos";
      description = "Base HTTPS URL hosting signed NixOS binary caches and board manifests.";
    };

    manifestUrl = lib.mkOption {
      type = lib.types.str;
      default = "${otaCfg.channelBaseUrl}/boards/${otaCfg.board}/latest.json";
      defaultText = lib.literalExpression ''
        "''${config.services.quark-appliance.ota.channelBaseUrl}/boards/''${config.services.quark-appliance.ota.board}/latest.json"
      '';
      description = "Full URL to the signed latest.json board manifest.";
    };

    cacheUrl = lib.mkOption {
      type = lib.types.str;
      default = "${otaCfg.channelBaseUrl}/cache";
      defaultText = lib.literalExpression ''
        "''${config.services.quark-appliance.ota.channelBaseUrl}/cache"
      '';
      description = "URL of the signed Nix binary cache storing pre-built system closures.";
    };

    manifestPublicKey = lib.mkOption {
      type = lib.types.str;
      default = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBT7WcMYeVw/oyDI3BLlRGdr4sNF75tBo7YPN47qfWH5 quark-ota-manifest";
      description = "Single-line SSH Ed25519 public key used with ssh-keygen -Y verify for latest.json.sig.";
    };

    trustedPublicKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "quark-ota-cache-1:V7elGghoF06q6QJLvLIMBqEt8xkbe/YxLWhexbQh+Kk=" ];
      description = "Nix binary cache public keys trusted when pulling signed OTA store closures.";
    };

    schedule = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional static systemd OnCalendar schedule expression for periodic OTA update checks; null lets quark.service schedule updates from the admin setting and quiet hour.";
    };

    randomizedDelaySec = lib.mkOption {
      type = lib.types.str;
      default = "1h";
      description = "Randomized delay window applied to the OTA update timer.";
    };

    autoReboot = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether quark-ota-update automatically reboots immediately after staging a new boot generation.";
    };

    healthTimeoutSeconds = lib.mkOption {
      type = lib.types.int;
      default = 120;
      description = "Seconds after boot to wait for quark.service and /api/v1/auth/status before rolling back.";
    };

    rollbackAction = lib.mkOption {
      type = lib.types.enum [
        "reboot"
        "switch"
      ];
      default = "reboot";
      description = "Action taken after restoring the previous system profile when post-OTA health checks fail.";
    };
  };

  config = lib.mkIf otaCfg.enable {
    assertions = [
      {
        assertion = cfg.enable;
        message = "services.quark-appliance.ota.enable requires services.quark-appliance.enable = true.";
      }
      {
        assertion = otaCfg.manifestPublicKey != "";
        message = "services.quark-appliance.ota.manifestPublicKey must be set when OTA updates are enabled.";
      }
      {
        assertion = !(lib.hasInfix "\n" otaCfg.manifestPublicKey);
        message = "services.quark-appliance.ota.manifestPublicKey must be a single-line SSH public key.";
      }
      {
        assertion = otaCfg.trustedPublicKeys != [ ];
        message = "services.quark-appliance.ota.trustedPublicKeys must contain at least one Nix binary cache public key when OTA updates are enabled.";
      }
      {
        assertion = otaCfg.healthTimeoutSeconds > 0;
        message = "services.quark-appliance.ota.healthTimeoutSeconds must be positive.";
      }
    ];

    nix.settings = {
      trusted-public-keys = otaCfg.trustedPublicKeys;
      experimental-features = [ "nix-command" ];
      require-sigs = true;
    };

    systemd.tmpfiles.rules = [
      "d ${stateDir} 0750 root quark -"
    ];

    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (subject.user !== "quark") {
          return polkit.Result.NOT_HANDLED;
        }
        if (action.id === "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") === "quark-ota-update.service") {
          var verb = action.lookup("verb");
          if (verb === "start" || verb === "stop") {
            return polkit.Result.YES;
          }
        }
        // Finishing a staged update takes a reboot (#5276). An SSH or desktop
        // login makes logind ask for reboot-multiple-sessions instead. Power
        // off and reboot-ignore-inhibit stay refused.
        if (action.id === "org.freedesktop.login1.reboot" ||
            action.id === "org.freedesktop.login1.reboot-multiple-sessions") {
          return polkit.Result.YES;
        }
        return polkit.Result.NOT_HANDLED;
      });
    '';

    systemd.services.quark-ota-update = {
      description = "Fetch, verify, and stage signed Quark appliance OTA update";
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [
        config.nix.package
        config.systemd.package
        pkgs.coreutils
        pkgs.curl
        pkgs.gnugrep
        pkgs.jq
        pkgs.openssh
      ];
      serviceConfig = {
        Type = "oneshot";
        ExecStart = updateScript;
      };
    };

    systemd.timers.quark-ota-update = lib.mkIf (otaCfg.schedule != null) {
      description = "Schedule periodic Quark appliance OTA update checks";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = otaCfg.schedule;
        RandomizedDelaySec = otaCfg.randomizedDelaySec;
        Persistent = true;
        Unit = "quark-ota-update.service";
      };
    };

    systemd.services.quark-ota-healthcheck = {
      description = "Verify Quark appliance health after OTA update and roll back on failure";
      wantedBy = [ "multi-user.target" ];
      after = [ "quark.service" ];
      wants = [ "quark.service" ];
      path = [
        config.nix.package
        config.systemd.package
        pkgs.coreutils
        pkgs.curl
        pkgs.gnugrep
        pkgs.jq
      ];
      serviceConfig = {
        Type = "oneshot";
        TimeoutStartSec = "${toString (otaCfg.healthTimeoutSeconds + 300)}s";
        ExecStart = healthcheckScript;
      };
    };
  };
}
