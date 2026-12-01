# Native host Sisyphus sync scheduler (`sisyphus.service`) + Quadlet-generated
# per-job sync worker template (`sisyphus-sync@.service`) + shared `sisyphus-sync.slice`.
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
  sCfg = cfg.sisyphus;
  quadletCfg = config.virtualisation.quadlet;
  quadletLib = nixLib.quadlet { inherit lib pkgs; };
  nets = quadletCfg.networks;
  vols = quadletCfg.volumes;
  mihomoCfg = config.services.mihomo;
  mihomoEnabled = mihomoCfg.enable && mihomoCfg.podmanBindAddress != null;
  mihomoHosts = lib.optionals mihomoEnabled [
    "mihomo:${mihomoCfg.podmanBindAddress}"
    "clash:${mihomoCfg.podmanBindAddress}"
  ];
  extraAddHosts = lib.concatLists (
    lib.mapAttrsToList (host: ips: map (ip: "${host}:${ip}") ips) cfg.extraHosts
  );
  syncTemplateAddHosts = mihomoHosts ++ extraAddHosts;
  noProxyValue = lib.concatStringsSep "," (lib.unique cfg.proxyBypassHosts);
  syncTemplateEnvs = [
    "RUST_LOG=info"
    "MIRROR_CLONE_SITE=${cfg.domain}"
    "NO_PROXY=${noProxyValue}"
    "no_proxy=${noProxyValue}"
  ]
  ++ lib.optionals mihomoEnabled [
    # Proxy git fetches from https://github.com via mihomo without affecting
    # direct pushes to https://git.sjtu.edu.cn or non-GitHub git upstreams.
    "GIT_CONFIG_COUNT=1"
    "GIT_CONFIG_KEY_0=http.https://github.com.proxy"
    "GIT_CONFIG_VALUE_0=http://mihomo:${toString mihomoCfg.httpPort}"
  ];

  workerImageLoader = quadletLib.mkNix2ContainerLoad quadletCfg.podman mirrorImages.sisyphus;

  # Seed sisyphus's checkpoint from legacy lug on first cutover so existing
  # sync timestamps are preserved without triggering a resync storm.
  migrateLegacyCheckpoint = pkgs.writeShellScript "sisyphus-migrate-checkpoint" ''
    set -euo pipefail
    dst=${lib.escapeShellArg "${cfg.dataDir}/sisyphus/checkpoint.json"}
    src=${lib.escapeShellArg "${cfg.dataDir}/lug/checkpoint.json"}
    if [ ! -e "$dst" ] && [ -f "$src" ]; then
      cp -a "$src" "$dst"
    fi
  '';

  syncTemplateVolumes = [
    "${sCfg.workerScriptDir}:/worker-script:ro"
    "${vols.mirrorz.ref}:/mirrorz"
    "${cfg.gaiConf}:/etc/gai.conf:ro"
    "${sCfg.configFile}:/config.toml:ro"
    "${cfg.storage.hostDir}:${cfg.storage.containerDir}"
  ]
  ++
    lib.optional (cfg.secrets.gitCredentials != null)
      "${config.sops.secrets."mirror/git-credentials".path}:/root/.git-credentials:ro"
  ++
    lib.optional (cfg.secrets.lugSecretsSh != null)
      "${config.sops.secrets."mirror/lug-secrets.sh".path}:/root/lug-secrets.sh:ro"
  ++
    lib.optional (cfg.secrets.mirrorIntelEnv != null)
      "${config.sops.secrets."mirror/mirror-intel.env".path}:/secrets_s3:ro"
  ++
    lib.optional (cfg.secrets.pgEnv != null)
      "${config.sops.secrets."mirror/pg.env".path}:/secrets_pg:ro"
  ++
    lib.optional (cfg.secrets.gcpCredentials != null)
      "${
        config.sops.secrets."mirror/gcp-credentials".path
      }:/secrets_gcp/${cfg.secrets.gcpCredentials.containerFilename}:ro"
  ++ lib.mapAttrsToList (siteName: path: "${path}:/config.${siteName}.toml:ro") sCfg.siteConfigs
  ++ lib.mapAttrsToList (
    name: _: "${config.sops.secrets."mirror/ssh/${name}".path}:/secrets_ssh/${name}:ro"
  ) cfg.secrets.sshKeys
  ++ sCfg.extraVolumes;

  syncTemplateEnvFiles = lib.optional (
    cfg.secrets.mirrorCloneEnv != null
  ) config.sops.secrets."mirror/mirror-clone.env".path;

  templateBase = lib.removeSuffix ".service" sCfg.syncUnitTemplate;
  templateContainerFilename = "${templateBase}.container";

  renderKeyValues = key: values: lib.concatMapStrings (v: "${key}=${v}\n") values;

  afterWantsUnits = [
    "sops-install-secrets.service"
  ]
  ++ lib.optional mihomoCfg.enable "mihomo.service";

  syncTemplateText = ''
    [Unit]
    Description=Sisyphus sync job for %i
    ${renderKeyValues "After" afterWantsUnits}${renderKeyValues "Wants" afterWantsUnits}
    [Container]
    Image=${quadletLib.mkNix2ContainerRef mirrorImages.sisyphus}
    AutoUpdate=disabled
    ContainerName=${cfg.site}-sisyphus-sync-%i
    RunInit=true
    StopTimeout=30
    Exec=exec -c /config.toml --instance %i
    ${
      renderKeyValues "Network" [
        nets.ipv6-service-net.ref
        nets.proxy-net.ref
        nets.redis-net.ref
        nets.postgres-net.ref
      ]
    }${renderKeyValues "AddHost" syncTemplateAddHosts}${renderKeyValues "Volume" syncTemplateVolumes}Tmpfs=/var/cache
    ${renderKeyValues "EnvironmentFile" syncTemplateEnvFiles}${
      renderKeyValues "Environment" (map (e: ''"${e}"'') syncTemplateEnvs)
    }${renderKeyValues "Ulimit" quadletLib.defaultUlimits}LogDriver=journald

    [Service]
    Slice=${sCfg.syncSlice}
    Restart=no
    # Podman `conmon` reports container SIGTERM termination (during `systemctl stop`)
    # as normal exit code 143 (128+15) rather than `killed/SIGTERM`. Marking 143 as a
    # clean stop exit keeps `systemctl --failed` clean and lets `sisyphus record` see
    # `SERVICE_RESULT=success` + `EXIT_STATUS=143` -> outcome `canceled` (not `fail`).
    SuccessExitStatus=143
    TimeoutStartSec=300
    TimeoutStopSec=60
    ExecStartPre=${workerImageLoader}
    ExecStopPost=-${lib.getExe sCfg.package} record --runs-dir ${sCfg.runsDir} --unit %n %i
    CPUAccounting=true
    MemoryAccounting=true
    IOAccounting=true
    TasksAccounting=true
  '';

  sliceLimits =
    lib.optionalAttrs (sCfg.memoryMax != null) (
      quadletLib.mkMemLimits {
        memoryMax = sCfg.memoryMax;
        disableSwap = sCfg.disableSwap;
      }
    )
    // lib.optionalAttrs (sCfg.ioWeight != null) {
      IOWeight = toString sCfg.ioWeight;
    };

  sliceIoWriteLimits = map (v: "IOWriteBandwidthMax=${v}\n") sCfg.ioWriteBandwidthMax;

  syncSliceText = ''
    [Unit]
    Description=Sisyphus sync worker jobs slice

    [Slice]
    CPUAccounting=true
    MemoryAccounting=true
    IOAccounting=true
    TasksAccounting=true
    ${
      lib.concatStrings (lib.mapAttrsToList (k: v: "${k}=${v}\n") sliceLimits)
    }${lib.concatStrings sliceIoWriteLimits}'';

  referencedQuadletObjects = [
    nets.ipv6-service-net
    nets.proxy-net
    nets.redis-net
    nets.postgres-net
    vols.mirrorz
  ];

  # Run Podman's `quadlet` generator at Nix build time in an isolated temporary
  # directory so it resolves network/volume references cleanly, then install
  # ONLY the template `.service` and shared `.slice` into `$out/lib/systemd/system/`.
  # Packaging both via `systemd.packages` (never `systemd.slices` or
  # `virtualisation.quadlet.containers`) keeps them out of system-manager's
  # `services.json`, so deployments never interrupt running sync jobs.
  syncTemplatePackage =
    let
      unitDirs = [
        (pkgs.writeTextDir templateContainerFilename syncTemplateText)
      ]
      ++ map (obj: pkgs.writeTextDir obj.ref obj.text) referencedQuadletObjects;
    in
    pkgs.runCommand "sisyphus-sync-systemd-units-${cfg.site}"
      {
        QUADLET_UNIT_DIRS = lib.concatStringsSep ":" unitDirs;
        PODMAN = lib.getExe quadletCfg.podman;
      }
      ''
        set -euo pipefail
        tmpdir=$(mktemp -d)
        ${lib.getExe quadletCfg.package} "$tmpdir"

        if [ ! -f "$tmpdir/${sCfg.syncUnitTemplate}" ]; then
          echo "quadlet: did not emit ${sCfg.syncUnitTemplate}" >&2
          ls -la "$tmpdir" >&2
          exit 1
        fi

        install -Dm644 "$tmpdir/${sCfg.syncUnitTemplate}" "$out/lib/systemd/system/${sCfg.syncUnitTemplate}"
        install -Dm644 ${pkgs.writeText sCfg.syncSlice syncSliceText} "$out/lib/systemd/system/${sCfg.syncSlice}"
      '';
in
{
  options.mirror.sisyphus = {
    package = lib.mkOption {
      type = lib.types.package;
      default = mirrorPackages.sisyphus;
      description = "Host Rust Sisyphus package providing the scheduler (`sisyphus`), `sisyphus record`, and `sisyphus ctl`.";
    };
    configFile = lib.mkOption {
      type = lib.types.path;
      description = "Path to this host's canonical Sisyphus config.toml.";
    };
    siteConfigs = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      description = "Per-site Sisyphus config files mounted at /config.<site>.toml inside sync worker containers (used by worker-script/mirrorz.sh).";
    };
    workerScriptDir = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "sisyphus/worker-script";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "sisyphus/worker-script"'';
      description = "Path to the shared sisyphus worker-script directory.";
    };
    memoryMax = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional aggregate systemd MemoryMax applied to `sisyphus-sync.slice` (never per worker instance). Null disables slice-level capping so per-job rlimit_mem and the scheduler govern memory.";
    };
    disableSwap = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "When `memoryMax` is set on `sisyphus-sync.slice`, also set `MemorySwapMax=0`.";
    };
    ioWeight = lib.mkOption {
      type = lib.types.nullOr (lib.types.ints.between 1 10000);
      default = null;
      description = "Optional cgroup v2 `IOWeight` (1-10000, default 100) applied to `sisyphus-sync.slice` to deprioritize sync I/O relative to serving services.";
    };
    ioWriteBandwidthMax = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Optional list of systemd `IOWriteBandwidthMax` entries (e.g. `\"/dev/mapper/data55T 60M\"`) applied to `sisyphus-sync.slice`.";
    };
    extraVolumes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Optional extra volume bind mounts for `sisyphus-sync@.service` worker containers.";
    };
    hostBindAddress = lib.mkOption {
      type = lib.types.str;
      default = "172.31.0.1";
      description = "Bridge-facing host address on `host-monitor-net` bound by Sisyphus's public summary API and Prometheus exporter (using IP_FREEBIND).";
    };
    apiPort = lib.mkOption {
      type = lib.types.port;
      default = 7001;
      description = "TCP port for Sisyphus's public read-only summary API (`GET /sisyphus/v1/manager/summary` and legacy `/lug/v1/manager/summary`).";
    };
    exporterPort = lib.mkOption {
      type = lib.types.port;
      default = 8081;
      description = "TCP port for Sisyphus's Prometheus metrics exporter.";
    };
    unixSocket = lib.mkOption {
      type = lib.types.str;
      default = "/run/sisyphus/sisyphus.sock";
      description = "Root-owned `0600` Unix domain socket serving Sisyphus's admin API (`sisyphus ctl`).";
    };
    runsDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/sisyphus/runs";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/sisyphus/runs"'';
      description = "Host directory for durable JSON completion records written by `sisyphus record` in `ExecStopPost=`.";
    };
    syncSlice = lib.mkOption {
      type = lib.types.str;
      default = "sisyphus-sync.slice";
      description = "Shared systemd slice housing all `sisyphus-sync@*.service` worker units.";
    };
    syncUnitTemplate = lib.mkOption {
      type = lib.types.str;
      default = "sisyphus-sync@.service";
      description = "Literal systemd service template name for sync workers (must end with `@.service` and contain no `%` specifier).";
    };
    syncTemplateVolumes = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      default = syncTemplateVolumes;
      description = "Resolved list of volume bind mounts embedded in `sisyphus-sync@.container`.";
    };
    syncTemplatePackage = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = syncTemplatePackage;
      description = "Derivation packaging the Quadlet-generated `sisyphus-sync@.service` and `sisyphus-sync.slice` for `systemd.packages`.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion =
          lib.hasSuffix "@.service" sCfg.syncUnitTemplate && !(lib.hasInfix "%" sCfg.syncUnitTemplate);
        message = "mirror.sisyphus.syncUnitTemplate (${sCfg.syncUnitTemplate}) must end with `@.service` and contain no `%` specifier.";
      }
      {
        assertion = lib.hasSuffix ".slice" sCfg.syncSlice;
        message = "mirror.sisyphus.syncSlice (${sCfg.syncSlice}) must end with `.slice`.";
      }
    ];

    environment.systemPackages = [ sCfg.package ];

    environment.etc."sisyphus/config.toml" = {
      replaceExisting = true;
      source = sCfg.configFile;
    };

    systemd.tmpfiles.rules = [
      "d /etc/sisyphus 0755 root root -"
      "d ${cfg.dataDir}/sisyphus 0755 root root -"
      "d ${sCfg.runsDir} 0750 root root -"
    ];

    systemd.packages = [ syncTemplatePackage ];

    # Non-blocking async pre-loader so deployments refresh `mirrorImages.sisyphus`
    # into rootful Podman storage without hitting system-manager's 30s
    # activation timeout or delaying `sisyphus.service` restart.
    systemd.services.sisyphus-worker-image = {
      description = "Preload Sisyphus sync worker container image into rootful Podman storage";
      wantedBy = [ "system-manager.target" ];
      after = [ "network-online.target" ];
      serviceConfig = {
        Type = "simple";
        ExecStart = "${workerImageLoader}";
      };
    };

    # Native host Sisyphus scheduling daemon. Intentionally omits `ExecReload=` so
    # `system-manager` cleanly restarts it (~50ms) on binary/config changes
    # while leaving running `sisyphus-sync@*.service` jobs untouched.
    systemd.services.sisyphus = {
      description = "SJTUG Sisyphus mirror synchronization scheduler";
      shipLogs = true;
      wantedBy = [ "system-manager.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      serviceConfig = {
        Type = "notify";
        ExecStartPre = "${migrateLegacyCheckpoint}";
        ExecStart = lib.concatStringsSep " " [
          (lib.getExe sCfg.package)
          "-c"
          "${sCfg.configFile}"
          "--checkpoint"
          "${cfg.dataDir}/sisyphus/checkpoint.json"
          "--backend"
          "systemd"
          "--systemd-template"
          sCfg.syncUnitTemplate
          "--systemd-slice"
          sCfg.syncSlice
          "--runs-dir"
          sCfg.runsDir
          "--public-api-listen"
          "${sCfg.hostBindAddress}:${toString sCfg.apiPort}"
          "--admin-unix-socket"
          sCfg.unixSocket
          "--metrics-listen"
          "127.0.0.1:${toString sCfg.exporterPort},${sCfg.hostBindAddress}:${toString sCfg.exporterPort}"
        ];
        RuntimeDirectory = "sisyphus";
        RuntimeDirectoryMode = "0700";
        Restart = "always";
        RestartSec = "3s";
        TimeoutStopSec = 15;
        MemoryMax = "512M";
      };
    };
  };
}
