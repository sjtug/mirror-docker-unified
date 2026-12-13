# Native systemd Vector log shipper forwarding mirror service journald logs,
# Caddy WAF logs, and Caddy HTTP access logs directly to the central monitoring receiver over mTLS.
#
# Replaces legacy `logspout` + `podman.socket` and the broken `xray` tunnel.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mirror;
  lsCfg = cfg.logShipper;

  quadletUnits = lib.mapAttrsToList (_: c: c.serviceName) (
    lib.filterAttrs (_: c: c.shipLogs) config.virtualisation.quadlet.containers
  );

  systemdUnits = lib.mapAttrsToList (name: _: "${name}.service") (
    lib.filterAttrs (name: s: s.shipLogs && name != "mirror-log-shipper") config.systemd.services
  );

  journaldUnits = lib.sort builtins.lessThan (
    lib.unique (quadletUnits ++ systemdUnits ++ lsCfg.extraJournaldUnits)
  );

  mkShipperConfigJson =
    {
      address,
      serverName ? lsCfg.serverName,
      dataDir ? lsCfg.dataDir,
      journalctlPath ? lsCfg.journalctlPath,
      caFile,
      crtFile,
      keyFile,
    }:
    builtins.toJSON {
      data_dir = dataDir;
      timezone = "UTC";

      sources = {
        journald = {
          type = "journald";
          journalctl_path = journalctlPath;
          since_now = true;
          include_units = journaldUnits;
        };

        sisyphus_sync_journald = {
          type = "journald";
          journalctl_path = journalctlPath;
          since_now = true;
          include_matches = {
            _SYSTEMD_SLICE = [ cfg.sisyphus.syncSlice ];
          };
        };

        caddy_waf = {
          type = "file";
          include = [ cfg.caddy.wafLogHostGlob ];
          read_from = "beginning";
          max_line_bytes = 262144;
          glob_minimum_cooldown_ms = 1000;
        };

        caddy_access = {
          type = "file";
          include = [ cfg.caddy.accessLogHostGlob ];
          read_from = "end";
          max_line_bytes = 262144;
          glob_minimum_cooldown_ms = 1000;
        };
      };

      transforms = {
        normalize_journald = {
          type = "remap";
          inputs = [ "journald" ];
          source = ''
            unit = to_string(._SYSTEMD_UNIT) ?? to_string(.SYSTEMD_UNIT) ?? "unknown"
            service = replace(unit, r'\.service$', "")
            if service == "" {
              service = "unknown"
            }

            prio = to_int(.PRIORITY) ?? 6
            level = if prio <= 3 {
              "error"
            } else if prio == 4 {
              "warn"
            } else if prio <= 6 {
              "info"
            } else {
              "debug"
            }

            job = if service == "rsync-gateway" {
              "rsync-gateway"
            } else {
              "mirror-services"
            }

            msg = to_string(.message) ?? encode_json(.)
            inv = to_string(._SYSTEMD_INVOCATION_ID) ?? ""
            ts = .timestamp

            . = {
              "timestamp": ts,
              "message": msg,
              "host": "${cfg.hostLabel}",
              "job": job,
              "service": service,
              "unit": unit,
              "invocation_id": inv,
              "level": level,
            }
          '';
        };

        normalize_sisyphus_sync_journald = {
          type = "remap";
          inputs = [ "sisyphus_sync_journald" ];
          source = ''
            unit = to_string(._SYSTEMD_UNIT) ?? to_string(.SYSTEMD_UNIT) ?? ""
            parsed, err = parse_regex(unit, r'^[^@]+@(?P<inst>.+)\.service$')
            worker = if err == null {
              inst = string(parsed.inst) ?? ""
              tokens = parse_regex_all(inst, r'(?P<tok>_x[0-9a-fA-F]{2}|_s|__|[^_]+|_)') ?? []
              parts = map_values(tokens) -> |m| {
                t = string(m.tok) ?? ""
                if t == "__" {
                  "%5F"
                } else if t == "_s" {
                  "%2F"
                } else if starts_with(t, "_x") {
                  "%" + (slice(t, 2) ?? "")
                } else {
                  replace(t, "%", "%25")
                }
              }
              decode_percent(join(parts, "") ?? inst)
            } else {
              "unknown"
            }

            prio = to_int(.PRIORITY) ?? 6
            level = if prio <= 3 {
              "error"
            } else if prio == 4 {
              "warn"
            } else if prio <= 6 {
              "info"
            } else {
              "debug"
            }

            raw_msg = to_string(.message) ?? encode_json(.)
            inv = to_string(._SYSTEMD_INVOCATION_ID) ?? ""
            ts = .timestamp

            . = {
              "timestamp": ts,
              "message": raw_msg,
              "host": "${cfg.hostLabel}",
              "job": "mirror-services",
              "service": "sisyphus-sync",
              "worker": worker,
              "unit": unit,
              "invocation_id": inv,
              "level": level,
            }
          '';
        };

        normalize_caddy_waf = {
          type = "remap";
          inputs = [ "caddy_waf" ];
          source = ''
            raw = to_string(.message) ?? ""
            parsed, err = parse_json(raw)
            sev = if err == null && is_object(parsed) {
              downcase(to_string(parsed.severity) ?? to_string(parsed.level) ?? "warn")
            } else {
              "warn"
            }
            level = if includes(["error", "err", "crit", "critical", "alert", "emerg"], sev) {
              "error"
            } else if includes(["warn", "warning"], sev) {
              "warn"
            } else if sev == "debug" {
              "debug"
            } else {
              "info"
            }
            ts = .timestamp

            . = {
              "timestamp": ts,
              "message": raw,
              "host": "${cfg.hostLabel}",
              "job": "caddy-waf",
              "service": "caddy-waf",
              "level": level,
            }
          '';
        };

        normalize_caddy_access = {
          type = "remap";
          inputs = [ "caddy_access" ];
          source = ''
            raw = to_string(.message) ?? ""
            parsed, err = parse_json(raw)
            status = if err == null && is_object(parsed) {
              to_int(parsed.status) ?? 200
            } else {
              0
            }
            level = if status >= 500 {
              "error"
            } else if status >= 400 || status == 0 {
              "warn"
            } else {
              "info"
            }
            ts = .timestamp

            . = {
              "timestamp": ts,
              "message": raw,
              "host": "${cfg.hostLabel}",
              "job": "caddy-access",
              "service": "caddy",
              "level": level,
            }
          '';
        };
      };

      sinks.to_g_storage = {
        type = "vector";
        inputs = [
          "normalize_journald"
          "normalize_sisyphus_sync_journald"
          "normalize_caddy_waf"
          "normalize_caddy_access"
        ];
        inherit address;
        compression = "gzip";
        healthcheck.enabled = false;
        acknowledgements.enabled = true;
        buffer =
          if lsCfg.bufferType == "memory" then
            {
              type = "memory";
              max_events = lsCfg.memoryBufferMaxEvents;
              when_full = "drop_newest";
            }
          else
            {
              type = "disk";
              max_size = lsCfg.diskBufferMaxBytes;
              when_full = "drop_newest";
            };
        tls = {
          enabled = true;
          ca_file = caFile;
          crt_file = crtFile;
          key_file = keyFile;
          server_name = serverName;
          verify_certificate = true;
          verify_hostname = true;
        };
      };
    };

  dummyTlsFixture = pkgs.writeText "mirror-log-shipper-dummy-tls.pem" "dummy\n";

  validationConfig = pkgs.writeText "mirror-log-shipper-${cfg.site}-check.json" (mkShipperConfigJson {
    address = "https://127.0.0.1:5105";
    dataDir = "/tmp";
    journalctlPath = pkgs.runtimeShell;
    caFile = "${dummyTlsFixture}";
    crtFile = "${dummyTlsFixture}";
    keyFile = "${dummyTlsFixture}";
  });
in
{
  options.mirror.logShipper = {
    enable = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Enable native Vector log shipping (journald, Caddy WAF, Caddy access) to the central monitoring receiver over mTLS.";
    };

    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.vector;
      defaultText = lib.literalExpression "pkgs.vector";
      description = "Vector package used by mirror-log-shipper.service.";
    };

    journalctlPath = lib.mkOption {
      type = lib.types.str;
      default = "/usr/bin/journalctl";
      description = "Path to the journalctl binary used by Vector's journald sources. Defaults to the host `/usr/bin/journalctl` because system-manager's `systemd-minimal` omits ZSTD/LZ4/XZ journal decompression.";
    };

    dataDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/log-shipper";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/log-shipper"'';
      description = "Host directory for Vector checkpoints and disk buffer.";
    };

    serverName = lib.mkOption {
      type = lib.types.str;
      default = "monitor.internal";
      description = "TLS server name (SAN) verified against the central log receiver's mTLS certificate.";
    };

    bufferType = lib.mkOption {
      type = lib.types.enum [
        "memory"
        "disk"
      ];
      default = "memory";
      description = "Vector buffer type for central log shipping (`memory` avoids root-disk write amplification; `disk` persists across outages).";
    };

    memoryBufferMaxEvents = lib.mkOption {
      type = lib.types.ints.positive;
      default = 65536;
      description = "Maximum buffered events when `bufferType = \"memory\"`.";
    };

    diskBufferMaxBytes = lib.mkOption {
      type = lib.types.int;
      default = 2147483648;
      description = "Maximum on-disk buffer size (bytes) for central log shipping when `bufferType = \"disk\"` (default 2 GiB).";
    };

    extraJournaldUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
      description = "Additional systemd units to collect from journald.";
    };

    configFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Runtime host path to the rendered Vector shipper config file.";
    };

    renderConfig = lib.mkOption {
      type = lib.types.functionTo lib.types.str;
      readOnly = true;
      default = mkShipperConfigJson;
      description = "Pure renderer producing mirror-log-shipper Vector JSON config for runtime template providers.";
    };

    generatedConfig = lib.mkOption {
      type = lib.types.path;
      readOnly = true;
      default = validationConfig;
      description = "Fixture-rendered Vector configuration for offline `vector validate` checks.";
    };
  };

  config = lib.mkIf (cfg.enable && lsCfg.enable) {
    assertions = [
      {
        assertion = lsCfg.configFile != null;
        message = "mirror.logShipper.configFile must be set when mirror.logShipper.enable is true.";
      }
    ];

    systemd.tmpfiles.rules = [
      "d ${lsCfg.dataDir} 0750 root root -"
    ];

    systemd.services.mirror-log-shipper = {
      description = "Mirror log shipper to central ClickHouse (Vector over mTLS)";
      wantedBy = [ "system-manager.target" ];
      after = [ "network-online.target" ] ++ config.runtimeFiles.readyUnits;
      wants = [ "network-online.target" ] ++ config.runtimeFiles.readyUnits;
      serviceConfig = {
        Type = "simple";
        ExecStart = "${lib.getExe lsCfg.package} --config ${lsCfg.configFile}";
        Restart = "always";
        RestartSec = "5s";
        LimitNOFILE = 65536;
        MemoryMax = "1G";
        PrivateTmp = true;
        ProtectHome = true;
      };
    };
  };
}
