# system-manager host profile for `g-storage` (monitoring & iSCSI storage host).
{
  self,
  lib,
  pkgs,
  ...
}:
let
  # Build a bounded repository lookup table from all mirror site configs so
  # g-storage Vector keeps `caddy_access.repo` LowCardinality(String) immune to
  # scanner 404 paths (matching edge vector/vector.yaml normalization).
  extractRepoPrefix =
    name:
    let
      parts = lib.splitString "/" name;
    in
    if lib.hasPrefix "git/" name && builtins.length parts >= 2 then
      "/git/${builtins.elemAt parts 1}"
    else
      builtins.elemAt parts 0;

  siteConfigPaths = [
    ../mirror-siyuan/config.toml
    ../mirror-zhiyuan/config.toml
    ../mirror-ftp/config.toml
  ];

  allRepoPrefixes = lib.sort builtins.lessThan (
    lib.unique (
      lib.concatMap (
        cfgPath: map extractRepoPrefix (builtins.attrNames ((lib.importTOML cfgPath).repos or { }))
      ) siteConfigPaths
    )
  );

  repositoriesCsv = pkgs.writeText "g-storage-repositories.csv" (
    "repo\n" + lib.concatStringsSep "\n" allRepoPrefixes + "\n"
  );
in
{
  imports = [
    self.systemManagerModules.common
    self.systemManagerModules.monitor-host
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

  monitor.gStorage = {
    enable = true;
    textfileCollectorDir = "/var/lib/mirror-monitor/textfile_collector";
    # g-storage currently has IPv4 only on eno2 (no global IPv6 default route).
    ipv6ProbeNetwork.enable = false;

    secrets = {
      gStorageSopsYaml = ./g-storage.sops.yaml;
      botSopsYaml = ./bot.sops.yaml;
      logServerCert = ./secrets/log-server.sops.crt;
      logServerKey = ./secrets/log-server.sops.key;
    };

    prometheus = {
      rulesDir = ./prometheus/rules;
      # Enable ["zhiyuan"] / ["zhiyuan" "siyuan"] once g-storage gains IPv6 egress.
      ipv6ProbeSites = [ ];
    };

    grafana = {
      version = "11.6.3";
      iniFile = ./grafana/grafana.ini;
      provisioningDir = ./grafana/provisioning;
      dashboardsDir = ./grafana/dashboards/json;
    };

    logs = {
      vectorTomlFile = ./config/vector.toml;
      repositoriesCsvFile = repositoriesCsv;
      # Bind mTLS Vector receiver strictly to g-storage's verified private IP.
      publishPorts = [ "10.32.36.148:5105:5105" ];
      clickhouse = {
        dataDir = "/data/sjtug/clickhouse";
        configDir = ./config/clickhouse/config.d;
        usersDir = ./config/clickhouse/users.d;
        initDbDir = ./config/clickhouse/initdb.d;
      };
    };

    collectors = {
      tgtCollectorScript = ./scripts/mirror-monitor-collect-g-storage.sh;
      targetIqn = "iqn.2025-05.cn.edu.sjtu.mirror:storage.data55t";
      backingStore = "/dev/sdc1";
    };
  };
}
