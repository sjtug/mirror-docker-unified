# Native systemd textfile collectors for host node_exporter on mirror hosts.
{
  config,
  lib,
  pkgs,
  mirrorPackages,
  ...
}:
let
  cfg = config.mirror;
  cCfg = cfg.collectors;

  effectiveLocalRepositoriesFile =
    if cCfg.excludeRepoSizes == [ ] then
      cCfg.localRepositoriesFile
    else
      pkgs.runCommand "local-repositories-${cfg.site}.txt" { } ''
        ${pkgs.gnugrep}/bin/grep -Fxv -f ${
          pkgs.writeText "exclude-repo-sizes-${cfg.site}.txt" (
            lib.concatMapStrings (name: "${name}\n") cCfg.excludeRepoSizes
          )
        } ${cCfg.localRepositoriesFile} > "$out" || true
      '';
in
{
  options.mirror.collectors = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable local node_exporter textfile collectors.";
    };
    localRepositoriesFile = lib.mkOption {
      type = lib.types.path;
      default = cfg.caddy.generated.localRepositoriesTxt;
      defaultText = lib.literalExpression "config.mirror.caddy.generated.localRepositoriesTxt";
      description = "Path to the host's local-repositories.txt manifest.";
    };
    repoSizeCollectorPackage = lib.mkOption {
      type = lib.types.package;
      default = mirrorPackages.mirror-repo-size-collector;
      defaultText = lib.literalExpression "mirrorPackages.mirror-repo-size-collector";
      description = "Packaged mirror-repo-size-collector CLI.";
    };
    repoSizeThreads = lib.mkOption {
      type = lib.types.ints.positive;
      default = 2;
      description = "Worker thread count passed to diskus via --threads.";
    };
    extraRepoSizes = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      description = "Additional non-top-level repository directories to track in mirror_repo_sizes.prom (mapping repo name to path relative to mirror.storage.hostDir).";
    };
    excludeRepoSizes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Top-level directory names excluded from `/etc/mirror-monitor/local-repositories.txt` (e.g. symlink or umbrella directories such as `epel`, `pub`, `sites` that would double-count storage).";
    };
    textfileDir = lib.mkOption {
      type = lib.types.str;
      default = config.services.nodeExporter.textfileDir;
      defaultText = lib.literalExpression "config.services.nodeExporter.textfileDir";
      description = "Host directory where node_exporter reads textfile collector .prom files.";
    };
  };

  config = lib.mkIf (cfg.enable && cCfg.enable) {
    systemd.tmpfiles.rules = [
      "d /etc/mirror-monitor 0755 root root -"
    ]
    ++ lib.optional (
      !config.services.nodeExporter.enable || cCfg.textfileDir != config.services.nodeExporter.textfileDir
    ) "d ${cCfg.textfileDir} 0755 root root -";

    environment.etc."mirror-monitor/local-repositories.txt" = {
      replaceExisting = true;
      source = effectiveLocalRepositoriesFile;
    };

    systemd.services = {
      mirror-repo-size-textfile = {
        description = "Collect ${cfg.hostLabel} per-repository size metrics";
        shipLogs = true;
        restartIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.concatStringsSep " " (
            [
              (lib.getExe cCfg.repoSizeCollectorPackage)
              "--host"
              cfg.hostLabel
              "--data-dir"
              cfg.storage.hostDir
              "--repositories-file"
              "/etc/mirror-monitor/local-repositories.txt"
              "--output-dir"
              cCfg.textfileDir
              "--lock-dir"
              "/run/lock"
              "--threads"
              (toString cCfg.repoSizeThreads)
            ]
            ++ lib.concatLists (
              lib.mapAttrsToList (name: relPath: [
                "--extra-repo"
                (lib.escapeShellArg "${name}=${relPath}")
              ]) cCfg.extraRepoSizes
            )
          );
          TimeoutStartSec = "24h";
          Nice = 19;
          CPUSchedulingPolicy = "idle";
          IOSchedulingClass = "idle";
          MemoryMax = "128M";
          UMask = "0022";
          NoNewPrivileges = true;
          PrivateTmp = true;
          ProtectSystem = "strict";
          ProtectHome = !(lib.hasPrefix "/home/" cfg.storage.hostDir);
          ReadOnlyPaths = [
            cfg.storage.hostDir
            "/etc/mirror-monitor"
          ];
          ReadWritePaths = [
            cCfg.textfileDir
            "/run/lock"
          ];
        };
      };
    };

    systemd.timers = {
      mirror-repo-size-textfile = {
        description = "Collect ${cfg.hostLabel} per-repository sizes daily";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "10min";
          OnActiveSec = "10min";
          OnUnitActiveSec = "1d";
          RandomizedDelaySec = "30min";
          AccuracySec = "1min";
          Persistent = true;
        };
      };
    };
  };
}
