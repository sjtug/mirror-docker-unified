# mirror-intel caching reverse proxy Quadlet container + per-host Rocket.toml generator.
{
  config,
  lib,
  pkgs,
  mirrorImages,
  mirrorPackages,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
  miCfg = cfg.mirrorIntel;
  quadletCfg = config.virtualisation.quadlet;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
  nets = quadletCfg.networks;
  extraAddHosts = lib.concatLists (
    lib.mapAttrsToList (host: ips: map (ip: "${host}:${ip}") ips) cfg.extraHosts
  );

  tomlFormat = pkgs.formats.toml { };

  containerName = "${cfg.site}-mirror-intel";

  startupCleanScript = pkgs.writeShellScript "mirror-intel-cache-startup-clean" ''
    set -euo pipefail
    cache_dir=${lib.escapeShellArg miCfg.cacheDir}
    ${lib.optionalString miCfg.cacheTmpfs.enable ''
      if ! ${pkgs.util-linux}/bin/mountpoint -q "$cache_dir"; then
        echo "ERROR: $cache_dir is not a mounted tmpfs" >&2
        exit 1
      fi
    ''}
    ${pkgs.findutils}/bin/find "$cache_dir" -mindepth 1 -maxdepth 1 -type f -delete
  '';

  cacheGcScript = pkgs.writeScript "mirror-intel-cache-gc" ''
    #!${pkgs.python3}/bin/python3
    import argparse
    import os
    import subprocess
    import sys
    import time


    def find_container_pid(podman_bin: str, container_name: str) -> int | None:
        if not podman_bin or not container_name:
            return None
        try:
            res = subprocess.run(
                [podman_bin, "inspect", "--format", "{{.State.Pid}}", container_name],
                capture_output=True,
                text=True,
                timeout=10,
                check=False,
            )
            if res.returncode == 0:
                val = res.stdout.strip()
                if val.isdigit():
                    return int(val)
        except Exception as exc:
            print(f"WARN: podman inspect failed ({exc}); falling back to /proc scan", file=sys.stderr)
        return None


    def collect_open_cache_files(
        pids: list[int],
        cache_dir: str,
        container_cache_dir: str,
    ) -> tuple[set[int], set[str]]:
        open_inodes: set[int] = set()
        open_names: set[str] = set()
        prefixes = tuple(
            p.rstrip("/") + "/" for p in (container_cache_dir, cache_dir) if p
        )
        for pid in pids:
            fd_dir = f"/proc/{pid}/fd"
            try:
                entries = os.listdir(fd_dir)
            except OSError:
                continue
            for fd in entries:
                fd_path = os.path.join(fd_dir, fd)
                try:
                    target = os.readlink(fd_path)
                except OSError:
                    continue
                for prefix in prefixes:
                    if target.startswith(prefix):
                        name = target[len(prefix) :].split("/", 1)[0]
                        if name:
                            open_names.add(name)
                        try:
                            open_inodes.add(os.stat(fd_path).st_ino)
                        except OSError:
                            pass
                        break
        return open_inodes, open_names


    def fallback_mirror_intel_pids() -> list[int]:
        pids: list[int] = []
        for entry in os.listdir("/proc"):
            if not entry.isdigit():
                continue
            try:
                with open(f"/proc/{entry}/comm", "r", encoding="utf-8") as fh:
                    if fh.read().strip() == "mirror-intel":
                        pids.append(int(entry))
            except OSError:
                continue
        return pids


    def usage_percent(path: str) -> tuple[float, int, int]:
        sv = os.statvfs(path)
        total = sv.f_blocks * sv.f_frsize
        used = (sv.f_blocks - sv.f_bfree) * sv.f_frsize
        pct = (100.0 * used / total) if total > 0 else 0.0
        return pct, used, total


    def main() -> int:
        parser = argparse.ArgumentParser(description="Reclaim leaked mirror-intel scratch buffer files.")
        parser.add_argument("--cache-dir", required=True)
        parser.add_argument("--container-name", default="")
        parser.add_argument("--container-cache-dir", default="/mnt/cache")
        parser.add_argument("--podman-bin", default="")
        parser.add_argument("--pid", type=int, default=None, help="Explicit PID override (for tests).")
        parser.add_argument("--require-mount", action="store_true")
        parser.add_argument("--stale-after", type=int, default=480)
        parser.add_argument("--high-watermark-pct", type=float, default=70.0)
        parser.add_argument("--target-watermark-pct", type=float, default=50.0)
        parser.add_argument("--pressure-min-age", type=int, default=60)
        args = parser.parse_args()

        cache_dir = os.path.realpath(args.cache_dir)
        if not os.path.isdir(cache_dir):
            print(f"ERROR: cache dir does not exist: {cache_dir}", file=sys.stderr)
            return 1
        if args.require_mount and not os.path.ismount(cache_dir):
            print(f"ERROR: cache dir is not a mountpoint: {cache_dir}", file=sys.stderr)
            return 1

        if args.pid is not None:
            pids = [args.pid] if args.pid > 0 else []
        else:
            cpid = find_container_pid(args.podman_bin, args.container_name)
            if cpid is None:
                pids = fallback_mirror_intel_pids()
            elif cpid > 0:
                pids = [cpid]
            else:
                pids = []

        open_inodes, open_names = collect_open_cache_files(
            pids, cache_dir, args.container_cache_dir
        )

        now = time.time()
        stale_deleted = 0
        stale_bytes = 0
        pressure_deleted = 0
        pressure_bytes = 0
        pressure_candidates: list[tuple[float, int, str]] = []
        remaining_files = 0
        remaining_bytes = 0

        with os.scandir(cache_dir) as it:
            for entry in it:
                try:
                    if not entry.is_file(follow_symlinks=False):
                        continue
                    st = entry.stat(follow_symlinks=False)
                except FileNotFoundError:
                    continue
                age = now - st.st_mtime
                if st.st_ino in open_inodes or entry.name in open_names:
                    remaining_files += 1
                    remaining_bytes += st.st_size
                    continue
                if age >= args.stale_after:
                    try:
                        os.unlink(entry.path)
                        stale_deleted += 1
                        stale_bytes += st.st_size
                    except FileNotFoundError:
                        pass
                else:
                    remaining_files += 1
                    remaining_bytes += st.st_size
                    if age >= args.pressure_min_age:
                        pressure_candidates.append((st.st_mtime, st.st_size, entry.path))

        used_pct, used_bytes, total_bytes = usage_percent(cache_dir)
        if used_pct >= args.high_watermark_pct and pressure_candidates:
            pressure_candidates.sort(key=lambda item: item[0])
            target_bytes = total_bytes * (args.target_watermark_pct / 100.0)
            est_used = used_bytes
            for _mtime, sz, path in pressure_candidates:
                if est_used <= target_bytes:
                    break
                try:
                    os.unlink(path)
                    pressure_deleted += 1
                    pressure_bytes += sz
                    remaining_files = max(0, remaining_files - 1)
                    remaining_bytes = max(0, remaining_bytes - sz)
                    est_used = max(0, est_used - sz)
                except FileNotFoundError:
                    pass
            used_pct, used_bytes, total_bytes = usage_percent(cache_dir)

        total_deleted = stale_deleted + pressure_deleted
        if total_deleted > 0 or used_pct >= 50.0:
            print(
                f"mirror-intel-cache-gc dir={cache_dir} "
                f"stale_deleted={stale_deleted} stale_mib={stale_bytes / 1048576:.1f} "
                f"pressure_deleted={pressure_deleted} pressure_mib={pressure_bytes / 1048576:.1f} "
                f"remaining_files={remaining_files} remaining_mib={remaining_bytes / 1048576:.1f} "
                f"fs_used_pct={used_pct:.1f}% open_protected={len(open_inodes) or len(open_names)}"
            )
        return 0


    if __name__ == "__main__":
        sys.exit(main())
  '';

  rocketSettings = {
    default = {
      address = "0.0.0.0";
      base_url = "https://${cfg.domain}";
      concurrent_download = 16;
      direct_stream_size_kb = 4;
      download_timeout = 300;
      file_threshold_mb = 20;
      ignore_threshold_mb = 4096;
      max_pending_task = 65536;
      read_only = false;
      ttl = 3;
      user_agent = "mirror-intel / 0.1 (${cfg.domain})";
      workers = 8;
      buffer_path = "${miCfg.cacheContainerDir}/";
      cache_size_scan_interval_secs = miCfg.cacheSizeScanIntervalSecs;

      github_release = {
        allow = [
          "oneclick/rubyinstaller2/"
          "mikefarah/yq/"
          "docker/compose/"
          "librespeed/speedtest-go/"
        ];
      };

      omniflake = {
        allow_file = miCfg.omniflakeWhitelistContainerPath;
      };

      endpoints = {
        crates_io = "https://static.crates.io";
        dart_pub = "https://pub.dev";
        dart_pub_local_path = "${cfg.storage.containerDir}/dart-pub";
        fedora_iot = "https://d2ju0wfl996cmc.cloudfront.net";
        fedora_ostree = "https://d2uk5hbyrobdzx.cloudfront.net";
        flathub = "https://dl.flathub.org/repo";
        flutter_infra = "https://storage.flutter-io.cn/flutter_infra_release";
        flutter_infra_release = "https://storage.flutter-io.cn/flutter_infra_release";
        download_flutter_io = "https://storage.flutter-io.cn/download.flutter.io";
        dart_archive = "https://storage.flutter-io.cn/dart-archive";
        github_release = "https://github.com";
        guix = "https://ci.guix.gnu.org";
        guix_bordeaux = "https://bordeaux.guix.gnu.org";
        homebrew_bottles = "https://homebrew.bintray.com";
        linuxbrew_bottles = "https://linuxbrew.bintray.com";
        nix_channels_store = "https://cache.nixos.org";
        pypi_packages = "https://files.pythonhosted.org/packages";
        pytorch_wheels = "https://download.pytorch.org/whl";
        astral_wheels = "https://wheels.astral.sh";
        rust_static = "https://static.rust-lang.org";
        sjtug_internal = "https://example.invalid";
        opam_cache = "https://opam.ocaml.org/cache";
        pypi_simple = "https://pypi.org/simple";
        gradle_distribution = "https://services.gradle.org/distributions";
        omniflake = "https://codeload.github.com";
        omniflake_local_path = "${cfg.storage.containerDir}/omniflake";
        overrides = [
          {
            name = "flutter";
            pattern = "https://storage.flutter-io.cn/";
            replace = "https://storage.googleapis.com/";
          }
        ];
        s3_only = [
          "bioconductor/"
          "anaconda/"
          "wireshark/"
          "gimp/"
          "ghcup/"
          "elan/"
          "kernel/"
        ];
      };

      s3 = {
        name = miCfg.s3.name;
        bucket = miCfg.s3.bucket;
        endpoint = miCfg.s3.endpoint;
        website_endpoint = miCfg.s3.websiteEndpoint;
      };
    };
  };

  generatedConfig = tomlFormat.generate "mirror-intel-${cfg.site}-Rocket.toml" (
    lib.recursiveUpdate rocketSettings miCfg.extraRocketSettings
  );
in
{
  options.mirror.mirrorIntel = {
    enable = lib.mkEnableOption "mirror-intel caching reverse proxy container" // {
      default = true;
    };
    cacheDir = lib.mkOption {
      type = lib.types.str;
      default =
        if miCfg.cacheTmpfs.enable then
          "/run/mirror_intel_cache"
        else
          "${cfg.storage.hostDir}/mirror-intel-cache";
      defaultText = lib.literalExpression ''if config.mirror.mirrorIntel.cacheTmpfs.enable then "/run/mirror_intel_cache" else "''${config.mirror.storage.hostDir}/mirror-intel-cache"'';
      description = "Host path for mirror-intel scratch buffer directory.";
    };
    cacheTmpfs = {
      enable = lib.mkEnableOption "bounded host tmpfs mount for mirror-intel scratch buffer";
      size = lib.mkOption {
        type = lib.types.str;
        default = "16G";
        description = "Bounded tmpfs size=... option. Ensure mirror.mirrorIntel.memoryMax exceeds this value to account for cgroup v2 shmem charging.";
      };
    };
    cacheSizeScanIntervalSecs = lib.mkOption {
      type = lib.types.ints.positive;
      default = if miCfg.cacheTmpfs.enable then 300 else 3600;
      defaultText = lib.literalExpression "if config.mirror.mirrorIntel.cacheTmpfs.enable then 300 else 3600";
      description = "Interval (seconds) between mirror-intel internal buffer_path size scans for Prometheus.";
    };
    cacheGc = {
      enable =
        lib.mkEnableOption "periodic stale-file and high-watermark GC for mirror-intel scratch buffer"
        // {
          default = true;
        };
      interval = lib.mkOption {
        type = lib.types.str;
        default = "3m";
        description = "Systemd timer interval between GC sweeps.";
      };
      staleAfterSeconds = lib.mkOption {
        type = lib.types.ints.positive;
        default = 480;
        description = "Unlink unreferenced buffer files whose mtime is older than this many seconds (default: download_timeout 300s + 180s margin).";
      };
      highWatermarkPercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 70;
        description = "Filesystem usage % threshold that triggers aggressive oldest-first GC of unreferenced files.";
      };
      targetWatermarkPercent = lib.mkOption {
        type = lib.types.ints.between 1 99;
        default = 50;
        description = "Filesystem usage % target for high-watermark GC reclamation.";
      };
      pressureMinAgeSeconds = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 60;
        description = "Minimum file age (seconds) before high-watermark GC may unlink an unreferenced file.";
      };
      script = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = cacheGcScript;
        description = "Packaged mirror-intel-cache-gc Python script.";
      };
    };
    cacheContainerDir = lib.mkOption {
      type = lib.types.str;
      default = "/mnt/cache";
      description = "Container mountpoint for mirror-intel cache directory.";
    };
    omniflakeWhitelist = lib.mkOption {
      type = lib.types.package;
      default = mirrorPackages.omniflake-whitelist;
      defaultText = lib.literalExpression "mirrorPackages.omniflake-whitelist";
      description = "Pre-processed omniflake allowlist mounted into mirror-intel.";
    };
    omniflakeWhitelistContainerPath = lib.mkOption {
      type = lib.types.str;
      default = "/app/omniflake-whitelist.txt";
      description = "Container path where omniflake-whitelist is mounted for mirror-intel.";
    };
    s3 = {
      name = lib.mkOption {
        type = lib.types.str;
        default = cfg.storage.s3.name;
        defaultText = lib.literalExpression "config.mirror.storage.s3.name";
      };
      bucket = lib.mkOption {
        type = lib.types.str;
        default = cfg.storage.s3.bucket;
        defaultText = lib.literalExpression "config.mirror.storage.s3.bucket";
      };
      endpoint = lib.mkOption {
        type = lib.types.str;
        default = cfg.storage.s3.endpoint;
        defaultText = lib.literalExpression "config.mirror.storage.s3.endpoint";
      };
      websiteEndpoint = lib.mkOption {
        type = lib.types.str;
        default = cfg.storage.s3.websiteEndpoint;
        defaultText = lib.literalExpression "config.mirror.storage.s3.websiteEndpoint";
      };
    };
    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = cfg.storage.s3.environmentFile;
      defaultText = lib.literalExpression "config.mirror.storage.s3.environmentFile";
      description = "Host path to S3 credentials environment file passed to mirror-intel (required when mirrorIntel.enable is true).";
    };
    extraRocketSettings = lib.mkOption {
      type = tomlFormat.type;
      default = { };
      description = "Recursive attribute-set overrides merged into generated Rocket.toml (e.g. `default.endpoints`, `default.github_release`, `default.s3_only`).";
    };
    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "15G";
    };
    generatedConfig = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = generatedConfig;
      description = "Per-host generated Rocket.toml derivation for mirror-intel.";
    };
  };

  config =
    let
      quadletBase = quadletLib.withNix2ContainerImage quadletCfg.podman mirrorImages.mirror-intel;
    in
    lib.mkIf (cfg.enable && miCfg.enable) {
      assertions = [
        {
          assertion = miCfg.environmentFile != null;
          message = "mirror.mirrorIntel.environmentFile (or mirror.storage.s3.environmentFile) must be set when mirror.mirrorIntel.enable is true.";
        }
        {
          assertion = miCfg.s3.bucket != "" && miCfg.s3.endpoint != "";
          message = "mirror.mirrorIntel.s3.bucket and mirror.mirrorIntel.s3.endpoint (or mirror.storage.s3.*) must be set when mirror.mirrorIntel.enable is true.";
        }
        {
          assertion =
            !miCfg.cacheTmpfs.enable || !(lib.hasPrefix "${cfg.storage.hostDir}/" "${miCfg.cacheDir}/");
          message = "mirror.mirrorIntel.cacheDir must not reside under mirror.storage.hostDir when cacheTmpfs is enabled.";
        }
        {
          assertion = miCfg.cacheGc.targetWatermarkPercent < miCfg.cacheGc.highWatermarkPercent;
          message = "mirror.mirrorIntel.cacheGc.targetWatermarkPercent must be strictly less than highWatermarkPercent.";
        }
      ];

      systemd.tmpfiles.rules = lib.optional miCfg.cacheTmpfs.enable "d ${miCfg.cacheDir} 0700 root root -";

      systemd.mounts = lib.optional miCfg.cacheTmpfs.enable {
        description = "Bounded tmpfs scratch buffer for mirror-intel";
        what = "tmpfs";
        where = miCfg.cacheDir;
        type = "tmpfs";
        options = "mode=0700,size=${miCfg.cacheTmpfs.size},nosuid,nodev,noexec";
        wantedBy = [ "system-manager.target" ];
      };

      virtualisation.quadlet.containers.mirror-intel = {
        unitConfig =
          lib.optionalAttrs (config.runtimeFiles.readyUnits != [ ]) {
            After = config.runtimeFiles.readyUnits;
            Wants = config.runtimeFiles.readyUnits;
          }
          // lib.optionalAttrs miCfg.cacheTmpfs.enable {
            RequiresMountsFor = [ miCfg.cacheDir ];
          };
        containerConfig = quadletBase.containerConfig // {
          ContainerName = containerName;
          Network = [ nets.ipv6-service-net.ref ];
          NetworkAlias = [ "mirror-intel" ];
          AddHost = extraAddHosts;
          EnvironmentFile = [ miCfg.environmentFile ];
          Environment = {
            RUST_LOG = "info";
            ROCKET_TOML_PATH = "/app/Rocket.toml";
          };
          Volume = [
            "${miCfg.generatedConfig}:/app/Rocket.toml:ro"
            "${miCfg.omniflakeWhitelist}:${miCfg.omniflakeWhitelistContainerPath}:ro"
            "${cfg.gaiConf}:/etc/gai.conf:ro"
            "${miCfg.cacheDir}:${miCfg.cacheContainerDir}"
            "${cfg.storage.hostDir}:${cfg.storage.containerDir}:ro"
          ];
          Ulimit = quadletLib.defaultUlimits;
          LogDriver = "journald";
        };
        serviceConfig = {
          ExecStartPre =
            quadletBase.serviceConfig.ExecStartPre ++ lib.optional miCfg.cacheGc.enable "${startupCleanScript}";
          Restart = "always";
        }
        // quadletLib.mkMemLimits { memoryMax = miCfg.memoryMax; };
      };

      systemd.services.mirror-intel-cache-gc = lib.mkIf miCfg.cacheGc.enable {
        description = "Reclaim leaked mirror-intel scratch buffer files";
        shipLogs = true;
        after = [ "mirror-intel.service" ];
        unitConfig = lib.optionalAttrs miCfg.cacheTmpfs.enable {
          RequiresMountsFor = [ miCfg.cacheDir ];
        };
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.concatStringsSep " " (
            [
              "${cacheGcScript}"
              "--cache-dir"
              (lib.escapeShellArg miCfg.cacheDir)
              "--container-name"
              (lib.escapeShellArg containerName)
              "--container-cache-dir"
              (lib.escapeShellArg miCfg.cacheContainerDir)
              "--podman-bin"
              (lib.escapeShellArg (lib.getExe quadletCfg.podman))
              "--stale-after"
              (toString miCfg.cacheGc.staleAfterSeconds)
              "--high-watermark-pct"
              (toString miCfg.cacheGc.highWatermarkPercent)
              "--target-watermark-pct"
              (toString miCfg.cacheGc.targetWatermarkPercent)
              "--pressure-min-age"
              (toString miCfg.cacheGc.pressureMinAgeSeconds)
            ]
            ++ lib.optional miCfg.cacheTmpfs.enable "--require-mount"
          );
        };
      };

      systemd.timers.mirror-intel-cache-gc = lib.mkIf miCfg.cacheGc.enable {
        description = "Periodically reclaim leaked mirror-intel scratch buffer files";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "2m";
          OnUnitActiveSec = miCfg.cacheGc.interval;
          RandomizedDelaySec = "15s";
          Unit = "mirror-intel-cache-gc.service";
        };
      };
    };
}
