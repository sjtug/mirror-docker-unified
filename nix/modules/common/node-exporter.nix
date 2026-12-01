# Managed native Prometheus node_exporter service + socket for all hosts.
#
# Uses systemd socket activation (`--web.systemd-socket` with `FreeBind=true`)
# bound strictly to loopback (`127.0.0.1:9100`) and the deterministic local
# Podman bridge gateway IP (`172.31.0.1:9100` on mirror hosts for Caddy
# `/monitor/node_exporter`, `10.89.20.1:9100` on g-storage for Prometheus),
# never exposing `:9100` on wildcard addresses.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.nodeExporter;

  isMirrorHost = config.mirror.enable or false;
  isGStorage = config.monitor.gStorage.enable or false;

  defaultTextfileDir =
    if isMirrorHost then
      config.mirror.collectors.textfileDir
    else if isGStorage then
      config.monitor.gStorage.textfileCollectorDir
    else
      "/var/lib/node_exporter/textfile_collector";

  defaultListenAddresses =
    if isMirrorHost then
      [
        "127.0.0.1:9100"
        "172.31.0.1:9100"
      ]
    else if isGStorage then
      [
        "127.0.0.1:9100"
        "10.89.20.1:9100"
      ]
    else
      [ "127.0.0.1:9100" ];
in
{
  options.services.nodeExporter = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable managed native Prometheus node_exporter service + socket.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.prometheus-node-exporter;
      defaultText = lib.literalExpression "pkgs.prometheus-node-exporter";
      description = "Prometheus node_exporter package.";
    };

    textfileDir = lib.mkOption {
      type = lib.types.str;
      default = defaultTextfileDir;
      defaultText = lib.literalExpression ''
        config.mirror.collectors.textfileDir on mirror hosts, config.monitor.gStorage.textfileCollectorDir on g-storage
      '';
      description = "Host directory where node_exporter reads textfile collector .prom files.";
    };

    listenAddresses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = defaultListenAddresses;
      defaultText = lib.literalExpression ''
        [ "127.0.0.1:9100" "172.31.0.1:9100" ] on mirror hosts, [ "127.0.0.1:9100" "10.89.20.1:9100" ] on g-storage
      '';
      description = "TCP listen addresses bound by node_exporter.socket (using FreeBind=true).";
    };

    extraFlags = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional CLI flags passed to node_exporter.";
    };
  };

  config = lib.mkIf cfg.enable {
    systemd.tmpfiles.rules = [
      "d ${cfg.textfileDir} 0755 root root -"
    ];

    systemd.sockets.node_exporter = {
      description = "Prometheus Node Exporter Socket";
      wantedBy = [ "sockets.target" ];
      socketConfig = {
        ListenStream = cfg.listenAddresses;
        FreeBind = true;
      };
    };

    systemd.services.node_exporter = {
      description = "Prometheus Node Exporter";
      shipLogs = true;
      wantedBy = [ "system-manager.target" ];
      after = [
        "network-online.target"
        "node_exporter.socket"
      ];
      requires = [ "node_exporter.socket" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = lib.concatStringsSep " " (
          [
            (lib.getExe cfg.package)
            "--web.systemd-socket"
            (lib.escapeShellArg "--collector.textfile.directory=${cfg.textfileDir}")
          ]
          ++ cfg.extraFlags
        );
        DynamicUser = true;
        NoNewPrivileges = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        Restart = "on-failure";
        RestartSec = "5s";
        MemoryMax = "256M";
        CPUQuota = "50%";
      };
    };
  };
}
