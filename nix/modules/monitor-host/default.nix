# system-manager + Quadlet + sops-nix module for the `g-storage` monitoring host.
{
  config,
  lib,
  pkgs,
  nixLib,
  ...
}:
let
  cfg = config.monitor.gStorage;
  mihomoCfg = config.services.mihomo;

  podmanDockerUserScript = pkgs.writeShellScript "podman-docker-user-forward" ''
    set -euo pipefail

    iptables_bin=""
    for candidate in /usr/sbin/iptables /sbin/iptables "${pkgs.iptables}/bin/iptables-nft"; do
      if [ -x "$candidate" ]; then
        iptables_bin="$candidate"
        break
      fi
    done

    if [ -z "$iptables_bin" ] || ! "$iptables_bin" -S DOCKER-USER >/dev/null 2>&1; then
      exit 0
    fi

    ensure_rule() {
      "$iptables_bin" -C DOCKER-USER "$@" 2>/dev/null || "$iptables_bin" -I DOCKER-USER "$@"
    }

    ensure_rule -s 10.89.20.0/24 -j ACCEPT
    ensure_rule -d 10.89.20.0/24 -j ACCEPT
    ensure_rule -s 10.89.28.0/24 -j ACCEPT
    ensure_rule -d 10.89.28.0/24 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
  '';
in
{
  imports = nixLib.scanPaths ./.;

  options.monitor.gStorage = {
    enable = lib.mkEnableOption "g-storage monitoring stack";

    textfileCollectorDir = lib.mkOption {
      type = lib.types.str;
      default = "/var/lib/mirror-monitor/textfile_collector";
      description = "Host directory for g-storage node_exporter textfile metrics.";
    };

    egressAddHost = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = lib.optional (
        mihomoCfg.enable && mihomoCfg.podmanBindAddress != null
      ) "mihomo:${mihomoCfg.podmanBindAddress}";
      defaultText = lib.literalExpression ''
        lib.optional (config.services.mihomo.enable && config.services.mihomo.podmanBindAddress != null)
          "mihomo:''${config.services.mihomo.podmanBindAddress}"
      '';
      description = "Extra /etc/hosts entries for grafana and alertmanager to reach the native host mihomo proxy.";
    };

    egressExtraNetworks = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Optional existing Podman networks for alertmanager to join.";
    };

    ipv6ProbeNetwork = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Create a dedicated dual-stack bridge for blackbox-exporter so IPv6-only probes have IPv6 egress (requires host IPv6 connectivity).";
      };
      subnets = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [
          "10.89.29.0/24"
          "fd03::/64"
        ];
        description = "Dual-stack (IPv4 + IPv6) CIDR subnets for the blackbox-exporter probe bridge.";
      };
    };

    proxyEnv = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      internal = true;
      readOnly = true;
      default =
        let
          noProxy = "localhost,127.0.0.1,::1,alertmanager,prometheus,blackbox-exporter,node-exporter,grafana,grafana-image-renderer,clickhouse,vector";
          proxyUrl = "http://mihomo:${toString mihomoCfg.httpPort}";
        in
        {
          http_proxy = proxyUrl;
          https_proxy = proxyUrl;
          HTTP_PROXY = proxyUrl;
          HTTPS_PROXY = proxyUrl;
          no_proxy = noProxy;
          NO_PROXY = noProxy;
        };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions =
      let
        hasIpv4 = lib.any (s: lib.hasInfix "." s) cfg.ipv6ProbeNetwork.subnets;
        hasIpv6 = lib.any (s: lib.hasInfix ":" s) cfg.ipv6ProbeNetwork.subnets;
      in
      [
        {
          assertion = (!cfg.ipv6ProbeNetwork.enable) || (hasIpv4 && hasIpv6);
          message = ''
            monitor.gStorage.ipv6ProbeNetwork.enable is true, so subnets must include both an IPv4
            and an IPv6 CIDR (got: ${lib.concatStringsSep ", " cfg.ipv6ProbeNetwork.subnets}).
          '';
        }
      ];

    systemd.tmpfiles.rules = [
      "d ${cfg.textfileCollectorDir} 0755 root root -"
      "d /etc/mirror-monitor 0755 root root -"
    ];

    virtualisation.quadlet = {
      networks = {
        pg.networkConfig = {
          Driver = "bridge";
          Subnet = "10.89.20.0/24";
          Gateway = "10.89.20.1";
        };
        proxy.networkConfig = {
          Driver = "bridge";
          Subnet = "10.89.28.0/24";
          Gateway = "10.89.28.1";
        };
      }
      // lib.optionalAttrs cfg.ipv6ProbeNetwork.enable {
        probe-ipv6.networkConfig = {
          Driver = "bridge";
          IPv6 = true;
          Subnet = cfg.ipv6ProbeNetwork.subnets;
        };
      };

      volumes = {
        prometheus.volumeConfig = { };
        alertmanager.volumeConfig = { };
        grafana.volumeConfig = { };
        vector.volumeConfig = { };
      };
    };

    # When co-resident `dockerd` sets `table ip filter chain FORWARD` policy to
    # `drop`, allow Netavark `pg` (including published `:5105`/`:3000` DNAT) and
    # `proxy` bridge traffic through `DOCKER-USER`.
    systemd.services.podman-docker-user-forward = {
      description = "Allow Podman Netavark bridge forwarding past Docker FORWARD drop policy";
      wantedBy = [ "system-manager.target" ];
      after = [ "docker.service" ];
      before = [
        "prometheus.service"
        "alertmanager.service"
        "blackbox-exporter.service"
        "grafana.service"
        "grafana-image-renderer.service"
        "vector.service"
        "clickhouse.service"
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${podmanDockerUserScript}";
      };
    };
  };
}
