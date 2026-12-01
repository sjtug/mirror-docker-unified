# Declarative sops-nix runtime secrets for SJTUG mirror hosts (`mirror-siyuan`,
# `mirror-zhiyuan`, and `mirror-ftp`).
#
# Replaces host-local `/etc/mirror/secrets/` files with `/run/secrets/mirror/*`
# decrypted at boot and on `system-manager switch` using `/etc/ssh/ssh_host_ed25519_key`.
{
  config,
  lib,
  nixLib,
  ...
}:
let
  cfg = config.mirror;
  sCfg = cfg.secrets;
in
{
  options.mirror.secrets = {
    caddyEnv = lib.mkOption {
      type = lib.types.path;
      description = "SOPS-encrypted dotenv file for Caddy (`MONITOR_USER`, `MONITOR_PASSWORD_HASHED`, etc.).";
    };
    pgEnv = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted dotenv file for PostgreSQL, rsync-gateway, and Sisyphus (`/secrets_pg`).";
    };
    mirrorIntelEnv = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted dotenv file with S3 credentials for mirror-intel, rsync-gateway, and Sisyphus (`/secrets_s3`).";
    };
    mirrorCloneEnv = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted dotenv file for Sisyphus mirror-clone environment (`PROJECT_ID`, `GOOGLE_APPLICATION_CREDENTIALS`).";
    };
    logShipperYaml = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/mirrors/log-shipper.sops.yaml";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/mirrors/log-shipper.sops.yaml"'';
      description = "SOPS-encrypted YAML file providing `G_STORAGE_VECTOR_ENDPOINT` for mirror-log-shipper.";
    };
    logCaCert = lib.mkOption {
      type = lib.types.path;
      default = nixLib.relativeToRoot "secrets/shared/log-ca.sops.crt";
      defaultText = lib.literalExpression ''nixLib.relativeToRoot "secrets/shared/log-ca.sops.crt"'';
      description = "SOPS-encrypted PEM CA certificate verifying g-storage's mTLS log receiver.";
    };
    logClientCert = lib.mkOption {
      type = lib.types.path;
      description = "SOPS-encrypted per-host PEM mTLS client certificate for mirror-log-shipper.";
    };
    logClientKey = lib.mkOption {
      type = lib.types.path;
      description = "SOPS-encrypted per-host PEM mTLS client private key for mirror-log-shipper.";
    };
    gitCredentials = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted binary file mounted at `/root/.git-credentials` in Sisyphus workers.";
    };
    lugSecretsSh = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Optional SOPS-encrypted binary shell snippet mounted at `/root/lug-secrets.sh` in Sisyphus workers.";
    };
    gcpCredentials = lib.mkOption {
      type = lib.types.nullOr (
        lib.types.submodule {
          options = {
            sopsFile = lib.mkOption {
              type = lib.types.path;
              description = "SOPS-encrypted JSON service account key for BigQuery/GCP.";
            };
            containerFilename = lib.mkOption {
              type = lib.types.str;
              description = "Filename under `/secrets_gcp/` inside the Sisyphus worker container.";
            };
          };
        }
      );
      default = null;
      description = "Optional GCP service account JSON mounted under `/secrets_gcp/<containerFilename>` in Sisyphus workers.";
    };
    sshKeys = lib.mkOption {
      type = lib.types.attrsOf lib.types.path;
      default = { };
      description = "Map of container filename to SOPS-encrypted binary SSH private key mounted read-only at `/secrets_ssh/<name>` in Sisyphus workers.";
    };
  };

  config = lib.mkIf cfg.enable {
    sops.secrets = {
      "mirror/caddy.env" = {
        sopsFile = sCfg.caddyEnv;
        format = "dotenv";
        key = "";
        mode = "0400";
        restartUnits = [ "caddy.service" ];
      };
      "mirror/g-storage-vector-endpoint" = {
        sopsFile = sCfg.logShipperYaml;
        format = "yaml";
        key = "G_STORAGE_VECTOR_ENDPOINT";
      };
      "log-tls/ca.crt" = {
        sopsFile = sCfg.logCaCert;
        format = "binary";
        mode = "0400";
        restartUnits = lib.optional cfg.logShipper.enable "mirror-log-shipper.service";
      };
      "log-tls/client.crt" = {
        sopsFile = sCfg.logClientCert;
        format = "binary";
        mode = "0400";
        restartUnits = lib.optional cfg.logShipper.enable "mirror-log-shipper.service";
      };
      "log-tls/client.key" = {
        sopsFile = sCfg.logClientKey;
        format = "binary";
        mode = "0400";
        restartUnits = lib.optional cfg.logShipper.enable "mirror-log-shipper.service";
      };
    }
    // lib.optionalAttrs (sCfg.pgEnv != null) {
      "mirror/pg.env" = {
        sopsFile = sCfg.pgEnv;
        format = "dotenv";
        key = "";
        mode = "0400";
        restartUnits =
          lib.optional cfg.postgres.enable "postgres.service"
          ++ lib.optional cfg.rsyncGateway.enable "rsync-gateway.service";
      };
    }
    // lib.optionalAttrs (sCfg.mirrorIntelEnv != null) {
      "mirror/mirror-intel.env" = {
        sopsFile = sCfg.mirrorIntelEnv;
        format = "dotenv";
        key = "";
        mode = "0400";
        restartUnits =
          lib.optional cfg.mirrorIntel.enable "mirror-intel.service"
          ++ lib.optional cfg.rsyncGateway.enable "rsync-gateway.service";
      };
    }
    // lib.optionalAttrs (sCfg.mirrorCloneEnv != null) {
      "mirror/mirror-clone.env" = {
        sopsFile = sCfg.mirrorCloneEnv;
        format = "dotenv";
        key = "";
        mode = "0400";
      };
    }
    // lib.optionalAttrs (sCfg.gitCredentials != null) {
      "mirror/git-credentials" = {
        sopsFile = sCfg.gitCredentials;
        format = "binary";
        mode = "0400";
      };
    }
    // lib.optionalAttrs (sCfg.lugSecretsSh != null) {
      "mirror/lug-secrets.sh" = {
        sopsFile = sCfg.lugSecretsSh;
        format = "binary";
        mode = "0400";
      };
    }
    // lib.optionalAttrs (sCfg.gcpCredentials != null) {
      "mirror/gcp-credentials" = {
        sopsFile = sCfg.gcpCredentials.sopsFile;
        format = "json";
        key = "";
        mode = "0400";
      };
    }
    // lib.mapAttrs' (
      name: sopsFile:
      lib.nameValuePair "mirror/ssh/${name}" {
        inherit sopsFile;
        format = "binary";
        mode = "0400";
      }
    ) sCfg.sshKeys;
  };
}
