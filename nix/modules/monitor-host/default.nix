# system-manager + Quadlet module for a central mirror monitoring host
# (Prometheus, Alertmanager, Blackbox Exporter, Grafana, ClickHouse, Vector).
{
  config,
  lib,
  pkgs,
  nixLib,
  ...
}:
let
  cfg = config.monitoring;
  mihomoCfg = config.services.mihomo;
  containerNames = lib.sort builtins.lessThan (
    builtins.attrNames config.virtualisation.quadlet.containers
  );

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

    ensure_rule -s ${lib.escapeShellArg cfg.networks.pgSubnet} -j ACCEPT
    ensure_rule -d ${lib.escapeShellArg cfg.networks.pgSubnet} -j ACCEPT
    ${lib.optionalString mihomoCfg.enable ''
      ensure_rule -s ${lib.escapeShellArg mihomoCfg.podmanSubnet} -j ACCEPT
      ensure_rule -d ${lib.escapeShellArg mihomoCfg.podmanSubnet} -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    ''}
  '';
in
{
  imports = nixLib.scanPaths ./.;

  options.monitoring = {
    enable = lib.mkEnableOption "central mirror monitoring and log aggregation stack";

    hostLabel = lib.mkOption {
      type = lib.types.str;
      default = "monitoring";
      description = "Host label exported in Prometheus targets and node_exporter textfile metrics.";
    };

    containerPrefix = lib.mkOption {
      type = lib.types.str;
      default = cfg.hostLabel;
      defaultText = lib.literalExpression "config.monitoring.hostLabel";
      description = "Prefix applied to Podman Quadlet container names (e.g. `<prefix>-prometheus`).";
    };

    dockerForwardFix.enable = lib.mkEnableOption "DOCKER-USER iptables rules allowing Podman bridge forwarding alongside a co-resident Docker daemon";

    networks = {
      pgSubnet = lib.mkOption {
        type = lib.types.str;
        default = "10.89.20.0/24";
        description = "CIDR subnet for the internal monitoring (`pg`) Podman bridge.";
      };
      pgGateway = lib.mkOption {
        type = lib.types.str;
        default = "10.89.20.1";
        description = "Host gateway IP for the internal monitoring (`pg`) Podman bridge (also bound by node_exporter).";
      };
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
          noProxy = lib.concatStringsSep "," (
            [
              "localhost"
              "127.0.0.1"
              "::1"
              "node-exporter"
            ]
            ++ containerNames
          );
          proxyUrl = "http://mihomo:${toString mihomoCfg.httpPort}";
        in
        lib.optionalAttrs mihomoCfg.enable {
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
    services.nodeExporter = {
      listenAddresses = lib.mkDefault [
        "127.0.0.1:${toString config.services.nodeExporter.port}"
        "${cfg.networks.pgGateway}:${toString config.services.nodeExporter.port}"
      ];
    };

    services.nixStoreMetrics.hostLabel = lib.mkDefault cfg.hostLabel;

    assertions =
      let
        hasIpv4 = lib.any (s: lib.hasInfix "." s) cfg.ipv6ProbeNetwork.subnets;
        hasIpv6 = lib.any (s: lib.hasInfix ":" s) cfg.ipv6ProbeNetwork.subnets;
      in
      [
        {
          assertion = (!cfg.ipv6ProbeNetwork.enable) || (hasIpv4 && hasIpv6);
          message = ''
            monitoring.ipv6ProbeNetwork.enable is true, so subnets must include both an IPv4
            and an IPv6 CIDR (got: ${lib.concatStringsSep ", " cfg.ipv6ProbeNetwork.subnets}).
          '';
        }
        {
          assertion =
            !cfg.prometheus.enable || cfg.prometheus.ipv6ProbeSites == [ ] || cfg.ipv6ProbeNetwork.enable;
          message = "monitoring.prometheus.ipv6ProbeSites requires monitoring.ipv6ProbeNetwork.enable = true.";
        }
      ];

    systemd.tmpfiles.rules = [
      "d /etc/mirror-monitor 0755 root root -"
    ]
    ++ lib.optional (
      !config.services.nodeExporter.enable
    ) "d ${config.services.nodeExporter.textfileDir} 0755 root root -";

    virtualisation.quadlet = {
      networks = {
        pg.networkConfig = {
          Driver = "bridge";
          Subnet = cfg.networks.pgSubnet;
          Gateway = cfg.networks.pgGateway;
        };
      }
      // lib.optionalAttrs mihomoCfg.enable {
        proxy.networkConfig = {
          Driver = "bridge";
          Subnet = mihomoCfg.podmanSubnet;
          Gateway = mihomoCfg.podmanBindAddress;
        };
      }
      // lib.optionalAttrs cfg.ipv6ProbeNetwork.enable {
        probe-ipv6.networkConfig = {
          Driver = "bridge";
          IPv6 = true;
          Subnet = cfg.ipv6ProbeNetwork.subnets;
        };
      };

      volumes =
        lib.optionalAttrs cfg.prometheus.enable {
          prometheus.volumeConfig = { };
          alertmanager.volumeConfig = { };
        }
        // lib.optionalAttrs cfg.grafana.enable {
          grafana.volumeConfig = { };
        }
        // lib.optionalAttrs cfg.logs.enable {
          vector.volumeConfig = { };
        };
    };

    # When co-resident `dockerd` sets `table ip filter chain FORWARD` policy to
    # `drop`, allow Netavark `pg` and optional `proxy` bridge traffic through `DOCKER-USER`.
    systemd.services.podman-docker-user-forward = lib.mkIf cfg.dockerForwardFix.enable {
      description = "Allow Podman Netavark bridge forwarding past Docker FORWARD drop policy";
      wantedBy = [ "system-manager.target" ];
      after = [ "docker.service" ];
      before = map (name: "${name}.service") containerNames;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "${podmanDockerUserScript}";
      };
    };
  };
}
