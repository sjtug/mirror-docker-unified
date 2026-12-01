# Native systemd mihomo egress proxy managed by system-manager on all hosts.
#
# Decrypts a shared SOPS YAML config and merges per-host declarative listener
# bindings into `/run/mihomo/config.yaml` (mode 0600) so mihomo binds ONLY to
# loopback (`127.0.0.1`) and the deterministic Podman proxy bridge gateway IP
# (default `10.89.28.1`), never `0.0.0.0`.
#
# Because Podman/Netavark creates bridge interfaces lazily when the first
# container attaches, this module enables `net.ipv4.ip_nonlocal_bind = 1`
# (persisted under `/etc/sysctl.d/` and applied in `ExecStartPre`) so mihomo
# binds cleanly before containers start and survives bridge recreations.
{
  config,
  lib,
  pkgs,
  nixLib,
  mirrorPackages,
  ...
}:
let
  cfg = config.services.mihomo;

  pythonYaml = pkgs.python3.withPackages (ps: [ ps.pyyaml ]);

  listenersSpec = builtins.toJSON (
    [
      {
        name = "http-local";
        type = "http";
        port = cfg.httpPort;
        listen = cfg.localBindAddress;
      }
      {
        name = "socks-local";
        type = "socks";
        port = cfg.socksPort;
        listen = cfg.localBindAddress;
      }
    ]
    ++ lib.optionals (cfg.podmanBindAddress != null) [
      {
        name = "http-podman";
        type = "http";
        port = cfg.httpPort;
        listen = cfg.podmanBindAddress;
      }
      {
        name = "socks-podman";
        type = "socks";
        port = cfg.socksPort;
        listen = cfg.podmanBindAddress;
      }
    ]
  );

  extraHostsSpec = builtins.toJSON cfg.extraHosts;

  renderConfigScript = pkgs.writeText "mihomo-render-config.py" /* Python */ ''
    import json
    import os
    import sys
    import yaml

    src_path, dst_path, bind_addr, listeners_json, extra_hosts_json = sys.argv[1:6]
    with open(src_path, "r", encoding="utf-8") as fp:
        data = yaml.safe_load(fp) or {}

    # Strip any global listener settings from the shared SOPS config so host
    # listener exposure is controlled strictly by Nix options.
    for key in (
        "port",
        "socks-port",
        "redir-port",
        "tproxy-port",
        "mixed-port",
        "allow-lan",
        "bind-address",
        "listeners",
    ):
        data.pop(key, None)

    data["allow-lan"] = False
    data["bind-address"] = bind_addr
    data["listeners"] = json.loads(listeners_json)

    extra_hosts = json.loads(extra_hosts_json)
    if extra_hosts:
        data["ipv6"] = True
        data["use-hosts"] = True
        hosts = data.get("hosts")
        if not isinstance(hosts, dict):
            hosts = {}
        for hostname, ips in extra_hosts.items():
            if not ips:
                continue
            hosts[hostname] = ips[0] if len(ips) == 1 else ips
        data["hosts"] = hosts

    tmp_path = f"{dst_path}.tmp"
    fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fp:
        yaml.safe_dump(data, fp, sort_keys=False)
    os.replace(tmp_path, dst_path)
  '';

  prepareScript = pkgs.writeShellScript "mihomo-prepare" ''
    set -euo pipefail
    umask 077
    ${lib.optionalString (cfg.podmanBindAddress != null) ''
      ${pkgs.procps}/bin/sysctl -q -w net.ipv4.ip_nonlocal_bind=1
    ''}
    ln -sfn ${cfg.geoipFile} /run/mihomo/Country.mmdb
    ${pythonYaml}/bin/python3 ${renderConfigScript} \
      ${lib.escapeShellArg config.sops.secrets."mihomo/config.yaml".path} \
      /run/mihomo/config.yaml \
      ${lib.escapeShellArg cfg.localBindAddress} \
      ${lib.escapeShellArg listenersSpec} \
      ${lib.escapeShellArg extraHostsSpec}
    ${lib.getExe cfg.package} -t -d /run/mihomo -f /run/mihomo/config.yaml
  '';
in
{
  options.services.mihomo = {
    enable = lib.mkEnableOption "native systemd mihomo egress proxy";

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.mihomo;
      defaultText = lib.literalExpression "pkgs.mihomo";
      description = "Mihomo package used by mihomo.service.";
    };

    geoipFile = lib.mkOption {
      type = lib.types.path;
      default = mirrorPackages.clash-geoip;
      defaultText = lib.literalExpression "mirrorPackages.clash-geoip";
      description = "Pinned MaxMind Country.mmdb database symlinked into /run/mihomo.";
    };

    configFile = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/shared/mihomo.sops.yaml";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/shared/mihomo.sops.yaml"'';
      description = "Path to the SOPS-encrypted mihomo YAML config file.";
    };

    localBindAddress = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Loopback address bound by mihomo for host-local clients.";
    };

    podmanBindAddress = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "10.89.28.1";
      description = ''
        Deterministic Podman proxy bridge gateway IP bound by mihomo so
        containers can reach it via `AddHost` (`mihomo:<ip>`) without opening
        `0.0.0.0`. Sets `net.ipv4.ip_nonlocal_bind = 1` so binding succeeds
        before Netavark lazily creates the bridge.
      '';
    };

    httpPort = lib.mkOption {
      type = lib.types.port;
      default = 8080;
      description = "HTTP proxy listener port on localBindAddress and podmanBindAddress.";
    };

    socksPort = lib.mkOption {
      type = lib.types.port;
      default = 1080;
      description = "SOCKS5 proxy listener port on localBindAddress and podmanBindAddress.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "5G";
      description = "Systemd MemoryMax limit for mihomo.service.";
    };

    extraHosts = lib.mkOption {
      type = lib.types.attrsOf (lib.types.listOf lib.types.str);
      default = { };
      description = ''
        Optional static hostname -> IP address list merged into mihomo's
        `hosts:` map at startup. When non-empty, enables `ipv6: true` and
        `use-hosts: true` in `/run/mihomo/config.yaml`.
      '';
    };

    renderConfigScript = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = renderConfigScript;
      description = "Python helper script rendering `/run/mihomo/config.yaml`.";
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets."mihomo/config.yaml" = {
      sopsFile = cfg.configFile;
      format = "yaml";
      key = "";
      mode = "0400";
      restartUnits = [ "mihomo.service" ];
    };

    environment.etc = lib.optionalAttrs (cfg.podmanBindAddress != null) {
      "sysctl.d/90-mihomo-nonlocal-bind.conf" = {
        replaceExisting = true;
        text = ''
          # Allow mihomo.service to bind the deterministic Podman proxy bridge
          # gateway IP before Netavark lazily creates the bridge interface.
          net.ipv4.ip_nonlocal_bind = 1
        '';
      };
    };

    systemd.services.mihomo = {
      description = "Mihomo egress proxy";
      shipLogs = true;
      wantedBy = [ "system-manager.target" ];
      after = [
        "network-online.target"
        "sops-install-secrets.service"
      ];
      wants = [
        "network-online.target"
        "sops-install-secrets.service"
      ];
      serviceConfig = {
        Type = "simple";
        RuntimeDirectory = "mihomo";
        RuntimeDirectoryMode = "0700";
        ExecStartPre = "${prepareScript}";
        ExecStart = "${lib.getExe cfg.package} -d /run/mihomo -f /run/mihomo/config.yaml";
        Restart = "always";
        RestartSec = "3s";
        LimitNOFILE = 120000;
        MemoryMax = cfg.memoryMax;
        MemorySwapMax = "0";
        ProtectHome = true;
        PrivateTmp = true;
      };
    };
  };
}
