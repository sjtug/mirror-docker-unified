# Pure Nix generators for monitoring stack configs (Prometheus, Alertmanager,
# Blackbox Exporter).
#
# Shared between fleet secret adapters (which substitute runtime placeholders
# such as `sops.placeholder.*`) and flake config-validation checks (which
# substitute fixture values and run promtool, amtool, and blackbox_exporter).
{ lib }:
{
  monitorUsername,
  monitorHostLabel ? "monitoring",
  nodeExporterJobName ? "node_exporter_monitoring",
  nodeExporterPort ? 9100,
  nodeExporterRole ? "monitoring",
  enableClickhouse ? true,
  telegramApiUrl ? "https://api.telegram.org",
  telegramChatId ? null,
  telegramProxyUrl ? null,
  telegramMessageThreadId ? null,
  rulesDir ? "/etc/prometheus/rules",
  monitorPasswordFile ? "/run/secrets/monitor_password",
  telegramBotTokenFile ? "/run/secrets/telegram_bot_token",
  publicProbePaths ? [ "/" ],
  ipv6ProbeSites ? [ ],
  mirrorHosts ? [ ],
}:
let
  quote = builtins.toJSON;

  publicTargets = lib.concatMap (
    h:
    map (path: {
      url = "https://${h.domain}${path}";
      inherit (h) host site;
    }) publicProbePaths
  ) mirrorHosts;

  ipv6PublicTargets = builtins.filter (t: builtins.elem t.site ipv6ProbeSites) publicTargets;

  # Single source of truth for both Prometheus scrape jobs and Blackbox auth probes.
  monitorEndpoints = [
    {
      jobName = "node_exporter_mirrors";
      path = "/monitor/node_exporter/metrics";
      service = "node_exporter";
      enabled = _: true;
    }
    {
      jobName = "cadvisor_mirrors";
      path = "/monitor/cadvisor/metrics";
      service = "cadvisor";
      enabled = _: true;
    }
    {
      jobName = "caddy_mirrors";
      path = "/monitor/caddy/metrics";
      service = "caddy";
      enabled = _: true;
      honorLabels = true;
    }
    {
      jobName = "sisyphus_mirrors";
      path = "/monitor/sisyphus/metrics";
      service = "sisyphus";
      enabled = _: true;
    }
    {
      jobName = "mirror_intel_mirrors";
      path = "/monitor/mirror-intel/metrics";
      service = "mirror-intel";
      enabled = h: h.hasMirrorIntel;
      fallback = true;
    }
    {
      jobName = "vector_mirrors";
      path = "/monitor/vector/metrics";
      service = "vector";
      enabled = h: h.hasVector;
    }
    {
      jobName = "rsync_gateway_mirrors";
      path = "/monitor/rsync-gateway/_metrics";
      service = "rsync-gateway";
      enabled = h: h.hasRsyncGateway;
    }
  ];

  mkMirrorScrapeJob =
    {
      jobName,
      metricsPath,
      hosts,
      fallback ? false,
      honorLabels ? false,
    }:
    lib.concatStringsSep "\n" (
      [
        "  - job_name: ${jobName}"
        "    scheme: https"
        "    metrics_path: ${quote metricsPath}"
      ]
      ++ lib.optional fallback "    fallback_scrape_protocol: PrometheusText0.0.4"
      ++ lib.optional honorLabels "    honor_labels: true"
      ++ [
        "    basic_auth:"
        "      username: ${quote monitorUsername}"
        "      password_file: ${monitorPasswordFile}"
        "    static_configs:"
      ]
      ++ lib.concatMap (h: [
        "      - targets: [${quote h.domain}]"
        "        labels:"
        "          host: ${h.host}"
        "          site: ${h.site}"
        "          role: mirror"
      ]) hosts
    );

  monitorTargets = lib.concatMap (
    h:
    map (p: {
      url = "https://${h.domain}${p.path}";
      inherit (h) host;
      inherit (p) service;
    }) (builtins.filter (p: p.enabled h) monitorEndpoints)
  ) mirrorHosts;

  activeMirrorScrapeJobs = lib.filter (j: j != null) (
    map (
      ep:
      let
        hosts = builtins.filter ep.enabled mirrorHosts;
      in
      if hosts == [ ] then
        null
      else
        mkMirrorScrapeJob {
          inherit (ep) jobName;
          inherit hosts;
          metricsPath = ep.path;
          fallback = ep.fallback or false;
          honorLabels = ep.honorLabels or false;
        }
    ) monitorEndpoints
  );

  mirrorScrapeJobsBlock = lib.optionalString (activeMirrorScrapeJobs != [ ]) (
    "\n" + lib.concatStringsSep "\n\n" activeMirrorScrapeJobs + "\n"
  );

  blackboxPublicHttpBlock = lib.optionalString (publicTargets != [ ]) ''

      - job_name: blackbox_public_http
        metrics_path: /probe
        params:
          module: [http_2xx_3xx]
        static_configs:
    ${lib.concatMapStringsSep "\n" (
      t:
      lib.concatStringsSep "\n" [
        "      - targets: [${quote t.url}]"
        "        labels:"
        "          host: ${t.host}"
        "          probe_group: public"
      ]
    ) publicTargets}
        relabel_configs:
          - source_labels: [__address__]
            target_label: __param_target
          - source_labels: [__param_target]
            target_label: instance
          - target_label: __address__
            replacement: blackbox-exporter:9115
  '';

  blackboxPublicHttpIpv6Block = lib.optionalString (ipv6PublicTargets != [ ]) ''

      - job_name: blackbox_public_http_ipv6
        metrics_path: /probe
        params:
          module: [http_2xx_3xx_ip6]
        static_configs:
    ${lib.concatMapStringsSep "\n" (
      t:
      lib.concatStringsSep "\n" [
        "      - targets: [${quote t.url}]"
        "        labels:"
        "          host: ${t.host}"
        "          probe_group: public_ipv6"
        "          ip_family: ipv6"
      ]
    ) ipv6PublicTargets}
        relabel_configs:
          - source_labels: [__address__]
            target_label: __param_target
          - source_labels: [__param_target]
            target_label: instance
          - target_label: __address__
            replacement: blackbox-exporter:9115
  '';

  blackboxMonitorAuthBlock = lib.optionalString (monitorTargets != [ ]) ''

      - job_name: blackbox_monitor_auth
        metrics_path: /probe
        params:
          module: [http_2xx_monitor_auth]
        static_configs:
    ${lib.concatMapStringsSep "\n" (
      t:
      lib.concatStringsSep "\n" [
        "      - targets: [${quote t.url}]"
        "        labels:"
        "          host: ${t.host}"
        "          probe_group: monitor"
        "          service: ${t.service}"
      ]
    ) monitorTargets}
        relabel_configs:
          - source_labels: [__address__]
            target_label: __param_target
          - source_labels: [__param_target]
            target_label: instance
          - target_label: __address__
            replacement: blackbox-exporter:9115
  '';

  clickhouseScrapeBlock = lib.optionalString enableClickhouse (
    "\n"
    + lib.concatStringsSep "\n" [
      "  - job_name: clickhouse"
      "    static_configs:"
      "      - targets: [\"clickhouse:9363\"]"
      "        labels:"
      "          host: ${monitorHostLabel}"
      "          role: monitoring"
    ]
    + "\n"
  );

  prometheusYml = ''
    global:
      scrape_interval: 30s
      scrape_timeout: 10s
      evaluation_interval: 30s
      external_labels:
        source: mirrors-monitor-prometheus
        monitor_host: ${monitorHostLabel}

    alerting:
      alertmanagers:
        - static_configs:
            - targets: ["alertmanager:9093"]

    rule_files:
      - ${rulesDir}/*.yml

    scrape_configs:
      - job_name: prometheus
        static_configs:
          - targets: ["localhost:9090"]
            labels:
              host: ${monitorHostLabel}
              role: monitoring

      - job_name: alertmanager
        static_configs:
          - targets: ["alertmanager:9093"]
            labels:
              host: ${monitorHostLabel}
              role: monitoring

      - job_name: blackbox_exporter
        static_configs:
          - targets: ["blackbox-exporter:9115"]
            labels:
              host: ${monitorHostLabel}
              role: monitoring
    ${clickhouseScrapeBlock}
      - job_name: ${nodeExporterJobName}
        # Preserve host labels emitted by remote textfile collectors.
        honor_labels: true
        static_configs:
          - targets: ["node-exporter:${toString nodeExporterPort}"]
            labels:
              host: ${monitorHostLabel}
              role: ${nodeExporterRole}
    ${mirrorScrapeJobsBlock}${blackboxPublicHttpBlock}${blackboxPublicHttpIpv6Block}${blackboxMonitorAuthBlock}
  '';

  alertmanagerYml =
    if telegramChatId == null then
      lib.concatStringsSep "\n" [
        "global:"
        "  resolve_timeout: 5m"
        ""
        "route:"
        "  group_by: ['alertname', 'job', 'instance', 'severity']"
        "  group_wait: 30s"
        "  group_interval: 5m"
        "  repeat_interval: 4h"
        "  receiver: default"
        ""
        "receivers:"
        "  - name: default"
        ""
      ]
    else
      lib.concatStringsSep "\n" (
        [
          "global:"
          "  resolve_timeout: 5m"
          ""
          "route:"
          "  group_by: ['alertname', 'job', 'instance', 'severity']"
          "  group_wait: 30s"
          "  group_interval: 5m"
          "  repeat_interval: 4h"
          "  receiver: telegram"
          ""
          "receivers:"
          "  - name: telegram"
          "    telegram_configs:"
          "      - api_url: ${quote telegramApiUrl}"
          "        bot_token_file: ${telegramBotTokenFile}"
          "        chat_id: ${toString telegramChatId}"
        ]
        ++ lib.optional (
          telegramMessageThreadId != null
        ) "        message_thread_id: ${toString telegramMessageThreadId}"
        ++ lib.optionals (telegramProxyUrl != null) [
          "        http_config:"
          "          proxy_url: ${quote telegramProxyUrl}"
        ]
        ++ [
          "        send_resolved: true"
          "        message: |-"
          "          {{ if eq .Status \"firing\" }}FIRING{{ else }}RESOLVED{{ end }} {{ len .Alerts }} alert(s)"
          "          {{ range .Alerts }}"
          "          {{ .Labels.alertname }}{{ if .Labels.severity }} [{{ .Labels.severity }}]{{ end }}"
          "          {{ if .Labels.host }}host={{ .Labels.host }} {{ end }}{{ if .Labels.instance }}instance={{ .Labels.instance }}{{ end }}"
          "          {{ if .Annotations.summary }}{{ .Annotations.summary }}{{ end }}"
          "          {{ if .Annotations.description }}{{ .Annotations.description }}{{ end }}"
          "          {{ end }}"
          ""
        ]
      );

  blackboxYml = ''
    modules:
      http_2xx_3xx:
        prober: http
        timeout: 10s
        http:
          method: GET
          preferred_ip_protocol: ip4
          valid_status_codes: [200, 204, 301, 302, 303, 307, 308]
          follow_redirects: true
          fail_if_ssl: false
          fail_if_not_ssl: false

      http_2xx_3xx_ip6:
        prober: http
        timeout: 10s
        http:
          method: GET
          preferred_ip_protocol: ip6
          ip_protocol_fallback: false
          valid_status_codes: [200, 204, 301, 302, 303, 307, 308]
          follow_redirects: true
          fail_if_ssl: false
          fail_if_not_ssl: false

      http_2xx_monitor_auth:
        prober: http
        timeout: 10s
        http:
          method: GET
          preferred_ip_protocol: ip4
          valid_status_codes: [200]
          follow_redirects: true
          basic_auth:
            username: ${quote monitorUsername}
            password_file: ${monitorPasswordFile}
  '';
in
{
  inherit prometheusYml alertmanagerYml blackboxYml;
}
