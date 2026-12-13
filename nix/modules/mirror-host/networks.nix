# Quadlet bridge networks and shared mirrorz volume for mirror hosts.
{ config, lib, ... }:
let
  cfg = config.mirror;
  mihomoCfg = config.services.mihomo;
  mtuOpts = lib.optionalAttrs (cfg.networkMtu != null) {
    Options = "mtu=${toString cfg.networkMtu}";
  };
in
{
  options.mirror = {
    networkMtu = lib.mkOption {
      type = lib.types.nullOr lib.types.int;
      default = null;
      description = "Optional bridge MTU applied to Quadlet networks (e.g. 1450 on encapsulated links).";
    };

    networks = {
      hostMonitorSubnet = lib.mkOption {
        type = lib.types.str;
        default = "172.31.0.0/16";
        description = "CIDR subnet for `host-monitor-net` bridging Caddy to host-native exporters and Sisyphus.";
      };
      hostMonitorGateway = lib.mkOption {
        type = lib.types.str;
        default = "172.31.0.1";
        description = "Host gateway IP on `host-monitor-net` bound by native `node_exporter` and `sisyphus`.";
      };
    };

    ipv6ServiceNet = {
      enableIpv6 = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = "Enable dual-stack IPv6 on ipv6-service-net so Netavark publishes ports over both IPv4 and IPv6.";
      };
      subnets = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "172.30.0.0/16" ];
        description = ''
          CIDR subnets for ipv6-service-net. When enableIpv6 is true, provide
          both an IPv4 CIDR and an IPv6 CIDR — Podman/Netavark does not
          auto-allocate an IPv4 subnet once any --subnet flag is passed.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions =
      let
        hasIpv4 = lib.any (s: lib.hasInfix "." s) cfg.ipv6ServiceNet.subnets;
        hasIpv6 = lib.any (s: lib.hasInfix ":" s) cfg.ipv6ServiceNet.subnets;
      in
      [
        {
          assertion = (!cfg.ipv6ServiceNet.enableIpv6) || (hasIpv4 && hasIpv6);
          message = ''
            mirror.ipv6ServiceNet.enableIpv6 is true, so mirror.ipv6ServiceNet.subnets must
            include both an IPv4 CIDR and an IPv6 CIDR (got: ${lib.concatStringsSep ", " cfg.ipv6ServiceNet.subnets}).
          '';
        }
      ];

    virtualisation.quadlet = {
      networks = {
        host-monitor-net.networkConfig = {
          Driver = "bridge";
          Subnet = cfg.networks.hostMonitorSubnet;
          Gateway = cfg.networks.hostMonitorGateway;
        }
        // mtuOpts;

        monitor-net.networkConfig = {
          Driver = "bridge";
        }
        // mtuOpts;

        proxy-net.networkConfig = {
          Driver = "bridge";
          Subnet = mihomoCfg.podmanSubnet;
          Gateway = mihomoCfg.podmanBindAddress;
        }
        // mtuOpts;

        ipv6-service-net.networkConfig = {
          Driver = "bridge";
          IPv6 = cfg.ipv6ServiceNet.enableIpv6;
          Subnet = cfg.ipv6ServiceNet.subnets;
        }
        // mtuOpts;
      }
      // lib.optionalAttrs cfg.postgres.enable {
        postgres-net.networkConfig = {
          Driver = "bridge";
        };
      };

      volumes.mirrorz.volumeConfig = { };
    };
  };
}
