# Declarative Nix daemon overrides (`/etc/nix/nix.custom.conf`) and scheduled
# store maintenance powered by `Mic92/fast-nix-gc` (`fast-nix-gc` +
# `fast-nix-optimise`) across all system-manager managed hosts.
#
# Why a custom system-manager wrapper around upstream `nix/service-options.nix`
# instead of `inputs.fast-nix-gc.nixosModules.default`:
#   - Upstream `nix/module.nix` asserts `config.nix.enable` (which overwrites
#     `/etc/nix/nix.conf`, incompatible with Determinate Nix hosts)
#     and references NixOS-only `config.nix.{gc,optimise}.automatic`.
#   - Importing upstream `nix/service-options.nix` preserves the exact upstream
#     `services.fast-nix-gc` / `services.fast-nix-optimise` option schema while
#     generating native `system-manager` units with idle CPU/I/O scheduling,
#     centralized ClickHouse log shipping, and Prometheus metric refreshes.
{
  config,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.services.nixMaintenance;
  cfgGc = config.services.fast-nix-gc;
  cfgOpt = config.services.fast-nix-optimise;

  nixConfFormat = pkgs.formats.nixConf {
    package = pkgs.nix;
    checkAllErrors = true;
    checkConfig = true;
    inherit (pkgs.nix) version;
  };

  daemonSettings = {
    allowed-users = cfg.daemonConfig.allowedUsers;
    trusted-users = cfg.daemonConfig.trustedUsers;
    experimental-features = [
      "nix-command"
      "flakes"
      "recursive-nix"
      "ca-derivations"
      "dynamic-derivations"
    ];
    flake-registry = "";
    auto-optimise-store = false;
    keep-outputs = false;
    keep-derivations = false;
    min-free = cfg.daemonConfig.minFreeBytes;
    max-free = cfg.daemonConfig.maxFreeBytes;
    max-jobs = cfg.daemonConfig.maxJobs;
    require-sigs = true;
    connect-timeout = 5;
    stalled-download-timeout = 30;
    fallback = true;
    substituters = cfg.daemonConfig.substituters;
    trusted-public-keys = cfg.daemonConfig.trustedPublicKeys;
  }
  // cfg.daemonConfig.extraSettings;

  nixCustomConf = nixConfFormat.generate "nix.custom.conf" daemonSettings;

  daemonReloadScript = pkgs.writeShellScript "nix-daemon-config-reload" ''
    set -euo pipefail
    # Config store path trigger: ${nixCustomConf}
    export PATH="/usr/bin:/bin:$PATH"
    if systemctl is-active --quiet nix-daemon.service 2>/dev/null; then
      systemctl try-restart nix-daemon.service || true
    fi
  '';

  metricsUnit = config.services.nixStoreMetrics.serviceName;

  refreshMetricsScript = pkgs.writeShellScript "nix-store-refresh-metrics" ''
    export PATH="/usr/bin:/bin:$PATH"
    if [ "''${SERVICE_RESULT:-success}" = "success" ] \
      && systemctl cat ${lib.escapeShellArg metricsUnit} >/dev/null 2>&1; then
      systemctl start --no-block ${lib.escapeShellArg metricsUnit} || true
    fi
  '';
in
{
  imports = [
    "${inputs.fast-nix-gc}/nix/service-options.nix"
  ];

  options = {
    services.fast-nix-gc = {
      dates = lib.mkOption {
        type = with lib.types; either singleLineStr (listOf str);
        apply = lib.toList;
        default = [ "03:40" ];
        example = "weekly";
        description = "Systemd calendar schedule (`OnCalendar`) for `fast-nix-gc.timer`.";
      };

      randomizedDelaySec = lib.mkOption {
        type = lib.types.singleLineStr;
        default = "20min";
        example = "45min";
        description = "Randomized delay before each scheduled `fast-nix-gc` run.";
      };

      persistent = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Run `fast-nix-gc` on next boot if a scheduled run was missed.";
      };
    };

    services.fast-nix-optimise = {
      dates = lib.mkOption {
        type = with lib.types; either singleLineStr (listOf str);
        apply = lib.toList;
        default = [ "04:30" ];
        example = "weekly";
        description = "Systemd calendar schedule (`OnCalendar`) for `fast-nix-optimise.timer`.";
      };

      randomizedDelaySec = lib.mkOption {
        type = lib.types.singleLineStr;
        default = "30min";
        example = "45min";
        description = "Randomized delay before each scheduled `fast-nix-optimise` run.";
      };

      persistent = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Run `fast-nix-optimise` on next boot if a scheduled run was missed.";
      };
    };

    services.nixMaintenance = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Enable declarative Nix daemon configuration, `fast-nix-gc`, and `fast-nix-optimise` defaults.";
      };

      daemonConfig = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = true;
          description = "Manage /etc/nix/nix.custom.conf (disabling synchronous auto-optimise-store and setting min-free/max-free watermarks).";
        };

        allowedUsers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "root"
            "@sudo"
            "@wheel"
          ];
          description = "Users and groups allowed to connect to nix-daemon.";
        };

        trustedUsers = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "root"
            "@sudo"
            "@wheel"
          ];
          description = "Users and groups trusted by nix-daemon.";
        };

        substituters = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [ "https://cache.nixos.org?priority=40" ];
          description = "Binary cache substituters written to /etc/nix/nix.custom.conf.";
        };

        trustedPublicKeys = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
          ];
          description = "Trusted binary cache public keys.";
        };

        maxJobs = lib.mkOption {
          type = lib.types.either lib.types.ints.positive (lib.types.enum [ "auto" ]);
          default = 4;
          description = "Maximum concurrent local Nix build jobs (`max-jobs`).";
        };

        minFreeBytes = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 5368709120; # 5 GiB
          description = "Free-space low watermark (`min-free`) triggering automatic nix-daemon GC during builds or copies.";
        };

        maxFreeBytes = lib.mkOption {
          type = lib.types.ints.unsigned;
          default = 16106127360; # 15 GiB
          description = "Target free space (`max-free`) when automatic watermark GC runs.";
        };

        extraSettings = lib.mkOption {
          type = lib.types.attrsOf lib.types.anything;
          default = { };
          description = "Additional key-value settings merged into /etc/nix/nix.custom.conf.";
        };
      };
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      assertions = [
        {
          assertion = cfg.daemonConfig.minFreeBytes <= cfg.daemonConfig.maxFreeBytes;
          message = "services.nixMaintenance.daemonConfig.minFreeBytes must be <= maxFreeBytes.";
        }
      ];

      services.fast-nix-gc = {
        enable = lib.mkDefault true;
        automatic = lib.mkDefault true;
        package = lib.mkDefault inputs.fast-nix-gc.packages.${pkgs.stdenv.hostPlatform.system}.default;
        deleteOlderThan = lib.mkDefault "14d";
        keepRecent = lib.mkDefault "1d";
      };

      services.fast-nix-optimise = {
        enable = lib.mkDefault true;
        automatic = lib.mkDefault true;
        jobs = lib.mkDefault 2;
      };

      environment.systemPackages = [
        cfgGc.package
      ];

      environment.etc = lib.mkIf cfg.daemonConfig.enable {
        "nix/nix.custom.conf" = {
          replaceExisting = true;
          source = nixCustomConf;
        };
      };

      systemd.services.nix-daemon-config-reload = lib.mkIf cfg.daemonConfig.enable {
        description = "Reload host nix-daemon when /etc/nix/nix.custom.conf changes";
        wantedBy = [ "system-manager.target" ];
        serviceConfig = {
          Type = "oneshot";
          RemainAfterExit = true;
          ExecStart = "${daemonReloadScript}";
        };
      };
    })

    (lib.mkIf cfgGc.enable {
      systemd.services.fast-nix-gc = {
        description = "Fast Nix Garbage Collector";
        shipLogs = true;
        restartIfChanged = false;
        # Prefer the host's installed `nix` ahead of `pkgs.nix` so `nix config show`
        # handles Determinate Nix keys without unknown-setting warnings.
        path = [
          "/nix/var/nix/profiles/default"
          pkgs.nix
        ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.escapeShellArgs cfgGc.argv;
          TimeoutStartSec = "2h";
          Nice = 19;
          CPUSchedulingPolicy = "idle";
          IOSchedulingClass = "idle";
        }
        // lib.optionalAttrs config.services.nixStoreMetrics.enable {
          ExecStopPost = "-${refreshMetricsScript}";
        };
      };

      systemd.timers.fast-nix-gc = lib.mkIf cfgGc.automatic {
        description = "Scheduled Fast Nix Garbage Collection";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfgGc.dates;
          RandomizedDelaySec = cfgGc.randomizedDelaySec;
          Persistent = cfgGc.persistent;
        };
      };
    })

    (lib.mkIf cfgOpt.enable {
      systemd.services.fast-nix-optimise = {
        description = "Fast Nix Store Optimiser";
        shipLogs = true;
        restartIfChanged = false;
        after = lib.optional cfgGc.enable "fast-nix-gc.service";
        path = [
          "/nix/var/nix/profiles/default"
          pkgs.nix
        ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.escapeShellArgs cfgOpt.argv;
          TimeoutStartSec = "4h";
          Nice = 19;
          CPUSchedulingPolicy = "idle";
          IOSchedulingClass = "idle";
        }
        // lib.optionalAttrs config.services.nixStoreMetrics.enable {
          ExecStopPost = "-${refreshMetricsScript}";
        };
      };

      systemd.timers.fast-nix-optimise = lib.mkIf cfgOpt.automatic {
        description = "Scheduled Fast Nix Store Deduplication";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfgOpt.dates;
          RandomizedDelaySec = cfgOpt.randomizedDelaySec;
          Persistent = cfgOpt.persistent;
        };
      };
    })
  ];
}
