# system-manager host profile for `g-storage` (monitoring & iSCSI storage host).
{
  config,
  fleet,
  self,
  lib,
  pkgs,
  ...
}:
let
  # Consult only mirrors: looking up this monitoring host here would recurse.
  mirrorHostConfigs = map (name: self.systemConfigs.${name}.config.mirror) (
    lib.attrNames fleet.mirrors
  );

  mirrorHosts = map (m: {
    inherit (m) domain site;
    host = m.hostLabel;
    hasMirrorIntel = m.mirrorIntel.enable;
    hasRsyncGateway = m.rsyncGateway.enable;
    hasVector = m.vector.enable;
  }) mirrorHostConfigs;

  # Build a bounded repository lookup table from all mirror site configs so
  # g-storage Vector keeps `caddy_access.repo` LowCardinality(String) immune to
  # scanner 404 paths (matching edge vector/vector.yaml normalization).
  repositoriesCsv =
    pkgs.runCommand "g-storage-repositories.csv"
      {
        nativeBuildInputs = [ pkgs.jq ];
      }
      ''
        set -euo pipefail
        {
          ${lib.concatMapStringsSep "\n" (
            m:
            lib.escapeShellArgs (
              [
                (lib.getExe m.sisyphus.package)
                "config"
                "show"
              ]
              ++ lib.optionals (m.sisyphus.templatesFile != null) [
                "-c"
                "${m.sisyphus.templatesFile}"
              ]
              ++ [
                "-c"
                "${m.sisyphus.configFile}"
              ]
            )
            + ''| jq -r '.repos[].name | if startswith("git/") then "/git/" + (split("/")[1]) else split("/")[0] end' ''
          ) mirrorHostConfigs}
        } | LC_ALL=C sort -u | { printf 'repo\n'; cat; } > "$out"
      '';
in
{
  imports = [
    self.systemManagerModules.common
    self.systemManagerModules.monitor-host
    ../_fleet/monitoring.nix
    ./iscsi.nix
  ];

  # Existing Podman bridges are deliberately not recreated during activation.
  assertions = [
    {
      assertion =
        config.monitoring.networks.pgSubnet == "10.89.20.0/24"
        && config.monitoring.networks.pgGateway == "10.89.20.1";
      message = "Changing the g-storage pg bridge requires a planned network migration and matching ClickHouse users.d/10-users.xml updates.";
    }
  ];

  services.mihomo = {
    enable = true;
    # Avoid g-storage's host INPUT `tcp dport 8080 drop` rule and legacy Docker
    # bindings on 1080/1081.
    httpPort = 7890;
    socksPort = 7891;
  };

  services.nixMaintenance.daemonConfig.substituters = [
    "https://mirror.nju.edu.cn/nix-channels/store?priority=39"
    "https://cache.nixos.org?priority=40"
  ];

  monitoring = {
    enable = true;
    # g-storage runs a co-resident Docker daemon whose FORWARD drop policy blocks
    # Podman bridge forwarding unless allowed via DOCKER-USER.
    dockerForwardFix.enable = true;
    # g-storage currently has IPv4 only on eno2 (no global IPv6 default route).
    ipv6ProbeNetwork.enable = false;

    secrets = {
      monitoringYaml = ./g-storage.sops.yaml;
      botSopsYaml = ./bot.sops.yaml;
      logServerCert = ./secrets/log-server.sops.crt;
      logServerKey = ./secrets/log-server.sops.key;
      vectorToml = ./config/vector.sops.toml;
      runtimeSopsYaml = ./secrets/runtime.sops.yaml;
    };

    prometheus = {
      rulesDir = ./prometheus/rules;
      inherit mirrorHosts;
      # Enable ["zhiyuan"] / ["zhiyuan" "siyuan"] once g-storage gains IPv6 egress.
      ipv6ProbeSites = [ ];
    };

    grafana = {
      iniFile = ./grafana/grafana.ini;
      provisioningDir = ./grafana/provisioning;
      dashboardsDir = ./grafana/dashboards/json;
    };

    logs = {
      repositoriesCsvFile = repositoriesCsv;
      # Bind mTLS Vector receiver strictly to g-storage's verified private IP.
      publishPorts = [ "10.32.36.148:5105:5105" ];
      clickhouse = {
        configDir = ./config/clickhouse/config.d;
        usersDir = ./config/clickhouse/users.d;
        initDbDir = ./config/clickhouse/initdb.d;
        mtlsProxy = {
          enable = true;
          port = 8443;
        };
      };
    };
  };
}
