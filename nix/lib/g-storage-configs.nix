# Pure Nix generators for g-storage monitoring configs (Prometheus,
# Alertmanager, Blackbox Exporter).
#
# Shared between the g-storage system-manager module (which substitutes
# `sops.placeholder.*` at activation time via `sops.templates`) and the flake's
# config-validation checks (which substitute fixture values and run promtool,
# amtool, and blackbox_exporter --config.check).
{ lib }:
{
  monitorUsername,
  telegramApiUrl ? "https://api.telegram.org",
  telegramChatId ? null,
  telegramProxyUrl ? "http://mihomo:7890",
  telegramMessageThreadId ? null,
  telegramEnabled ? true,
  ipv6ProbeSites ? [ "zhiyuan" ],
}:
let
  quote = builtins.toJSON;

  mirrorHosts = [
    {
      domain = "mirror.sjtu.edu.cn";
      host = "mirror-siyuan";
      site = "siyuan";
      hasMirrorIntel = true;
      hasRsyncGateway = true;
    }
    {
      domain = "mirrors.sjtug.sjtu.edu.cn";
      host = "mirror-zhiyuan";
      site = "zhiyuan";
      hasMirrorIntel = true;
      hasRsyncGateway = true;
    }
    {
      domain = "ftp.sjtu.edu.cn";
      host = "mirror-ftp";
      site = "ftp";
      hasMirrorIntel = false;
      hasRsyncGateway = false;
    }
  ];

  publicTargets = [
    {
      url = "https://mirror.sjtu.edu.cn/";
      host = "mirror-siyuan";
      site = "siyuan";
    }
    {
      url = "https://mirror.sjtu.edu.cn/archlinux/";
      host = "mirror-siyuan";
      site = "siyuan";
    }
    {
      url = "https://mirror.sjtu.edu.cn/ubuntu/";
      host = "mirror-siyuan";
      site = "siyuan";
    }
    {
      url = "https://mirrors.sjtug.sjtu.edu.cn/";
      host = "mirror-zhiyuan";
      site = "zhiyuan";
    }
    {
      url = "https://mirrors.sjtug.sjtu.edu.cn/archlinux/";
      host = "mirror-zhiyuan";
      site = "zhiyuan";
    }
    {
      url = "https://mirrors.sjtug.sjtu.edu.cn/ubuntu/";
      host = "mirror-zhiyuan";
      site = "zhiyuan";
    }
    {
      url = "https://ftp.sjtu.edu.cn/";
      host = "mirror-ftp";
      site = "ftp";
    }
    {
      url = "https://ftp.sjtu.edu.cn/archlinux/";
      host = "mirror-ftp";
      site = "ftp";
    }
    {
      url = "https://ftp.sjtu.edu.cn/ubuntu/";
      host = "mirror-ftp";
      site = "ftp";
    }
  ];

  ipv6PublicTargets = builtins.filter (t: builtins.elem t.site ipv6ProbeSites) publicTargets;

  monitorPaths = [
    {
      path = "/monitor/node_exporter/metrics";
      service = "node_exporter";
      enabled = _: true;
    }
    {
      path = "/monitor/cadvisor/metrics";
      service = "cadvisor";
      enabled = _: true;
    }
    {
      path = "/monitor/caddy/metrics";
      service = "caddy";
      enabled = _: true;
    }
    {
      path = "/monitor/sisyphus/metrics";
      service = "sisyphus";
      enabled = _: true;
    }
    {
      path = "/monitor/mirror-intel/metrics";
      service = "mirror-intel";
      enabled = h: h.hasMirrorIntel;
    }
    {
      path = "/monitor/vector/metrics";
      service = "vector";
      enabled = _: true;
    }
    {
      path = "/monitor/rsync-gateway/_metrics";
      service = "rsync-gateway";
      enabled = h: h.hasRsyncGateway;
    }
  ];

  mkMirrorScrapeJob =
    {
      jobName,
      metricsPath,
      hosts ? mirrorHosts,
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
        "      password_file: /run/secrets/monitor_password"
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
    }) (builtins.filter (p: p.enabled h) monitorPaths)
  ) mirrorHosts;

  prometheusYml = ''
    global:
      scrape_interval: 30s
      scrape_timeout: 10s
      evaluation_interval: 30s
      external_labels:
        source: mirrors-monitor-prometheus
        monitor_host: g-storage

    alerting:
      alertmanagers:
        - static_configs:
            - targets: ["alertmanager:9093"]

    rule_files:
      - /etc/prometheus/rules/*.yml

    scrape_configs:
      - job_name: prometheus
        static_configs:
          - targets: ["localhost:9090"]
            labels:
              host: g-storage
              role: monitoring

      - job_name: alertmanager
        static_configs:
          - targets: ["alertmanager:9093"]
            labels:
              host: g-storage
              role: monitoring

      - job_name: blackbox_exporter
        static_configs:
          - targets: ["blackbox-exporter:9115"]
            labels:
              host: g-storage
              role: monitoring

      - job_name: clickhouse
        static_configs:
          - targets: ["clickhouse:9363"]
            labels:
              host: g-storage
              role: monitoring

      - job_name: node_exporter_g_storage
        # Preserve host labels emitted by remote textfile collectors.
        honor_labels: true
        static_configs:
          - targets: ["node-exporter:9100"]
            labels:
              host: g-storage
              role: storage

    ${mkMirrorScrapeJob {
      jobName = "node_exporter_mirrors";
      metricsPath = "/monitor/node_exporter/metrics";
    }}

    ${mkMirrorScrapeJob {
      jobName = "cadvisor_mirrors";
      metricsPath = "/monitor/cadvisor/metrics";
    }}

    ${mkMirrorScrapeJob {
      jobName = "caddy_mirrors";
      metricsPath = "/monitor/caddy/metrics";
      honorLabels = true;
    }}

    ${mkMirrorScrapeJob {
      jobName = "sisyphus_mirrors";
      metricsPath = "/monitor/sisyphus/metrics";
    }}

    ${mkMirrorScrapeJob {
      jobName = "mirror_intel_mirrors";
      metricsPath = "/monitor/mirror-intel/metrics";
      hosts = builtins.filter (h: h.hasMirrorIntel) mirrorHosts;
      fallback = true;
    }}

    ${mkMirrorScrapeJob {
      jobName = "vector_mirrors";
      metricsPath = "/monitor/vector/metrics";
    }}

    ${mkMirrorScrapeJob {
      jobName = "rsync_gateway_mirrors";
      metricsPath = "/monitor/rsync-gateway/_metrics";
      hosts = builtins.filter (h: h.hasRsyncGateway) mirrorHosts;
    }}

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
    ${lib.optionalString (ipv6PublicTargets != [ ]) ''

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
    ''}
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

  alertmanagerYml =
    if telegramEnabled then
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
          "        bot_token_file: /run/secrets/telegram_bot_token"
          "        chat_id: ${toString telegramChatId}"
        ]
        ++ lib.optional (
          telegramMessageThreadId != null
        ) "        message_thread_id: ${toString telegramMessageThreadId}"
        ++ [
          "        http_config:"
          "          proxy_url: ${quote telegramProxyUrl}"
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
      )
    else
      ''
        global:
          resolve_timeout: 5m

        route:
          receiver: "null"
          group_by: ['alertname', 'job', 'instance', 'severity']
          group_wait: 30s
          group_interval: 5m
          repeat_interval: 4h

        receivers:
          - name: "null"
      '';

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
            password_file: /run/secrets/monitor_password
  '';
in
{
  inherit prometheusYml alertmanagerYml blackboxYml;
}
