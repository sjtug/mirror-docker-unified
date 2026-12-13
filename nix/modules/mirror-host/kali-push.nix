# Declarative zero-filesystem-write SSH push-mirror trigger for Kali Linux.
#
# Kali's official push master (`archive.kali.org`) connects via SSH as
# `archvsync` (~4x/day) using the key published at
# https://archive.kali.org/pushmirror.pub. Rather than giving `archvsync` write
# ownership of `/mnt/data12T/kali` (which would conflict with rootful
# `sisyphus-sync@` containers and enlarge the SSH blast radius), this module:
#
#   1. Provisions an unprivileged `archvsync` system account with a read-only
#      home directory and zero write permissions on mirror storage.
#   2. Pins Kali's push key in a root-owned `AuthorizedKeysFile` restricted to
#      Kali's push master IPs and a forced entry command.
#   3. Allows `archvsync` via a zero-argument `sudoers.d` rule to invoke ONLY
#      a Nix-store helper that enqueues `sisyphus ctl start <worker>` over
#      Sisyphus's root-only `0600` admin Unix socket.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mirror;
  sCfg = cfg.sisyphus;
  kCfg = cfg.kaliPush;

  # Official Kali push-mirror SSH public key from
  # https://archive.kali.org/pushmirror.pub (stripped of its default options so
  # we enforce our own `restrict,from=...,command=...` options below).
  defaultKaliPushKey = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQDAtCI3JKfvnREbPIa7n1ewpe9SxXg5/5S84630zoFVDf03wKDdFEmR97ezLZELKt4vo1O5aj/TQ4tkPWNmagoZC6anWmIA/+/ekhB9IjQk/cJksk9alHIR2S76Itn3bJ1ofJeLeQrXdqeo/PBTiDlywIOZVQczXKfPjOfAxvMZFig/FczVmMHfC0Q2pp6V7hnqXMeE3oKn5ByygoqD7vQUygIFhwO3QqCX5QIU50d6QD21ujcYuQG+Cj02sKOqi8A+lDbCVWrhUS2ltw3IwYlCddISbClxkmbAANlvHqeoyPKHsn3bvZkua0gowTBYaAh5d7tn91fQ21g9veDPAs6x archvsync@archive";

  triggerForceArg = lib.optionalString kCfg.force " --force";

  # Root-only helper allowed via `sudoers.d` with zero arguments (`""`).
  kaliTriggerRoot = pkgs.writeShellScript "sisyphus-trigger-${kCfg.worker}" ''
    set -euo pipefail
    if output="$(${lib.getExe sCfg.package} ctl \
      --socket ${lib.escapeShellArg sCfg.unixSocket} \
      start${triggerForceArg} ${lib.escapeShellArg kCfg.worker} 2>&1)"; then
      printf '%s\n' "$output"
      exit 0
    else
      rc=$?
      case "$output" in
        *"409"*|*"already running"*|*"AlreadyRunning"*)
          printf 'push trigger acknowledged: worker %s is already running\n' ${lib.escapeShellArg kCfg.worker}
          exit 0
          ;;
      esac
      printf '%s\n' "$output" >&2
      exit "$rc"
    fi
  '';

  # Forced command executed by sshd as `kCfg.user`. Validates optional
  # `SSH_ORIGINAL_COMMAND` archive target, logs the push to journald, and calls
  # `kaliTriggerRoot` via sudo with no arguments.
  kaliPushSshEntry = pkgs.writeShellScript "kali-push-ssh-entry" ''
    set -euo pipefail
    orig="''${SSH_ORIGINAL_COMMAND:-}"
    conn="''${SSH_CONNECTION:-unknown}"

    for token in $orig; do
      case "$token" in
        sync:archive:)
          ;;
        sync:archive:*)
          archive="''${token#sync:archive:}"
          if [ "$archive" != ${lib.escapeShellArg kCfg.worker} ]; then
            printf 'rejected push for unsupported archive: %s\n' "$archive" >&2
            exit 64
          fi
          ;;
      esac
    done

    for _logger in /usr/bin/logger /usr/sbin/logger /bin/logger; do
      if [ -x "$_logger" ]; then
        "$_logger" -t kali-push-trigger "received push from $conn (cmd: ''${orig:-<empty>}); triggering sisyphus worker ${kCfg.worker}" || true
        break
      fi
    done

    for _sudo in /usr/bin/sudo /usr/sbin/sudo /run/wrappers/bin/sudo; do
      if [ -x "$_sudo" ]; then
        exec "$_sudo" -n ${kaliTriggerRoot}
      fi
    done

    printf 'kali-push-ssh-entry: sudo binary not found\n' >&2
    exit 127
  '';

  fromOption = lib.optionalString (kCfg.allowedFrom != [ ]) (
    "from=\"" + lib.concatStringsSep "," kCfg.allowedFrom + "\","
  );
  keyPrefix = "restrict,${fromOption}command=\"${kaliPushSshEntry}\"";

  authorizedKeysFile = pkgs.writeText "authorized-keys-${kCfg.user}" (
    lib.concatMapStrings (key: "${keyPrefix} ${key}\n") kCfg.authorizedKeys
  );

  authorizedKeysPath = "/etc/ssh/authorized_keys.d/${kCfg.user}";

  sshdDropIn = pkgs.writeText "90-${kCfg.user}.conf" ''
    # Managed by system-manager (mirror.kaliPush).
    Match User ${kCfg.user}
        AuthorizedKeysFile ${authorizedKeysPath}
        PubkeyAuthentication yes
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        GSSAPIAuthentication no
        AllowTcpForwarding no
        AllowAgentForwarding no
        X11Forwarding no
        PermitTunnel no
        PermitTTY no
    Match all
  '';

  # Validated at Nix build time with `visudo -cf`. Filename intentionally omits
  # `.` because sudo ignores sudoers.d drop-ins containing dots.
  sudoersDropIn =
    pkgs.runCommand "sudoers-95-${kCfg.user}-kali"
      {
        nativeBuildInputs = [ pkgs.sudo ];
      }
      ''
        cat > "$out" <<'EOF'
        # Managed by system-manager (mirror.kaliPush).
        # Allow ${kCfg.user} to trigger ONLY the Sisyphus `${kCfg.worker}` sync worker with zero arguments.
        Defaults:${kCfg.user} !requiretty
        ${kCfg.user} ALL=(root) NOPASSWD: ${kaliTriggerRoot} ""
        EOF
        visudo -cf "$out"
      '';

  sshdReloadScript = pkgs.writeShellScript "kali-push-sshd-reload" ''
    set -euo pipefail
    # Config store path trigger: ${sshdDropIn}
    export PATH="/usr/sbin:/usr/bin:/sbin:/bin:$PATH"
    if command -v sshd >/dev/null 2>&1; then
      sshd -t
    fi
    for unit in sshd.service ssh.service; do
      if systemctl is-active --quiet "$unit" 2>/dev/null; then
        systemctl reload "$unit"
        break
      fi
    done
  '';
in
{
  options.mirror.kaliPush = {
    enable = lib.mkEnableOption "dedicated zero-filesystem-write SSH push-mirror trigger for Kali Linux";

    user = lib.mkOption {
      type = lib.types.str;
      default = "archvsync";
      description = "Unprivileged system user exposed to Kali's SSH push master.";
    };

    worker = lib.mkOption {
      type = lib.types.str;
      default = "kali";
      description = "Sisyphus worker name enqueued when a valid SSH push arrives.";
    };

    force = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Pass `--force` to `sisyphus ctl start` to bypass `concurrent_limit`.";
    };

    allowedFrom = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "148.113.211.220"
        "2607:5300:214:dc00::/64"
      ];
      description = "Source IP/CIDR restrictions placed in the `from=` authorized_keys option (`archive.kali.org`).";
    };

    authorizedKeys = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ defaultKaliPushKey ];
      description = "Raw SSH public keys (without key options) authorized to trigger Kali push syncs.";
    };
  };

  config = lib.mkIf (cfg.enable && kCfg.enable) {
    assertions = [
      {
        assertion = kCfg.authorizedKeys != [ ];
        message = "mirror.kaliPush.authorizedKeys must not be empty when mirror.kaliPush.enable is true.";
      }
      {
        assertion = !lib.hasInfix "." kCfg.user;
        message = "mirror.kaliPush.user (${kCfg.user}) must not contain `.` (required for /etc/sudoers.d/ filename).";
      }
    ];

    users.groups.${kCfg.user} = { };
    users.users.${kCfg.user} = {
      isSystemUser = true;
      group = kCfg.user;
      description = "Kali Linux SSH push-mirror trigger";
      home = "/var/lib/${kCfg.user}";
      shell = "/bin/sh";
      # `*` disables password authentication while allowing SSH public-key
      # authentication under Fedora/Debian PAM (`pam_unix`).
      hashedPassword = "*";
    };

    systemd.tmpfiles.rules = [
      "d /var/lib/${kCfg.user} 0755 root root -"
      "d /etc/ssh/authorized_keys.d 0755 root root -"
    ];

    environment.etc = {
      "ssh/authorized_keys.d/${kCfg.user}" = {
        replaceExisting = true;
        source = authorizedKeysFile;
        mode = "0644";
        uid = 0;
        gid = 0;
      };

      "ssh/sshd_config.d/90-${kCfg.user}.conf" = {
        replaceExisting = true;
        source = sshdDropIn;
        mode = "0600";
        uid = 0;
        gid = 0;
      };

      "sudoers.d/95-${kCfg.user}-kali" = {
        replaceExisting = true;
        source = sudoersDropIn;
        mode = "0440";
        uid = 0;
        gid = 0;
      };
    };

    systemd.services.kali-push-sshd-reload = {
      description = "Validate and reload host sshd when mirror.kaliPush sshd drop-in changes";
      wantedBy = [ "system-manager.target" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${sshdReloadScript}";
      };
    };
  };
}
