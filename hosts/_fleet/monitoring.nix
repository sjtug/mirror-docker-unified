# Shared SJTUG monitoring-host fleet defaults.
#
# Preserves legacy `g-storage` container names, Prometheus job/host labels,
# ClickHouse data directory, and textfile collector path across the generic
# `monitoring.*` module hierarchy.
{ lib, ... }:
{
  imports = [ ./monitoring-secrets.nix ];

  services.nodeExporter.textfileDir = lib.mkDefault "/var/lib/mirror-monitor/textfile_collector";

  monitoring = {
    hostLabel = lib.mkDefault "g-storage";
    containerPrefix = lib.mkDefault "g-storage";

    prometheus = {
      nodeExporterJobName = lib.mkDefault "node_exporter_g_storage";
      nodeExporterRole = lib.mkDefault "storage";
      publicProbePaths = lib.mkDefault [
        "/"
        "/archlinux/"
        "/ubuntu/"
      ];
    };

    logs.clickhouse.dataDir = lib.mkDefault "/data/sjtug/clickhouse";
  };
}
