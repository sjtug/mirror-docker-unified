# Flake validation checks exercised by `nix flake check`:
#   - Prometheus / Alertmanager / Blackbox Exporter config & rule validation
#   - Mirror host generated Caddyfiles, rsync-gateway, mirror-intel, and
#     mirror-log-shipper Vector configs
#   - Host module invariants (standalone common evaluation, secret mount scoping,
#     script derivations)
#   - Sisyphus worker Python unit tests
#   - deploy-rs schema and activation profile checks
{
  self,
  inputs,
  nixLib,
  fleet,
  mkFleetHost,
  ...
}:
{
  perSystem =
    {
      pkgs,
      lib,
      system,
      sisyphusTooling,
      mirrorHostArgs,
      ...
    }:
    let
      inherit (nixLib) relativeToRoot;
      isX86Linux = system == "x86_64-linux";

      allHostList = map (sc: sc.config) (lib.attrValues self.systemConfigs);
      mirrorSystemConfigs = lib.filterAttrs (_: sc: sc.config.mirror.enable or false) self.systemConfigs;
      mirrorHostList = map (sc: sc.config) (lib.attrValues mirrorSystemConfigs);
      monitorSystemConfigs = lib.filterAttrs (
        _: sc: sc.config.monitoring.enable or false
      ) self.systemConfigs;

      fixtureMonitorPassword = pkgs.writeText "fixture-monitor-password" "fixture-secret\n";
      fixtureTelegramBotToken = pkgs.writeText "fixture-telegram-bot-token" "123456:fixture-token\n";

      renderFixtureMonitorConfigs =
        hostCfg:
        let
          monCfg = hostCfg.monitoring;
        in
        nixLib.monitoringConfigs { inherit lib; } {
          monitorUsername = "fixture-monitor";
          monitorHostLabel = monCfg.hostLabel;
          nodeExporterPort = hostCfg.services.nodeExporter.port;
          enableClickhouse = monCfg.logs.enable;
          inherit (monCfg.prometheus)
            nodeExporterJobName
            nodeExporterRole
            publicProbePaths
            mirrorHosts
            ;
          telegramApiUrl = "https://api.telegram.org";
          telegramChatId = -1001234567890;
          telegramProxyUrl = "http://mihomo:7890";
          ipv6ProbeSites = map (h: h.site) monCfg.prometheus.mirrorHosts;
          rulesDir = "${monCfg.prometheus.rulesDir}";
          monitorPasswordFile = "${fixtureMonitorPassword}";
          telegramBotTokenFile = "${fixtureTelegramBotToken}";
        };

      # Verify systemManagerModules.common evaluates standalone without mirrorPackages/mirrorImages.
      standaloneCommonEval = inputs.system-manager.lib.makeSystemConfig {
        specialArgs = {
          inherit self inputs nixLib;
        };
        modules = [
          self.systemManagerModules.common
          {
            services.nixStoreMetrics.hostLabel = "standalone-test";
          }
        ];
      };

      # Synthetic standalone, SOPS-free mirror-host evaluation proving the role
      # module does not depend on hosts/_fleet/*, sops-nix, or SJTUG defaults.
      exampleMirrorConfigKdl = pkgs.writeText "example-mirror-config.kdl" ''
        defaults {
            sync max-attempts=3 retry-interval="1min"
        }

        repo "archlinux" {
            sync script="/opt/mirror-workers/bin/rsync" \
                 source="rsync://mirror.example.net/archlinux/" \
                 interval="6h" \
                 path="/srv/mirror/archlinux" \
                 timeout="6h"
            serve path="/srv/mirror/archlinux" no-redir-http=#true
        }
      '';

      exampleMirrorRsyncdConf = pkgs.writeText "example-mirror-rsyncd.conf" ''
        log file = /dev/stdout
        use chroot = yes
        motd file = /etc/rsync/motd

        [archlinux]
        path = /srv/mirror/archlinux
        comment = Arch Linux
        read only = true
      '';

      exampleMirrorMotd = pkgs.writeText "example-mirror-motd" "Example Mirror\n";
      exampleVectorYaml = pkgs.writeText "example-vector.yaml" "sources: {}\nsinks: {}\n";

      exampleMirrorEval = inputs.system-manager.lib.makeSystemConfig {
        specialArgs = {
          inherit self inputs nixLib;
          inherit (mirrorHostArgs) mirrorImages mirrorPackages;
        };
        modules = [
          self.systemManagerModules.common
          self.systemManagerModules.mirror-host
          {
            mirror = {
              enable = true;
              site = "example";
              domain = "mirror.example.org";
              storage = {
                mountpoint = "/srv/mirror";
                hostDir = "/srv/mirror";
              };
              frontend.enable = false;
              gitBackend.enable = false;
              mirrorIntel.enable = false;
              rsyncGateway.enable = false;
              postgres.enable = false;
              banDream.enable = false;
              logShipper.enable = false;
              vector = {
                configFile = "${exampleVectorYaml}";
                centralForwarding = "disabled";
              };
              caddy = {
                email = "ops@example.org";
                rootFileServer = true;
                sites.example = {
                  bases = [ "mirror.example.org" ];
                  config = exampleMirrorConfigKdl;
                };
              };
              sisyphus.configFile = exampleMirrorConfigKdl;
              rsyncd = {
                configFile = exampleMirrorRsyncdConf;
                motdFile = exampleMirrorMotd;
              };
            };
          }
        ];
      };

      # Synthetic standalone, SOPS-free monitor-host evaluation proving the role
      # module does not depend on hosts/_fleet/*, sops-nix, mihomo, or iSCSI.
      exampleMonitorMirrorHosts = [
        {
          domain = "mirror.example.org";
          host = "mirror-example";
          site = "example";
          hasMirrorIntel = false;
          hasRsyncGateway = false;
          hasVector = false;
        }
      ];

      exampleMonitorRulesDir = pkgs.runCommand "example-monitor-rules" { } ''
        mkdir -p "$out"
      '';
      exampleMonitorEmptyDir = pkgs.runCommand "example-monitor-empty" { } ''
        mkdir -p "$out"
      '';
      exampleMonitorIni = pkgs.writeText "example-grafana.ini" "[server]\nhttp_port = 3000\n";
      exampleMonitorVectorToml = pkgs.writeText "example-monitor-vector.toml" "";
      exampleMonitorReposCsv = pkgs.writeText "example-repos.csv" "repo\narchlinux\n";
      exampleMonitorRendered = nixLib.monitoringConfigs { inherit lib; } {
        monitorUsername = "example-monitor";
        monitorHostLabel = "example-mon";
        mirrorHosts = exampleMonitorMirrorHosts;
        rulesDir = "${exampleMonitorRulesDir}";
        monitorPasswordFile = "${fixtureMonitorPassword}";
      };
      exampleMonitorPromYml = pkgs.writeText "example-prometheus.yml" exampleMonitorRendered.prometheusYml;
      exampleMonitorAmYml = pkgs.writeText "example-alertmanager.yml" exampleMonitorRendered.alertmanagerYml;
      exampleMonitorBbYml = pkgs.writeText "example-blackbox.yml" exampleMonitorRendered.blackboxYml;

      exampleMonitorEval = inputs.system-manager.lib.makeSystemConfig {
        specialArgs = {
          inherit self inputs nixLib;
        };
        modules = [
          self.systemManagerModules.common
          self.systemManagerModules.monitor-host
          {
            monitoring = {
              enable = true;
              hostLabel = "example-mon";
              prometheus = {
                rulesDir = exampleMonitorRulesDir;
                configFile = "${exampleMonitorPromYml}";
                alertmanagerConfigFile = "${exampleMonitorAmYml}";
                blackboxConfigFile = "${exampleMonitorBbYml}";
                mirrorHosts = exampleMonitorMirrorHosts;
              };
              grafana = {
                iniFile = exampleMonitorIni;
                provisioningDir = exampleMonitorEmptyDir;
                dashboardsDir = exampleMonitorEmptyDir;
              };
              logs = {
                vectorTomlFile = "${exampleMonitorVectorToml}";
                repositoriesCsvFile = exampleMonitorReposCsv;
                tls = {
                  caFile = "/etc/example/tls/ca.crt";
                  certFile = "/etc/example/tls/server.crt";
                  keyFile = "/etc/example/tls/server.key";
                };
                clickhouse = {
                  configDir = exampleMonitorEmptyDir;
                  usersDir = exampleMonitorEmptyDir;
                  initDbDir = exampleMonitorEmptyDir;
                };
              };
            };
          }
        ];
      };
      # Split monitoring-host checks proving Prometheus/Grafana and ClickHouse/Vector
      # can be independently disabled on dedicated hosts without dummy configs.
      exampleMetricsOnlyPromYml = pkgs.writeText "example-metrics-only-prometheus.yml" (
        (nixLib.monitoringConfigs { inherit lib; } {
          monitorUsername = "example-monitor";
          monitorHostLabel = "example-metrics";
          enableClickhouse = false;
          mirrorHosts = exampleMonitorMirrorHosts;
          rulesDir = "${exampleMonitorRulesDir}";
          monitorPasswordFile = "${fixtureMonitorPassword}";
        }).prometheusYml
      );

      exampleMetricsOnlyMonitorEval = inputs.system-manager.lib.makeSystemConfig {
        specialArgs = {
          inherit self inputs nixLib;
        };
        modules = [
          self.systemManagerModules.common
          self.systemManagerModules.monitor-host
          {
            monitoring = {
              enable = true;
              hostLabel = "example-metrics";
              logs.enable = false;
              prometheus = {
                rulesDir = exampleMonitorRulesDir;
                configFile = "${exampleMetricsOnlyPromYml}";
                alertmanagerConfigFile = "${exampleMonitorAmYml}";
                blackboxConfigFile = "${exampleMonitorBbYml}";
                mirrorHosts = exampleMonitorMirrorHosts;
              };
              grafana = {
                iniFile = exampleMonitorIni;
                provisioningDir = exampleMonitorEmptyDir;
                dashboardsDir = exampleMonitorEmptyDir;
              };
            };
          }
        ];
      };

      exampleLogsOnlyMonitorEval = inputs.system-manager.lib.makeSystemConfig {
        specialArgs = {
          inherit self inputs nixLib;
        };
        modules = [
          self.systemManagerModules.common
          self.systemManagerModules.monitor-host
          {
            monitoring = {
              enable = true;
              hostLabel = "example-logs";
              prometheus.enable = false;
              grafana.enable = false;
              logs = {
                vectorTomlFile = "${exampleMonitorVectorToml}";
                repositoriesCsvFile = exampleMonitorReposCsv;
                tls = {
                  caFile = "/etc/example/tls/ca.crt";
                  certFile = "/etc/example/tls/server.crt";
                  keyFile = "/etc/example/tls/server.key";
                };
                clickhouse = {
                  configDir = exampleMonitorEmptyDir;
                  usersDir = exampleMonitorEmptyDir;
                  initDbDir = exampleMonitorEmptyDir;
                };
              };
            };
          }
        ];
      };

      exampleMirrorExplicitTlsEval = inputs.system-manager.lib.makeSystemConfig {
        specialArgs = {
          inherit self inputs nixLib;
          inherit (mirrorHostArgs) mirrorImages mirrorPackages;
        };
        modules = [
          self.systemManagerModules.common
          self.systemManagerModules.mirror-host
          {
            mirror = {
              enable = true;
              site = "example-tls";
              domain = "tls.example.org";
              storage = {
                mountpoint = "/srv/mirror";
                hostDir = "/srv/mirror";
              };
              frontend.enable = false;
              gitBackend.enable = false;
              mirrorIntel.enable = false;
              rsyncGateway.enable = false;
              postgres.enable = false;
              logShipper.enable = false;
              mirrorzTls = {
                caFile = "/run/secrets/mirrorz-tls/ca.crt";
                certFile = "/run/secrets/mirrorz-tls/client.crt";
                keyFile = "/run/secrets/mirrorz-tls/client.key";
              };
              banDream = {
                enable = true;
                url = "https://bandream.example.org/report.mmdb";
              };
              vector = {
                configFile = "${exampleVectorYaml}";
                centralSinkFile = "${exampleVectorYaml}";
                centralForwarding = "required";
              };
              caddy = {
                email = "ops@example.org";
                rootFileServer = true;
                sites.example-tls = {
                  bases = [ "tls.example.org" ];
                  config = exampleMirrorConfigKdl;
                };
              };
              sisyphus.configFile = exampleMirrorConfigKdl;
              rsyncd = {
                configFile = exampleMirrorRsyncdConf;
                motdFile = exampleMirrorMotd;
              };
            };
          }
        ];
      };
    in
    {
      checks = lib.optionalAttrs isX86Linux (
        (lib.mapAttrs' (
          hostName: sc:
          let
            monCfg = sc.config.monitoring;
            mpCfg = monCfg.logs.clickhouse.mtlsProxy;
            renderedMon = renderFixtureMonitorConfigs sc.config;
          in
          lib.nameValuePair "${hostName}-configs" (
            pkgs.runCommand "check-${hostName}-configs"
              {
                nativeBuildInputs =
                  lib.optionals monCfg.prometheus.enable [
                    pkgs.prometheus.cli
                    pkgs.prometheus-alertmanager
                    pkgs.prometheus-blackbox-exporter
                  ]
                  ++ lib.optionals (monCfg.logs.enable && mpCfg.enable) [
                    mpCfg.package
                    pkgs.openssl
                    pkgs.python3
                  ];
              }
              ''
                set -euo pipefail
                ${lib.optionalString monCfg.prometheus.enable ''
                  promtool check config ${pkgs.writeText "prometheus.yml" renderedMon.prometheusYml}
                  promtool check rules ${monCfg.prometheus.rulesDir}/*.yml
                  amtool check-config ${pkgs.writeText "alertmanager.yml" renderedMon.alertmanagerYml}
                  blackbox_exporter --config.file=${pkgs.writeText "blackbox.yml" renderedMon.blackboxYml} --config.check
                ''}

                ${lib.optionalString (monCfg.logs.enable && mpCfg.enable) ''
                  # Verify ClickHouse read-only backfill user exists and test generated Caddy mTLS proxy end-to-end.
                  python3 - ${mpCfg.generatedConfig} ${monCfg.logs.clickhouse.usersDir}/10-users.xml <<'PY'
                  import http.client
                  import http.server
                  import json
                  import socket
                  import ssl
                  import subprocess
                  import sys
                  import tempfile
                  import threading
                  import time
                  import xml.etree.ElementTree as ET
                  from pathlib import Path

                  caddyfile_src = Path(sys.argv[1]).read_text(encoding="utf-8")
                  users_xml = ET.parse(sys.argv[2]).getroot()
                  backfill_profile = users_xml.find("./profiles/backfill/readonly")
                  assert backfill_profile is not None and backfill_profile.text.strip() == "2", "backfill profile must enforce readonly=2"
                  backfill_user = users_xml.find("./users/backfill")
                  assert backfill_user is not None, "backfill ClickHouse user missing from 10-users.xml"

                  class EchoBackend(http.server.BaseHTTPRequestHandler):
                      def do_GET(self): self._reply()
                      def do_POST(self): self._reply()
                      def _reply(self):
                          payload = json.dumps({
                              "path": self.path,
                              "user": self.headers.get_all("X-ClickHouse-User"),
                              "auth": self.headers.get("Authorization"),
                              "key": self.headers.get("X-ClickHouse-Key"),
                          }).encode("utf-8")
                          self.send_response(200)
                          self.send_header("Content-Type", "application/json")
                          self.send_header("Content-Length", str(len(payload)))
                          self.end_headers()
                          self.wfile.write(payload)
                      def log_message(self, *args): pass

                  backend = http.server.HTTPServer(("127.0.0.1", 0), EchoBackend)
                  backend_port = backend.server_address[1]
                  threading.Thread(target=backend.serve_forever, daemon=True).start()

                  # Pick an ephemeral free localhost port for Caddy test listener.
                  with socket.socket() as s:
                      s.bind(("127.0.0.1", 0))
                      proxy_port = s.getsockname()[1]

                  with tempfile.TemporaryDirectory() as tmp:
                      def run(cmd):
                          subprocess.run(cmd, check=True, capture_output=True)

                      run([
                          "openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                          "-keyout", f"{tmp}/ca.key", "-out", f"{tmp}/ca.crt", "-days", "1", "-nodes",
                          "-subj", "/O=SJTUG Mirror/CN=Test CA",
                          "-addext", "basicConstraints=critical,CA:TRUE",
                          "-addext", "keyUsage=critical,keyCertSign,cRLSign",
                      ])
                      for name, cn, san, eku in [
                          ("server", "monitor.internal", "DNS:monitor.internal", "serverAuth"),
                          ("allowed", "client", "DNS:client.internal", "clientAuth"),
                          ("denied", "denied", "DNS:denied.internal", "clientAuth"),
                      ]:
                          run([
                              "openssl", "req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256",
                              "-keyout", f"{tmp}/{name}.key", "-out", f"{tmp}/{name}.csr", "-nodes",
                              "-subj", f"/O=SJTUG Mirror/CN={cn}",
                          ])
                          Path(f"{tmp}/{name}.ext").write_text(
                              f"subjectAltName={san}\nextendedKeyUsage={eku}\n", encoding="utf-8"
                          )
                          run([
                              "openssl", "x509", "-req", "-in", f"{tmp}/{name}.csr",
                              "-CA", f"{tmp}/ca.crt", "-CAkey", f"{tmp}/ca.key", "-CAcreateserial",
                              "-out", f"{tmp}/{name}.crt", "-days", "1", "-extfile", f"{tmp}/{name}.ext",
                          ])

                      rendered = (
                          caddyfile_src
                          .replace("/run/secrets/log-tls/ca.crt", f"{tmp}/ca.crt")
                          .replace("/run/secrets/log-tls/server.crt", f"{tmp}/server.crt")
                          .replace("/run/secrets/log-tls/server.key", f"{tmp}/server.key")
                          .replace(":${toString mpCfg.port}", f":{proxy_port}")
                          .replace("${mpCfg.upstreamAddress}", f"127.0.0.1:{backend_port}")
                      )
                      cf_path = Path(tmp) / "Caddyfile"
                      cf_path.write_text(rendered, encoding="utf-8")

                      env = {"HOME": tmp, "XDG_DATA_HOME": tmp, "XDG_CONFIG_HOME": tmp, "PATH": "/usr/bin:/bin"}
                      subprocess.run(
                          ["${lib.getExe mpCfg.package}", "validate", "--config", str(cf_path), "--adapter", "caddyfile"],
                          check=True,
                          env=env,
                      )
                      proc = subprocess.Popen(
                          ["${lib.getExe mpCfg.package}", "run", "--config", str(cf_path), "--adapter", "caddyfile"],
                          stdout=subprocess.PIPE,
                          stderr=subprocess.PIPE,
                          env=env,
                      )
                      try:
                          for _ in range(40):
                              try:
                                  with socket.create_connection(("127.0.0.1", proxy_port), timeout=0.2):
                                      break
                              except OSError:
                                  time.sleep(0.1)
                          else:
                              raise RuntimeError("Caddy mTLS test server did not open port")

                          def send(client_name, path, method="POST", headers=None):
                              ctx = ssl.create_default_context(cafile=f"{tmp}/ca.crt")
                              ctx.load_cert_chain(f"{tmp}/{client_name}.crt", f"{tmp}/{client_name}.key")
                              conn = http.client.HTTPSConnection("monitor.internal", proxy_port, context=ctx, timeout=5)
                              raw = socket.create_connection(("127.0.0.1", proxy_port), timeout=5)
                              conn.sock = ctx.wrap_socket(raw, server_hostname="monitor.internal")
                              conn.request(method, path, body=b"SELECT 1" if method == "POST" else None, headers=headers or {})
                              resp = conn.getresponse()
                              data = resp.read().decode("utf-8")
                              conn.close()
                              return resp.status, data

                          status, body = send(
                              "allowed",
                              "/?database=mirror_logs",
                              headers={
                                  "Authorization": "Basic Zm9v",
                                  "X-ClickHouse-User": "default",
                                  "X-ClickHouse-Key": "leaked",
                              },
                          )
                          assert status == 200, (status, body)
                          echo = json.loads(body)
                          assert echo["user"] == ["${mpCfg.clickhouseUser}"], echo
                          assert echo["auth"] is None and echo["key"] is None, echo

                          status, _ = send("denied", "/?database=mirror_logs")
                          assert status == 403, f"unauthorized SAN must be 403, got {status}"

                          for blocked_path in ("/?user=default", "/?database=mirror_logs&%75ser=default", "/?password=x"):
                              status, _ = send("allowed", blocked_path)
                              assert status == 403, f"{blocked_path} must be 403, got {status}"

                          status, _ = send("allowed", "/?database=mirror_logs", method="DELETE")
                          assert status == 405, f"DELETE must be 405, got {status}"
                      finally:
                          proc.terminate()
                          proc.wait(timeout=5)
                          backend.shutdown()
                  PY
                ''}
                touch "$out"
              ''
          )
        ) monitorSystemConfigs)
        // {
          # Exercise fleet adapters with real profiles, without building or activating hosts.
          fleet-wiring =
            let
              ftp =
                (mkFleetHost "mirror-ftp" [
                  {
                    mirror.vector.enable = false;
                    mirror.s3Backfill.clickhouse.host = "db.example.org";
                  }
                ]).config;
              full =
                (mkFleetHost "mirror-siyuan" [
                  {
                    mirror = {
                      vector.centralForwarding = "disabled";
                      mirrorIntel.enable = false;
                      rsyncGateway.enable = false;
                      postgres.enable = false;
                      caddy.sites.siyuan.bases = [ "mirror.example.org" ];
                      sisyphus.siteConfigs.ftp = fleet.mirrors.mirror-ftp.configFile;
                    };
                  }
                ]).config;
              monitor =
                (mkFleetHost "g-storage" [
                  {
                    services.nodeExporter = {
                      port = 9200;
                      textfileDir = "/var/lib/example/metrics";
                    };
                  }
                ]).config;
              caddy = full.mirror.caddy;
            in
            assert lib.attrNames self.systemConfigs == lib.attrNames fleet.hosts;
            assert lib.attrNames self.deploy.nodes == lib.attrNames fleet.hosts;
            assert !(ftp.virtualisation.quadlet.containers ? vector);
            assert !(ftp.sops.secrets ? "mirror/vector.yaml");
            assert !(ftp.sops.secrets ? "mirror/vector-central-sink.yaml");
            assert ftp.mirror.caddy.upstreams.vector == null;
            assert ftp.mirror.banDream.enable && ftp.mirror.mirrorzTls.caFile != null;
            assert !(ftp.sops.secrets ? "mirror/g-storage-clickhouse-host");
            assert ftp.sops.secrets ? "mirror/g-storage-clickhouse-port";
            assert ftp.mirror.s3Backfill.environmentFile != null;
            assert !(ftp.mirror.sisyphus.secretMounts ? "/secrets_s3");
            assert full.sops.secrets ? "mirror/vector.yaml";
            assert !(full.sops.secrets ? "mirror/vector-central-sink.yaml");
            assert full.mirror.sisyphus.secretMounts ? "/secrets_s3";
            assert full.mirror.sisyphus.secretMounts ? "/secrets_pg";
            assert caddy.sites.siyuan.bases == [ "mirror.example.org" ];
            assert caddy.sites.siyuan.config == fleet.mirrors.mirror-siyuan.configFile;
            assert
              lib.take 2 caddy.siteOrder == [
                "siyuan"
                "zhiyuan"
              ];
            assert
              lib.attrNames full.mirror.sisyphus.siteConfigs
              == lib.sort builtins.lessThan (lib.catAttrs "site" (lib.attrValues fleet.mirrors));
            assert lib.hasInfix "node-exporter:9200" monitor.sops.templates."g-storage-prometheus.yml".content;
            assert
              monitor.systemd.services.mirror-monitor-g-storage-textfile.environment.MIRROR_MONITOR_TEXTFILE_DIR
              == "/var/lib/example/metrics";
            assert !(lib.hasInfix "vector_mirrors" exampleMonitorRendered.prometheusYml);
            assert !(lib.hasInfix "/monitor/vector" exampleMonitorRendered.prometheusYml);
            pkgs.writeText "fleet-wiring" "ok";

          mirror-generated-configs =
            let
              hasArchlinuxCnSecrets =
                hostCfg:
                lib.any (lib.hasInfix "/run/secrets/archlinux-cn.sh") hostCfg.mirror.sisyphus.syncTemplateVolumes;

              caddyExpectations = pkgs.writeText "caddy-checks.json" (
                builtins.toJSON (
                  map (hostCfg: {
                    site = hostCfg.mirror.site;
                    domain = hostCfg.mirror.domain;
                    caddyfile = "${hostCfg.mirror.caddy.generated.caddyfile}";
                    largeFileRegex = hostCfg.mirror.caddy.plugins.cerberus.largeFileRegex;
                    redirectHttpBrowsers = hostCfg.mirror.caddy.redirectHttpBrowsersToHttps.enable;
                  }) mirrorHostList
                )
              );

              mirrorIntelExpectations = pkgs.writeText "mirror-intel-checks.json" (
                builtins.toJSON (
                  map (hostCfg: {
                    configPath = "${hostCfg.mirror.mirrorIntel.generatedConfig}";
                    baseUrl = "https://${hostCfg.mirror.domain}";
                    dartPubLocalPath = "${hostCfg.mirror.storage.containerDir}/dart-pub";
                    omniflakeLocalPath = "${hostCfg.mirror.storage.containerDir}/omniflake";
                    cacheSizeScanIntervalSecs = hostCfg.mirror.mirrorIntel.cacheSizeScanIntervalSecs;
                    cacheGcScript = "${hostCfg.mirror.mirrorIntel.cacheGc.script}";
                  }) (builtins.filter (c: c.mirror.mirrorIntel.enable) mirrorHostList)
                )
              );

              s3BackfillExpectations = pkgs.writeText "s3-backfill-checks.json" (
                builtins.toJSON (
                  map (hostCfg: {
                    site = hostCfg.mirror.site;
                    configPath = "${hostCfg.mirror.s3Backfill.generatedConfig}";
                    scriptPath = "${hostCfg.mirror.s3Backfill.script}";
                  }) (builtins.filter (c: c.mirror.s3Backfill.enable) mirrorHostList)
                )
              );

              mirrorHostChecks = lib.concatMapStringsSep "\n" (
                hostCfg:
                lib.concatStringsSep "\n" (
                  [
                    "test -f ${hostCfg.mirror.caddy.generated.bundle}/Caddyfile"
                    "test -d ${hostCfg.mirror.sisyphus.syncTemplatePackage}/lib/systemd/system"
                  ]
                  ++ lib.optional hostCfg.mirror.rsyncGateway.enable "test -f ${hostCfg.mirror.rsyncGateway.generatedConfig}"
                  ++ lib.optional hostCfg.mirror.banDream.enable "test -x ${lib.getExe hostCfg.mirror.banDream.updaterScript}"
                  ++ lib.optional hostCfg.mirror.logShipper.enable "vector validate --no-environment --deny-warnings ${hostCfg.mirror.logShipper.generatedConfig}"
                )
              ) mirrorHostList;

              commonHostChecks = lib.concatMapStringsSep "\n" (
                hostCfg:
                lib.concatStringsSep "\n" (
                  lib.optional hostCfg.services.nixStoreMetrics.enable "test -x ${lib.getExe hostCfg.services.nixStoreMetrics.collectorScript}"
                  ++ lib.optional hostCfg.services.mihomo.enable "python3 -m py_compile ${hostCfg.services.mihomo.renderConfigScript}"
                )
              ) allHostList;
            in
            assert lib.all (
              c: hasArchlinuxCnSecrets c == (c.mirror.sisyphus.secretMounts ? "/run/secrets/archlinux-cn.sh")
            ) mirrorHostList;
            assert lib.any (c: c.mirror.sisyphus.secretMounts ? "/run/secrets/archlinux-cn.sh") mirrorHostList;
            assert lib.any (
              c: !(c.mirror.sisyphus.secretMounts ? "/run/secrets/archlinux-cn.sh")
            ) mirrorHostList;
            assert standaloneCommonEval.config.services.nodeExporter.enable;
            pkgs.runCommand "check-mirror-generated-configs"
              {
                nativeBuildInputs = [
                  pkgs.python3
                  pkgs.vector
                ];
              }
              ''
                set -euo pipefail

                # Verify per-host generated artifacts, scripts, and mirror-log-shipper Vector configs.
                ${mirrorHostChecks}
                ${commonHostChecks}

                # Verify per-host Caddyfile Cerberus package-archive regex and HTTP browser redirect.
                python3 - ${caddyExpectations} <<'PY'
                import json
                import re
                import sys
                from pathlib import Path

                specs = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
                assert specs, "expected at least one mirror host"
                should_match = [
                    "/ubuntu-ports/pool/main/f/foo/foo_1.0_arm64.deb",
                    "/debian/pool/main/b/bar/bar_1.0.udeb",
                    "/ubuntu/pool/main/b/bar/bar_1.0.ddeb",
                    "/fedora/linux/releases/41/Everything/x86_64/os/Packages/k/kernel.rpm",
                    "/opensuse/update/leap/15.6/oss/x86_64/foo.drpm",
                    "/alpine/v3.21/main/x86_64/busybox.apk",
                    "/openwrt/releases/23.05/packages/x86_64/base/pkg.ipk",
                    "/voidlinux/current/bash-5.2.xbps",
                    "/archlinux/core/os/x86_64/linux-6.12.pkg.tar.zst",
                    "/ubuntu-ports/pool/main/f/foo/foo_1.0.orig.tar.bz2",
                    "/emacs-elpa/gnu/foo.tar.lz",
                    "/ctan/systems/texlive/foo.tar.lzma",
                    "/ubuntu-releases/24.04/ubuntu.iso",
                ]
                should_not_match = [
                    "/ubuntu-ports/dists/noble/main/binary-arm64/Packages.gz",
                    "/ubuntu-ports/dists/noble/InRelease",
                    "/fedora/linux/releases/41/Everything/x86_64/os/repodata/repomd.xml",
                    "/ubuntu-ports/pool/main/f/foo/foo_1.0.dsc",
                ]
                for spec in specs:
                    rx = re.compile(spec["largeFileRegex"])
                    for uri in should_match:
                        assert rx.search(uri), f"{spec['site']}: regex did not match {uri}"
                    for uri in should_not_match:
                        assert not rx.search(uri), f"{spec['site']}: regex unexpectedly matched {uri}"

                    cf = Path(spec["caddyfile"]).read_text(encoding="utf-8")
                    assert f"path_regexp {spec['largeFileRegex']}" in cf, spec["site"]
                    if spec["redirectHttpBrowsers"]:
                        http_marker = f"http://{spec['domain']} {{"
                        https_marker = f"https://{spec['domain']} {{"
                        http_start = cf.index(http_marker)
                        https_start = cf.index(https_marker, http_start)
                        http_block = cf[http_start:https_start]
                        https_block = cf[https_start:]
                        assert "@http_browser_ua {" in http_block, spec["site"]
                        assert "not path /.well-known/*" in http_block, spec["site"]
                        assert "redir @http_browser_ua https://{host}{uri} 308" in http_block, spec["site"]
                        http_cerb = re.search(r"@cerberus \{[^}]*\}", http_block)
                        assert http_cerb and "*Mozilla*" not in http_cerb.group(0), spec["site"]
                        assert "*Go-http-client*" in http_cerb.group(0), spec["site"]
                        https_cerb = re.search(r"@cerberus \{[^}]*\}", https_block)
                        assert https_cerb and "*Mozilla*" in https_cerb.group(0), spec["site"]
                PY

                # Verify per-host mirror-intel Rocket.toml domain & storage parameterization,
                # and exercise the mirror-intel-cache-gc script (stale sweep + open-FD protection).
                python3 - ${mirrorIntelExpectations} <<'PY'
                import json
                import os
                import subprocess
                import sys
                import tempfile
                import time
                import tomllib
                from pathlib import Path

                specs = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
                assert specs, "expected at least one mirror-intel host"
                for spec in specs:
                    cfg = tomllib.loads(Path(spec["configPath"]).read_text(encoding="utf-8"))["default"]
                    assert cfg["base_url"] == spec["baseUrl"], cfg["base_url"]
                    assert cfg["endpoints"]["dart_pub_local_path"] == spec["dartPubLocalPath"]
                    assert cfg["endpoints"]["omniflake_local_path"] == spec["omniflakeLocalPath"]
                    assert cfg["cache_size_scan_interval_secs"] == spec["cacheSizeScanIntervalSecs"]

                gc_script = specs[0]["cacheGcScript"]
                with tempfile.TemporaryDirectory() as tmp:
                    now = time.time()
                    stale_file = Path(tmp) / "10"
                    open_stale = Path(tmp) / "11"
                    fresh_file = Path(tmp) / "12"
                    subdir = Path(tmp) / "keepdir"
                    subdir.mkdir()
                    for p in (stale_file, open_stale, fresh_file):
                        p.write_bytes(b"x" * 4096)
                    os.utime(stale_file, (now - 900, now - 900))
                    os.utime(open_stale, (now - 900, now - 900))
                    os.utime(fresh_file, (now - 30, now - 30))

                    with open(open_stale, "rb"):
                        res = subprocess.run(
                            [
                                gc_script,
                                "--cache-dir",
                                tmp,
                                "--container-cache-dir",
                                tmp,
                                "--pid",
                                str(os.getpid()),
                                "--stale-after",
                                "480",
                                "--high-watermark-pct",
                                "99",
                                "--target-watermark-pct",
                                "90",
                            ],
                            check=True,
                            capture_output=True,
                            text=True,
                        )
                    assert not stale_file.exists(), "stale unreferenced file should be removed"
                    assert open_stale.exists(), "open file must be protected by /proc/<pid>/fd"
                    assert fresh_file.exists(), "fresh file must be kept"
                    assert subdir.is_dir(), "subdirectories must not be touched"
                    assert "stale_deleted=1" in res.stdout, res.stdout
                PY

                # Verify mirror-s3-backfill config, candidate validation guardrails, and download verification.
                ${pkgs.python3.withPackages (ps: [ ps.boto3 ])}/bin/python3 - ${s3BackfillExpectations} <<'PY'
                import http.server
                import importlib.machinery
                import importlib.util
                import json
                import re
                import sys
                import tempfile
                import threading
                from pathlib import Path

                specs = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
                assert specs, "expected at least one mirror host with s3Backfill enabled"
                for spec in specs:
                    cfg = json.loads(Path(spec["configPath"]).read_text(encoding="utf-8"))
                    assert cfg["enabledStorages"], spec["site"]
                    for storage, entry in cfg["allowlist"].items():
                        assert entry["origin"].startswith("https://"), (storage, entry["origin"])
                        re.compile(entry["pathRegex"])

                # Load the packaged script as a Python module to exercise validation & download checks.
                script_path = specs[0]["scriptPath"]
                loader = importlib.machinery.SourceFileLoader("mirror_s3_backfill_mod", script_path)
                mod_spec = importlib.util.spec_from_loader(loader.name, loader)
                mod = importlib.util.module_from_spec(mod_spec)
                loader.exec_module(mod)

                cfg = json.loads(Path(specs[0]["configPath"]).read_text(encoding="utf-8"))
                allowlist = cfg["allowlist"]
                enabled = set(cfg["enabledStorages"])
                assert "nix-channels/store" in enabled

                # Valid NAR & narinfo accepted
                ok_nar = mod.validate_candidate(
                    "nix-channels/store",
                    "https://cache.nixos.org",
                    "nar/0arcxh2fjkbs21pcpxkknxzb9x8y244871mnqpbi5mq60chc31ja.nar.zst",
                    allowlist,
                    enabled,
                )
                assert ok_nar is not None and ok_nar[3]["s3_key"] == "nix-channels/store/nar/0arcxh2fjkbs21pcpxkknxzb9x8y244871mnqpbi5mq60chc31ja.nar.zst"
                assert mod.validate_candidate(
                    "nix-channels/store",
                    "https://cache.nixos.org",
                    "0123456789abcdef0123456789abcdef.narinfo",
                    allowlist,
                    enabled,
                ) is not None

                # Hostile inputs rejected
                for bad_args in [
                    ("nix-channels/store", "https://evil.example", "nar/abc.nar.zst"),
                    ("nix-channels/store", "https://cache.nixos.org", "nar/../../etc/passwd"),
                    ("nix-channels/store", "https://cache.nixos.org", "nar/abc.nar.zst?x=1"),
                    ("nix-channels/store", "https://cache.nixos.org", "index.html"),
                    ("rust-static", "https://static.rust-lang.org", "dist/rustc-1.90.0-src.tar.gz"),
                ]:
                    assert mod.validate_candidate(*bad_args, allowlist, enabled) is None, bad_args

                # Exercise download_verified: exact length succeeds, truncated fails, oversize fails
                class FixtureHandler(http.server.BaseHTTPRequestHandler):
                    def do_GET(self):
                        if self.path == "/ok":
                            data = b"hello-nar-payload"
                            self.send_response(200)
                            self.send_header("Content-Type", "application/x-nix-nar")
                            self.send_header("Content-Length", str(len(data)))
                            self.end_headers()
                            self.wfile.write(data)
                        elif self.path == "/truncated":
                            self.send_response(200)
                            self.send_header("Content-Length", "100")
                            self.end_headers()
                            self.wfile.write(b"short")
                        elif self.path == "/big":
                            self.send_response(200)
                            self.send_header("Content-Length", "4096")
                            self.end_headers()
                            self.wfile.write(b"a" * 4096)
                    def log_message(self, *args): pass

                srv = http.server.HTTPServer(("127.0.0.1", 0), FixtureHandler)
                port = srv.server_address[1]
                threading.Thread(target=srv.serve_forever, daemon=True).start()
                try:
                    with tempfile.TemporaryDirectory() as tmp:
                        dst = Path(tmp) / "out.bin"
                        sz, ctype = mod.download_verified(f"http://127.0.0.1:{port}/ok", str(dst), None, 1024, 5.0, 10.0)
                        assert sz == 17 and ctype == "application/x-nix-nar" and dst.read_bytes() == b"hello-nar-payload"

                        for endpoint, err_cls in [("/truncated", IOError), ("/big", OverflowError)]:
                            try:
                                mod.download_verified(f"http://127.0.0.1:{port}{endpoint}", str(dst), None, 1024, 5.0, 10.0)
                            except err_cls:
                                pass
                            else:
                                raise AssertionError(f"Expected {err_cls.__name__} for {endpoint}")
                finally:
                    srv.shutdown()
                PY

                touch "$out"
              '';

          standalone-module-decoupling =
            let
              reusableTree = lib.fileset.toSource {
                root = relativeToRoot ".";
                fileset = lib.fileset.unions [
                  (relativeToRoot "nix/modules")
                  (relativeToRoot "nix/lib")
                ];
              };
            in
            assert builtins.isString standaloneCommonEval.drvPath;
            assert builtins.isString exampleMirrorEval.drvPath;
            assert builtins.isString exampleMirrorExplicitTlsEval.drvPath;
            assert builtins.isString exampleMonitorEval.drvPath;
            assert builtins.isString exampleMetricsOnlyMonitorEval.drvPath;
            assert builtins.isString exampleLogsOnlyMonitorEval.drvPath;
            assert
              exampleMonitorEval.config.virtualisation.quadlet.containers.prometheus.containerConfig.ContainerName
              == "example-mon-prometheus";
            assert !(exampleMonitorEval.config.systemd.services ? podman-docker-user-forward);
            assert !(exampleMonitorEval.config.systemd.services ? mirror-monitor-g-storage-textfile);
            assert !(exampleMirrorEval.config.systemd.services ? mirror-siyuan-iscsi-textfile);
            # Verify split monitoring host component toggles drop unused containers & dependencies.
            assert !(exampleMetricsOnlyMonitorEval.config.virtualisation.quadlet.containers ? clickhouse);
            assert !(exampleMetricsOnlyMonitorEval.config.virtualisation.quadlet.containers ? vector);
            assert (exampleMetricsOnlyMonitorEval.config.virtualisation.quadlet.containers ? prometheus);
            assert !(exampleLogsOnlyMonitorEval.config.virtualisation.quadlet.containers ? prometheus);
            assert !(exampleLogsOnlyMonitorEval.config.virtualisation.quadlet.containers ? grafana);
            assert (exampleLogsOnlyMonitorEval.config.virtualisation.quadlet.containers ? clickhouse);
            # Verify explicit mirrorzTls runtime-file wiring on Vector and BanDream.
            assert lib.elem "/run/secrets/mirrorz-tls/client.key:/etc/mirrorz/vector/tls/client.key:ro"
              exampleMirrorExplicitTlsEval.config.virtualisation.quadlet.containers.vector.containerConfig.Volume;
            assert
              exampleMirrorExplicitTlsEval.config.systemd.services.ban-dream-mmdb.environment.BAN_DREAM_TLS_KEY
              == "/run/secrets/mirrorz-tls/client.key";
            pkgs.runCommand "check-standalone-module-decoupling"
              {
                nativeBuildInputs = [
                  pkgs.prometheus.cli
                  pkgs.prometheus-alertmanager
                  pkgs.prometheus-blackbox-exporter
                  pkgs.ripgrep
                ];
              }
              ''
                set -euo pipefail

                # 1. Verify synthetic SOPS-free mirror-host Caddyfile generated & validated cleanly.
                test -f ${exampleMirrorEval.config.mirror.caddy.generated.bundle}/Caddyfile
                grep -Fq "mirror.example.org" ${exampleMirrorEval.config.mirror.caddy.generated.caddyfile}
                grep -Fq "header * x-mirror-id example" ${exampleMirrorEval.config.mirror.caddy.generated.caddyfile}
                if grep -Eqi "x-sjtug-mirror-id|mirror\.sjtu\.edu\.cn|mirrors\.sjtug\.sjtu\.edu\.cn|ftp\.sjtu\.edu\.cn|jcloud\.sjtu\.edu\.cn" \
                  ${exampleMirrorEval.config.mirror.caddy.generated.caddyfile}; then
                  echo "ERROR: synthetic example-mirror Caddyfile leaked SJTUG header or domain" >&2
                  exit 1
                fi

                # 2. Verify synthetic SOPS-free monitor-host configs pass real upstream validators.
                promtool check config ${exampleMonitorPromYml}
                promtool check config ${exampleMetricsOnlyPromYml}
                if grep -Fq "job_name: clickhouse" ${exampleMetricsOnlyPromYml}; then
                  echo "ERROR: metrics-only prometheus.yml unexpectedly contains clickhouse job" >&2
                  exit 1
                fi
                amtool check-config ${exampleMonitorAmYml}
                blackbox_exporter --config.file=${exampleMonitorBbYml} --config.check

                # 3. Guard reusable modules & libs against SJTUG deployment literals and SOPS coupling.
                if rg -n 'siyuan|zhiyuan|mirror-ftp|g-storage|gStorage|mirror\.sjtu\.edu\.cn|mirrors\.sjtug\.sjtu\.edu\.cn|ftp\.sjtu\.edu\.cn|jcloud\.sjtu\.edu\.cn|899a892e|10\.32\.|iqn\.2025|g-storage\.internal|mirror-ftp\.internal' \
                  ${reusableTree}/nix/modules ${reusableTree}/nix/lib; then
                  echo "ERROR: SJTUG deployment literal leaked into reusable nix/modules or nix/lib" >&2
                  exit 1
                fi
                if rg -n 'config\.sops|sops\.secrets|sops\.templates' ${reusableTree}/nix/modules; then
                  echo "ERROR: SOPS coupling leaked into reusable nix/modules" >&2
                  exit 1
                fi

                touch "$out"
              '';

          sisyphus-worker-tests =
            let
              workerPython = sisyphusTooling.python.withPackages (
                ps:
                [ ps.pytest ]
                ++ lib.optional (sisyphusTooling.sisyphusSchemaPython != null) sisyphusTooling.sisyphusSchemaPython
              );
              # Pytest creates its own fixtures. Real catalogs are passed to the checks below.
              workerTestSrc = relativeToRoot "sisyphus/workers";
              hostConfigChecks = lib.concatMapStringsSep "\n" (
                hostCfg:
                let
                  runtimePath = hostCfg.environment.etc."sisyphus/runtime.kdl".source;
                  templatesArgs = lib.optionals (hostCfg.mirror.sisyphus.templatesFile != null) [
                    "-c"
                    "${hostCfg.mirror.sisyphus.templatesFile}"
                  ];
                  checkCmd = lib.escapeShellArgs (
                    [
                      (lib.getExe hostCfg.mirror.sisyphus.package)
                      "config"
                      "check"
                      "-c"
                      "${runtimePath}"
                    ]
                    ++ templatesArgs
                    ++ [
                      "-c"
                      "${hostCfg.mirror.sisyphus.configFile}"
                    ]
                  );
                in
                ''
                  echo "Validating Sisyphus KDL config for ${hostCfg.mirror.site}..."
                  ${checkCmd}
                ''
              ) mirrorHostList;
              workerBundleCheckSpec = pkgs.writeText "sisyphus-worker-bundle-check.json" (
                builtins.toJSON (
                  map (hostCfg: {
                    site = hostCfg.mirror.site;
                    worker_pkg = "${hostCfg.mirror.sisyphus.workerPackage}";
                    config_files = [
                      "${hostCfg.environment.etc."sisyphus/runtime.kdl".source}"
                    ]
                    ++ lib.optional (
                      hostCfg.mirror.sisyphus.templatesFile != null
                    ) "${hostCfg.mirror.sisyphus.templatesFile}"
                    ++ [ "${hostCfg.mirror.sisyphus.configFile}" ];
                  }) mirrorHostList
                )
              );
            in
            pkgs.runCommand "check-sisyphus-worker-tests"
              {
                nativeBuildInputs = [
                  workerPython
                  pkgs.git
                  pkgs.gnutar
                  pkgs.bash
                ];
              }
              ''
                set -euo pipefail
                export HOME=$(mktemp -d)
                export PYTHONPATH="${workerTestSrc}/python''${PYTHONPATH:+:$PYTHONPATH}"
                pytest -q -p no:cacheprovider ${workerTestSrc}/tests

                ${hostConfigChecks}

                python3 - ${workerBundleCheckSpec} <<'PY'
                import json, os, sys
                from pathlib import Path
                import sisyphus_schema

                entries = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
                for entry in entries:
                    cfg = sisyphus_schema.load_configs(entry["config_files"])
                    worker_root = Path(entry["worker_pkg"])
                    for repo in cfg["repos"]:
                        sync = repo["sync"]
                        if sync.get("type") != "command":
                            continue
                        script = sync.get("script") or ""
                        assert script.startswith("/opt/mirror-workers/"), (
                            f"{entry['site']}/{repo['name']}: unexpected script {script!r}"
                        )
                        rel = script.removeprefix("/opt/mirror-workers/")
                        target = worker_root / rel
                        assert target.is_file() and os.access(target, os.X_OK), (
                            f"{entry['site']}/{repo['name']}: worker binary missing or non-executable: {target}"
                        )
                PY

                touch "$out"
              '';
        }
        // inputs.deploy-rs.lib.${system}.deployChecks self.deploy
      );
    };
}
