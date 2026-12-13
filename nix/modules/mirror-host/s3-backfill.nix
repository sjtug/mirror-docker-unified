# Demand-driven S3 artifact backfill service for mirror-intel endpoints.
#
# Queries centralized ClickHouse over strict mTLS for timed-out
# mirror-intel download tasks (and hot large nix-channels/store NARs), checks
# S3 existence via HeadObject, streams verified immutable artifacts into an
# ephemeral RuntimeDirectory, and uploads them to S3 via multipart PUT.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.mirror;
  bfCfg = cfg.s3Backfill;
  mihomoCfg = config.services.mihomo;

  pythonEnv = pkgs.python3.withPackages (ps: [
    ps.boto3
  ]);

  defaultAllowlist = {
    "nix-channels/store" = {
      origin = "https://cache.nixos.org";
      pathRegex = ''^(nar/[0-9a-z]+\.nar(\.(zst|xz|bz2|gz))?|[0-9a-z]{32}\.narinfo)$'';
      useProxy = true;
    };
    "rust-static" = {
      origin = "https://static.rust-lang.org";
      pathRegex = ''^dist/[A-Za-z0-9._/+:@-]+\.(tar\.(gz|xz|zst)|msi|pkg|exe|dmg)$'';
      useProxy = true;
    };
    "flathub" = {
      origin = "https://dl.flathub.org/repo";
      pathRegex = ''^(objects/[0-9a-f]{2}/[0-9a-f]+\.(filez|dirtree|dirmeta|commit)|deltas/[A-Za-z0-9._/+=-]+)$'';
      useProxy = true;
    };
    "crates.io" = {
      origin = "https://static.crates.io";
      pathRegex = ''^crates/[A-Za-z0-9._/-]+\.crate$'';
      useProxy = false;
    };
    "pypi-packages" = {
      origin = "https://files.pythonhosted.org/packages";
      pathRegex = "^[0-9a-f]{2}/[0-9a-f]{2}/[0-9a-f]+/[A-Za-z0-9._+@%-]+$";
      useProxy = true;
    };
    "pytorch-wheels" = {
      origin = "https://download.pytorch.org/whl";
      pathRegex = ''^[A-Za-z0-9._/+@%-]+\.(whl|tar\.gz)$'';
      useProxy = true;
    };
    "download.flutter.io" = {
      origin = "https://storage.googleapis.com/download.flutter.io";
      pathRegex = ''^[A-Za-z0-9._/+@%-]+\.(zip|tar\.(xz|gz)|jar|pom|aar)$'';
      useProxy = true;
    };
    "flutter_infra" = {
      origin = "https://storage.googleapis.com/flutter_infra_release";
      pathRegex = ''^[A-Za-z0-9._/+@%-]+\.(zip|tar\.(xz|gz))$'';
      useProxy = true;
    };
    "guix" = {
      origin = "https://ci.guix.gnu.org";
      pathRegex = ''^(nar/[A-Za-z0-9._/-]+|[0-9a-z]{32}\.narinfo)$'';
      useProxy = true;
    };
  };

  mkBackfillConfigJson =
    {
      clickhouseHost,
      clickhousePort,
      serverName ? bfCfg.clickhouse.serverName,
      caCert,
      clientCert,
      clientKey,
    }:
    builtins.toJSON {
      clickhouse = {
        host = clickhouseHost;
        port = clickhousePort;
        inherit
          serverName
          caCert
          clientCert
          clientKey
          ;
        database = bfCfg.clickhouse.database;
        timeoutSeconds = bfCfg.clickhouse.timeoutSeconds;
      };
      s3 = {
        endpoint = bfCfg.s3.endpoint;
        bucket = bfCfg.s3.bucket;
        region = bfCfg.s3.region;
        acl = bfCfg.s3.acl;
      };
      proxyUrl =
        if bfCfg.proxyUrl != null then
          bfCfg.proxyUrl
        else if mihomoCfg.enable then
          "http://${mihomoCfg.localBindAddress}:${toString mihomoCfg.httpPort}"
        else
          null;
      enabledStorages = bfCfg.enabledStorages;
      allowlist = bfCfg.allowlist;
      lookbackHours = bfCfg.lookbackHours;
      maxTimeoutCandidates = bfCfg.maxTimeoutCandidates;
      hotNixNar = {
        enable = bfCfg.hotNixNar.enable;
        hosts = bfCfg.hotNixNar.hosts;
        minBytes = bfCfg.hotNixNar.minBytes;
        minHits = bfCfg.hotNixNar.minHits;
        maxCandidates = bfCfg.hotNixNar.maxCandidates;
      };
      limits = {
        workers = bfCfg.workers;
        maxUploadsPerRun = bfCfg.maxUploadsPerRun;
        maxBytesPerRun = bfCfg.maxBytesPerRun;
        maxFileBytes = bfCfg.maxFileBytes;
        downloadTimeoutSeconds = bfCfg.downloadTimeoutSeconds;
        connectTimeoutSeconds = bfCfg.connectTimeoutSeconds;
      };
      stateFile = "${bfCfg.stateDir}/state.json";
      tmpDir = bfCfg.runtimeDir;
      textfilePath =
        if bfCfg.metricsTextfileDir != null then
          "${bfCfg.metricsTextfileDir}/mirror_s3_backfill.prom"
        else
          null;
      dryRun = bfCfg.dryRun;
    };

  generatedConfig = pkgs.writeText "mirror-s3-backfill-${cfg.site}-check.json" (mkBackfillConfigJson {
    clickhouseHost = if bfCfg.clickhouse.host != null then bfCfg.clickhouse.host else "127.0.0.1";
    clickhousePort = if bfCfg.clickhouse.port != null then bfCfg.clickhouse.port else 8443;
    caCert = "/run/secrets/log-tls/ca.crt";
    clientCert = "/run/secrets/log-tls/client.crt";
    clientKey = "/run/secrets/log-tls/client.key";
  });

  backfillScript = pkgs.writeScript "mirror-s3-backfill" ''
    #!${pythonEnv}/bin/python3
    import argparse
    import concurrent.futures
    import http.client
    import ipaddress
    import json
    import os
    import re
    import socket
    import ssl
    import sys
    import tempfile
    import threading
    import time
    import urllib.error
    import urllib.parse
    import urllib.request
    from pathlib import Path
    from typing import Any

    import boto3
    from boto3.s3.transfer import TransferConfig
    from botocore.config import Config as BotoConfig
    from botocore.exceptions import ClientError

    USER_AGENT = "sjtug-mirror-s3-backfill/0.1"
    MAX_PATH_LEN = 512
    CHUNK_BYTES = 1024 * 1024
    DEFAULT_COOLDOWN_TRANSIENT = 3600
    DEFAULT_COOLDOWN_PERMANENT = 86400
    DEFAULT_COOLDOWN_OVERSIZE = 7 * 86400


    def validate_candidate(
        storage: str,
        origin: str,
        rel_path: str,
        allowlist: dict[str, dict[str, Any]],
        enabled_storages: set[str],
    ) -> tuple[str, str, str, dict[str, Any]] | None:
        storage = (storage or "").strip().strip("/")
        if not storage or storage not in enabled_storages or storage not in allowlist:
            return None
        spec = allowlist[storage]
        canonical_origin = spec["origin"].rstrip("/")
        if origin and origin.rstrip("/") != canonical_origin:
            return None

        if not rel_path or len(rel_path) > MAX_PATH_LEN:
            return None
        if rel_path.startswith("/") or "\\" in rel_path or "?" in rel_path or "#" in rel_path:
            return None
        if any(ord(ch) <= 32 or ord(ch) == 127 for ch in rel_path):
            return None
        parts = rel_path.split("/")
        if any(p in ("", ".", "..") for p in parts):
            return None

        regex = spec.get("pathRegex")
        if not regex or re.fullmatch(regex, rel_path) is None:
            return None

        s3_key = f"{storage}/{rel_path}"
        return storage, canonical_origin, rel_path, {"s3_key": s3_key, **spec}


    def query_clickhouse_mtls(ch_cfg: dict[str, Any], sql: str) -> list[dict[str, Any]]:
        ctx = ssl.create_default_context(cafile=ch_cfg["caCert"])
        ctx.minimum_version = ssl.TLSVersion.TLSv1_2
        ctx.load_cert_chain(certfile=ch_cfg["clientCert"], keyfile=ch_cfg["clientKey"])

        timeout = float(ch_cfg.get("timeoutSeconds", 60))
        server_name = ch_cfg["serverName"]
        port = int(ch_cfg["port"])
        host = ch_cfg["host"]
        database = urllib.parse.quote(ch_cfg.get("database", "mirror_logs"), safe="")

        raw_sock = socket.create_connection((host, port), timeout=timeout)
        conn = http.client.HTTPSConnection(server_name, port, context=ctx, timeout=timeout)
        try:
            conn.sock = ctx.wrap_socket(raw_sock, server_hostname=server_name)
            conn.request(
                "POST",
                f"/?database={database}",
                body=sql.encode("utf-8"),
                headers={
                    "Content-Type": "text/plain; charset=utf-8",
                    "User-Agent": USER_AGENT,
                },
            )
            resp = conn.getresponse()
            body = resp.read().decode("utf-8", errors="replace")
            if resp.status != 200:
                raise RuntimeError(f"ClickHouse HTTP {resp.status}: {body[:400]}")
        finally:
            conn.close()

        rows: list[dict[str, Any]] = []
        for line in body.splitlines():
            line = line.strip()
            if line:
                rows.append(json.loads(line))
        return rows


    def build_timeout_query(lookback_hours: int, limit: int) -> str:
        return f"""
    SELECT
      JSONExtractString(message, 'storage') AS storage,
      JSONExtractString(message, 'origin') AS origin,
      JSONExtractString(message, 'path') AS path,
      count() AS hits
    FROM service_logs
    WHERE ts >= now() - INTERVAL {int(lookback_hours)} HOUR
      AND unit = 'mirror-intel.service'
      AND position(message, '[DOWNLOAD - EVENT] failed to download task') > 0
      AND position(message, 'Timeout') > 0
    GROUP BY storage, origin, path
    ORDER BY hits DESC
    LIMIT {int(limit)}
    FORMAT JSONEachRow
    """


    def build_hot_nix_nar_query(
        lookback_hours: int,
        min_bytes: int,
        min_hits: int,
        limit: int,
        hosts: list[str] | None = None,
    ) -> str:
        host_filter = ""
        if hosts:
            safe_hosts = []
            for h in hosts:
                if not re.fullmatch(r"[A-Za-z0-9._-]+", h):
                    raise ValueError(f"Invalid ClickHouse host filter value: {h!r}")
                safe_hosts.append(f"'{h}'")
            host_filter = f"  AND host IN ({', '.join(safe_hosts)})\n"
        return f"""
    SELECT
      'nix-channels/store' AS storage,
      'https://cache.nixos.org' AS origin,
      substring(splitByChar('?', uri)[1], length('/nix-channels/store/') + 1) AS path,
      count() AS hits
    FROM caddy_access
    WHERE ts >= now() - INTERVAL {int(lookback_hours)} HOUR
    {host_filter}  AND status = 200
      AND startsWith(uri, '/nix-channels/store/nar/')
      AND size >= {int(min_bytes)}
    GROUP BY path
    HAVING hits >= {int(min_hits)}
    ORDER BY sum(size) DESC
    LIMIT {int(limit)}
    FORMAT JSONEachRow
    """


    class SafeRedirectHandler(urllib.request.HTTPRedirectHandler):
        max_redirections = 5

        def redirect_request(self, req, fp, code, msg, headers, newurl):
            parsed = urllib.parse.urlparse(newurl)
            if parsed.scheme not in ("http", "https"):
                raise urllib.error.URLError(f"Blocked redirect to unsupported scheme: {parsed.scheme}")
            host = (parsed.hostname or "").strip().lower()
            if not host or host in ("localhost", "localhost.localdomain") or host.endswith(".internal"):
                raise urllib.error.URLError(f"Blocked redirect to internal host: {host}")
            try:
                ip = ipaddress.ip_address(host)
                if ip.is_private or ip.is_loopback or ip.is_link_local or ip.is_reserved:
                    raise urllib.error.URLError(f"Blocked redirect to non-public IP: {host}")
            except ValueError:
                pass
            return super().redirect_request(req, fp, code, msg, headers, newurl)


    def make_s3_client(s3_cfg: dict[str, Any]):
        os.environ.setdefault("AWS_REQUEST_CHECKSUM_CALCULATION", "when_required")
        os.environ.setdefault("AWS_RESPONSE_CHECKSUM_VALIDATION", "when_required")
        boto_kwargs: dict[str, Any] = {
            "proxies": {},
            "connect_timeout": 15,
            "read_timeout": 120,
            "retries": {"max_attempts": 3, "mode": "standard"},
            "s3": {"addressing_style": "path"},
        }
        try:
            boto_cfg = BotoConfig(
                request_checksum_calculation="when_required",
                response_checksum_validation="when_required",
                **boto_kwargs,
            )
        except TypeError:
            boto_cfg = BotoConfig(**boto_kwargs)
        return boto3.client(
            "s3",
            endpoint_url=s3_cfg["endpoint"],
            region_name=s3_cfg.get("region", "us-east-1"),
            config=boto_cfg,
        )


    def s3_object_exists(s3_client: Any, bucket: str, key: str) -> bool:
        try:
            s3_client.head_object(Bucket=bucket, Key=key)
            return True
        except ClientError as exc:
            err_code = str(exc.response.get("Error", {}).get("Code", ""))
            status = exc.response.get("ResponseMetadata", {}).get("HTTPStatusCode")
            if status == 404 or err_code in ("404", "NoSuchKey", "NotFound"):
                return False
            raise


    def download_verified(
        url: str,
        dst_path: str,
        proxy_url: str | None,
        max_file_bytes: int,
        connect_timeout: float,
        total_timeout: float,
    ) -> tuple[int, str]:
        handlers: list[Any] = [SafeRedirectHandler()]
        if proxy_url:
            handlers.append(urllib.request.ProxyHandler({"http": proxy_url, "https": proxy_url}))
        else:
            handlers.append(urllib.request.ProxyHandler({}))
        opener = urllib.request.build_opener(*handlers)
        req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})

        deadline = time.monotonic() + total_timeout
        written = 0
        with opener.open(req, timeout=connect_timeout) as resp:
            status = getattr(resp, "status", resp.getcode())
            if status != 200:
                raise urllib.error.HTTPError(url, status, f"Unexpected HTTP {status}", resp.headers, None)

            cl_header = resp.headers.get("Content-Length")
            expected_len: int | None = None
            if cl_header is not None:
                expected_len = int(cl_header.strip())
                if expected_len <= 0:
                    raise ValueError(f"Refusing empty upstream object (Content-Length={expected_len})")
                if expected_len > max_file_bytes:
                    raise OverflowError(
                        f"Upstream Content-Length {expected_len} exceeds max_file_bytes {max_file_bytes}"
                    )

            content_type = (resp.headers.get("Content-Type") or "application/octet-stream").split(";", 1)[0].strip()
            if not content_type:
                content_type = "application/octet-stream"

            with open(dst_path, "wb") as fh:
                while True:
                    if time.monotonic() > deadline:
                        raise TimeoutError(f"Download exceeded wall-clock limit ({total_timeout:.0f}s)")
                    chunk = resp.read(CHUNK_BYTES)
                    if not chunk:
                        break
                    written += len(chunk)
                    if written > max_file_bytes:
                        raise OverflowError(
                            f"Downloaded size {written} exceeds max_file_bytes {max_file_bytes}"
                        )
                    fh.write(chunk)

        if written == 0:
            raise ValueError("Refusing to upload zero-byte file")
        if expected_len is not None and written != expected_len:
            raise IOError(f"Truncated download: got {written} bytes, expected {expected_len}")
        return written, content_type


    def load_state(path: Path, now: float) -> dict[str, dict[str, Any]]:
        if not path.is_file():
            return {}
        try:
            raw = json.loads(path.read_text(encoding="utf-8"))
        except Exception:
            return {}
        cooldowns = raw.get("cooldowns", {}) if isinstance(raw, dict) else {}
        return {
            k: v
            for k, v in cooldowns.items()
            if isinstance(v, dict) and float(v.get("until", 0)) > now
        }


    def save_state(path: Path, cooldowns: dict[str, dict[str, Any]]) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        tmp = path.with_suffix(".json.tmp")
        tmp.write_text(
            json.dumps({"cooldowns": cooldowns}, sort_keys=True, indent=2) + "\n",
            encoding="utf-8",
        )
        os.replace(tmp, path)


    def write_metrics(
        path_str: str | None,
        storages: list[str],
        stats: dict[str, dict[str, int]],
        duration_sec: float,
        success: bool,
    ) -> None:
        if not path_str:
            return
        path = Path(path_str)
        if not path.parent.is_dir():
            return
        lines = [
            "# HELP mirror_s3_backfill_last_run_timestamp_seconds Unix timestamp of last mirror-s3-backfill completion.",
            "# TYPE mirror_s3_backfill_last_run_timestamp_seconds gauge",
            f"mirror_s3_backfill_last_run_timestamp_seconds {time.time():.3f}",
            "# HELP mirror_s3_backfill_last_run_success Whether the last mirror-s3-backfill run succeeded (1=yes, 0=no).",
            "# TYPE mirror_s3_backfill_last_run_success gauge",
            f"mirror_s3_backfill_last_run_success {1 if success else 0}",
            "# HELP mirror_s3_backfill_duration_seconds Wall-clock duration of the last mirror-s3-backfill run.",
            "# TYPE mirror_s3_backfill_duration_seconds gauge",
            f"mirror_s3_backfill_duration_seconds {duration_sec:.3f}",
            "# HELP mirror_s3_backfill_candidates Number of validated candidates evaluated in the last run.",
            "# TYPE mirror_s3_backfill_candidates gauge",
            "# HELP mirror_s3_backfill_uploaded_files Number of objects uploaded to S3 in the last run.",
            "# TYPE mirror_s3_backfill_uploaded_files gauge",
            "# HELP mirror_s3_backfill_uploaded_bytes Total bytes uploaded to S3 in the last run.",
            "# TYPE mirror_s3_backfill_uploaded_bytes gauge",
            "# HELP mirror_s3_backfill_skipped_exists Number of candidates already present in S3.",
            "# TYPE mirror_s3_backfill_skipped_exists gauge",
            "# HELP mirror_s3_backfill_failed_files Number of candidate backfills that failed in the last run.",
            "# TYPE mirror_s3_backfill_failed_files gauge",
        ]
        for storage in sorted(set(storages) | set(stats.keys())):
            s = stats.get(storage, {})
            lbl = storage.replace("\\", "\\\\").replace('"', '\\"')
            lines.append(f'mirror_s3_backfill_candidates{{storage="{lbl}"}} {s.get("candidates", 0)}')
            lines.append(f'mirror_s3_backfill_uploaded_files{{storage="{lbl}"}} {s.get("uploaded_files", 0)}')
            lines.append(f'mirror_s3_backfill_uploaded_bytes{{storage="{lbl}"}} {s.get("uploaded_bytes", 0)}')
            lines.append(f'mirror_s3_backfill_skipped_exists{{storage="{lbl}"}} {s.get("skipped_exists", 0)}')
            lines.append(f'mirror_s3_backfill_failed_files{{storage="{lbl}"}} {s.get("failed_files", 0)}')

        tmp = path.with_suffix(".prom.tmp")
        tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)


    def main() -> int:
        if hasattr(sys.stdout, "reconfigure"):
            sys.stdout.reconfigure(line_buffering=True)
        if hasattr(sys.stderr, "reconfigure"):
            sys.stderr.reconfigure(line_buffering=True)
        parser = argparse.ArgumentParser(description="Backfill timed-out/hot mirror-intel artifacts into S3.")
        parser.add_argument("--config", required=True, help="Path to JSON config file.")
        parser.add_argument("--dry-run", action="store_true", help="Check ClickHouse + S3 HeadObject without uploading.")
        parser.add_argument(
            "--candidates-file",
            default=None,
            help="Optional JSONL file of {storage, origin, path} candidates (skips ClickHouse query).",
        )
        args = parser.parse_args()

        cfg = json.loads(Path(args.config).read_text(encoding="utf-8"))
        dry_run = bool(cfg.get("dryRun", False) or args.dry_run)
        t0 = time.monotonic()
        now = time.time()

        enabled_storages = set(cfg["enabledStorages"])
        allowlist = cfg["allowlist"]
        limits = cfg["limits"]
        state_path = Path(cfg["stateFile"])
        tmp_dir = Path(cfg["tmpDir"])
        tmp_dir.mkdir(parents=True, exist_ok=True)

        stats: dict[str, dict[str, int]] = {
            s: {
                "candidates": 0,
                "uploaded_files": 0,
                "uploaded_bytes": 0,
                "skipped_exists": 0,
                "skipped_cooldown": 0,
                "failed_files": 0,
            }
            for s in enabled_storages
        }

        cooldowns = load_state(state_path, now)
        run_ok = False
        try:
            raw_rows: list[dict[str, Any]] = []
            if args.candidates_file:
                for line in Path(args.candidates_file).read_text(encoding="utf-8").splitlines():
                    line = line.strip()
                    if line:
                        raw_rows.append(json.loads(line))
            else:
                ch_cfg = cfg["clickhouse"]
                raw_rows.extend(
                    query_clickhouse_mtls(
                        ch_cfg,
                        build_timeout_query(cfg["lookbackHours"], cfg["maxTimeoutCandidates"]),
                    )
                )
                hot_cfg = cfg.get("hotNixNar", {})
                if hot_cfg.get("enable") and "nix-channels/store" in enabled_storages:
                    raw_rows.extend(
                        query_clickhouse_mtls(
                            ch_cfg,
                            build_hot_nix_nar_query(
                                cfg["lookbackHours"],
                                hot_cfg["minBytes"],
                                hot_cfg["minHits"],
                                hot_cfg["maxCandidates"],
                                hot_cfg.get("hosts") or None,
                            ),
                        )
                    )

            dedup: dict[str, tuple[str, str, str, dict[str, Any]]] = {}
            rejected = 0
            for row in raw_rows:
                item = validate_candidate(
                    str(row.get("storage", "")),
                    str(row.get("origin", "")),
                    str(row.get("path", "")),
                    allowlist,
                    enabled_storages,
                )
                if item is None:
                    rejected += 1
                    continue
                s3_key = item[3]["s3_key"]
                if s3_key not in dedup:
                    dedup[s3_key] = item

            candidates = list(dedup.values())
            for storage, _origin, _rel, _spec in candidates:
                stats[storage]["candidates"] += 1

            print(
                f"mirror-s3-backfill: fetched={len(raw_rows)} validated={len(candidates)} "
                f"rejected_or_disabled={rejected} dry_run={dry_run}"
            )

            s3_cfg = cfg["s3"]
            bucket = s3_cfg["bucket"]
            transfer_cfg = TransferConfig(
                multipart_threshold=32 * 1024 * 1024,
                multipart_chunksize=32 * 1024 * 1024,
                max_concurrency=4,
            )

            lock = threading.Lock()
            budget_uploads = 0
            budget_bytes = 0
            max_uploads = int(limits["maxUploadsPerRun"])
            max_bytes = int(limits["maxBytesPerRun"])
            max_file_bytes = int(limits["maxFileBytes"])
            dl_timeout = float(limits["downloadTimeoutSeconds"])
            conn_timeout = float(limits["connectTimeoutSeconds"])
            proxy_url = cfg.get("proxyUrl")
            s3_acl = s3_cfg.get("acl")

            thread_local = threading.local()

            def get_s3():
                client = getattr(thread_local, "s3", None)
                if client is None:
                    client = make_s3_client(s3_cfg)
                    thread_local.s3 = client
                return client

            def process_one(item: tuple[str, str, str, dict[str, Any]]) -> None:
                nonlocal budget_uploads, budget_bytes
                storage, origin, rel_path, spec = item
                s3_key = spec["s3_key"]

                with lock:
                    if budget_uploads >= max_uploads or budget_bytes >= max_bytes:
                        return
                    if s3_key in cooldowns:
                        stats[storage]["skipped_cooldown"] += 1
                        return

                s3 = get_s3()
                try:
                    if s3_object_exists(s3, bucket, s3_key):
                        with lock:
                            stats[storage]["skipped_exists"] += 1
                        return
                except Exception as exc:
                    print(f"WARN head_object failed key={s3_key}: {exc}", file=sys.stderr)
                    with lock:
                        stats[storage]["failed_files"] += 1
                    return

                url = f"{origin}/{rel_path}"
                if dry_run:
                    print(f"DRY-RUN would backfill key={s3_key} from={url}")
                    with lock:
                        budget_uploads += 1
                    return

                use_proxy = proxy_url if spec.get("useProxy", True) else None
                fd, tmp_file = tempfile.mkstemp(prefix="bf-", dir=str(tmp_dir))
                os.close(fd)
                try:
                    size_bytes, content_type = download_verified(
                        url=url,
                        dst_path=tmp_file,
                        proxy_url=use_proxy,
                        max_file_bytes=max_file_bytes,
                        connect_timeout=conn_timeout,
                        total_timeout=dl_timeout,
                    )
                    extra_args: dict[str, Any] = {"ContentType": content_type}
                    if s3_acl:
                        extra_args["ACL"] = s3_acl
                    s3.upload_file(
                        Filename=tmp_file,
                        Bucket=bucket,
                        Key=s3_key,
                        ExtraArgs=extra_args,
                        Config=transfer_cfg,
                    )
                    with lock:
                        budget_uploads += 1
                        budget_bytes += size_bytes
                        stats[storage]["uploaded_files"] += 1
                        stats[storage]["uploaded_bytes"] += size_bytes
                    print(
                        f"UPLOADED key={s3_key} bytes={size_bytes} content_type={content_type}"
                    )
                except urllib.error.HTTPError as exc:
                    ttl = DEFAULT_COOLDOWN_PERMANENT if exc.code in (403, 404, 410, 451) else DEFAULT_COOLDOWN_TRANSIENT
                    print(f"WARN download HTTP {exc.code} key={s3_key}: {exc}", file=sys.stderr)
                    with lock:
                        stats[storage]["failed_files"] += 1
                        cooldowns[s3_key] = {
                            "until": time.time() + ttl,
                            "reason": f"http_{exc.code}",
                        }
                except OverflowError as exc:
                    print(f"WARN oversize key={s3_key}: {exc}", file=sys.stderr)
                    with lock:
                        stats[storage]["failed_files"] += 1
                        cooldowns[s3_key] = {
                            "until": time.time() + DEFAULT_COOLDOWN_OVERSIZE,
                            "reason": "oversize",
                        }
                except Exception as exc:
                    print(f"WARN backfill failed key={s3_key}: {exc}", file=sys.stderr)
                    with lock:
                        stats[storage]["failed_files"] += 1
                        cooldowns[s3_key] = {
                            "until": time.time() + DEFAULT_COOLDOWN_TRANSIENT,
                            "reason": type(exc).__name__,
                        }
                finally:
                    try:
                        os.unlink(tmp_file)
                    except FileNotFoundError:
                        pass

            with concurrent.futures.ThreadPoolExecutor(max_workers=int(limits["workers"])) as pool:
                list(pool.map(process_one, candidates))

            save_state(state_path, cooldowns)
            run_ok = True
            elapsed = time.monotonic() - t0
            print(
                f"mirror-s3-backfill: done ok=True elapsed={elapsed:.1f}s "
                f"uploaded_files={budget_uploads} uploaded_mib={budget_bytes / 1048576:.1f}"
            )
            return 0
        finally:
            write_metrics(
                cfg.get("textfilePath"),
                list(enabled_storages),
                stats,
                time.monotonic() - t0,
                run_ok,
            )


    if __name__ == "__main__":
        sys.exit(main())
  '';
in
{
  options.mirror.s3Backfill = {
    enable = lib.mkEnableOption "ClickHouse-driven S3 backfill service for timed-out and hot mirror-intel artifacts";

    schedule = lib.mkOption {
      type = lib.types.str;
      default = "*:10,40";
      description = "Systemd OnCalendar schedule for mirror-s3-backfill.timer.";
    };

    randomizedDelaySec = lib.mkOption {
      type = lib.types.str;
      default = "3m";
      description = "RandomizedDelaySec jitter for mirror-s3-backfill.timer.";
    };

    dryRun = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "When true, query ClickHouse and check S3 HeadObject without downloading or uploading objects.";
    };

    enabledStorages = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "nix-channels/store" ];
      description = "Subset of allowlisted mirror-intel S3 storage prefixes enabled for backfill.";
    };

    allowlist = lib.mkOption {
      type = lib.types.attrsOf (
        lib.types.submodule {
          options = {
            origin = lib.mkOption {
              type = lib.types.str;
              description = "Canonical HTTPS origin URL permitted for this storage prefix.";
            };
            pathRegex = lib.mkOption {
              type = lib.types.str;
              description = "Anchored fullmatch Python regex restricting backfillable relative paths.";
            };
            useProxy = lib.mkOption {
              type = lib.types.bool;
              default = true;
              description = "Whether upstream downloads for this storage prefix route through mihomo.";
            };
          };
        }
      );
      default = defaultAllowlist;
      description = "Strict per-storage upstream origin and path allowlist.";
    };

    clickhouse = {
      host = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional explicit private IP address of the ClickHouse mTLS proxy (can also be supplied by the runtime config template).";
      };
      port = lib.mkOption {
        type = lib.types.nullOr lib.types.port;
        default = null;
        description = "Optional explicit TCP port of the ClickHouse mTLS proxy (can also be supplied by the runtime config template).";
      };
      serverName = lib.mkOption {
        type = lib.types.str;
        default = "monitor.internal";
        description = "TLS server name (SAN) verified against the ClickHouse mTLS proxy server certificate.";
      };
      database = lib.mkOption {
        type = lib.types.str;
        default = "mirror_logs";
        description = "ClickHouse database queried for mirror-intel timeout and access logs.";
      };
      timeoutSeconds = lib.mkOption {
        type = lib.types.ints.positive;
        default = 60;
        description = "HTTP timeout (seconds) for ClickHouse mTLS queries.";
      };
    };

    s3 = {
      endpoint = lib.mkOption {
        type = lib.types.str;
        default = cfg.storage.s3.endpoint;
        defaultText = lib.literalExpression "config.mirror.storage.s3.endpoint";
        description = "S3 API endpoint URL.";
      };
      bucket = lib.mkOption {
        type = lib.types.str;
        default = cfg.storage.s3.bucket;
        defaultText = lib.literalExpression "config.mirror.storage.s3.bucket";
        description = "Target S3 bucket shared with mirror-intel.";
      };
      region = lib.mkOption {
        type = lib.types.str;
        default = "us-east-1";
        description = "S3 region passed to boto3.";
      };
      acl = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Optional canned S3 ACL passed on upload (null omits x-amz-acl).";
      };
    };

    proxyUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Optional explicit HTTP proxy URL for upstream downloads; defaults to local mihomo HTTP listener when services.mihomo.enable is true.";
    };

    lookbackHours = lib.mkOption {
      type = lib.types.ints.positive;
      default = 24;
      description = "Lookback window (hours) for ClickHouse timeout and hot-NAR queries.";
    };

    maxTimeoutCandidates = lib.mkOption {
      type = lib.types.ints.positive;
      default = 300;
      description = "Maximum timed-out download candidates fetched from service_logs per run.";
    };

    hotNixNar = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Also query caddy_access for frequently requested large nix-channels/store NARs.";
      };
      hosts = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ ];
        description = "Optional ClickHouse host label allowlist for hot-NAR queries (empty queries all hosts).";
      };
      minBytes = lib.mkOption {
        type = lib.types.ints.positive;
        default = 20 * 1024 * 1024;
        description = "Minimum NAR size in bytes (default 20 MiB) for hot-NAR backfill.";
      };
      minHits = lib.mkOption {
        type = lib.types.ints.positive;
        default = 2;
        description = "Minimum hit count within lookbackHours for hot-NAR backfill.";
      };
      maxCandidates = lib.mkOption {
        type = lib.types.ints.positive;
        default = 200;
        description = "Maximum hot-NAR candidates fetched from caddy_access per run.";
      };
    };

    workers = lib.mkOption {
      type = lib.types.ints.between 1 8;
      default = 2;
      description = "Concurrent upstream download + S3 upload workers.";
    };

    maxUploadsPerRun = lib.mkOption {
      type = lib.types.ints.positive;
      default = 100;
      description = "Maximum objects uploaded per timer invocation.";
    };

    maxBytesPerRun = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30 * 1024 * 1024 * 1024;
      description = "Maximum cumulative bytes uploaded per timer invocation (default 30 GiB).";
    };

    maxFileBytes = lib.mkOption {
      type = lib.types.ints.positive;
      default = 4 * 1024 * 1024 * 1024;
      description = "Maximum single artifact size in bytes (default 4 GiB, matching mirror-intel ignore_threshold_mb).";
    };

    downloadTimeoutSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 1800;
      description = "Per-file wall-clock download timeout in seconds (default 30m).";
    };

    connectTimeoutSeconds = lib.mkOption {
      type = lib.types.ints.positive;
      default = 30;
      description = "Per-read/connect socket timeout in seconds for upstream HTTP fetches.";
    };

    stateDir = lib.mkOption {
      type = lib.types.str;
      default = "${cfg.dataDir}/s3-backfill";
      defaultText = lib.literalExpression ''"''${config.mirror.dataDir}/s3-backfill"'';
      description = "Host directory storing the backfill cooldown state file.";
    };

    runtimeDir = lib.mkOption {
      type = lib.types.str;
      default = "/run/mirror-s3-backfill";
      description = "Ephemeral tmpfs scratch directory (managed via systemd RuntimeDirectory) for verified staging prior to S3 upload.";
    };

    metricsTextfileDir = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = if cfg.collectors.enable then config.services.nodeExporter.textfileDir else null;
      defaultText = lib.literalExpression "if config.mirror.collectors.enable then config.services.nodeExporter.textfileDir else null";
      description = "Directory where Prometheus node_exporter textfile metrics are written.";
    };

    memoryMax = lib.mkOption {
      type = lib.types.str;
      default = "10G";
      description = "systemd cgroup MemoryMax for mirror-s3-backfill.service (covers concurrent tmpfs scratch files + Python workers).";
    };

    configFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Host path to runtime JSON configuration consumed by mirror-s3-backfill.service (required when s3Backfill.enable is true).";
    };

    environmentFile = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = cfg.storage.s3.environmentFile;
      defaultText = lib.literalExpression "config.mirror.storage.s3.environmentFile";
      description = "Host path to S3 credentials environment file passed to mirror-s3-backfill.service (required when s3Backfill.enable is true).";
    };

    renderConfig = lib.mkOption {
      type = lib.types.functionTo lib.types.str;
      readOnly = true;
      default = mkBackfillConfigJson;
      description = "Pure renderer producing mirror-s3-backfill JSON given `{ clickhouseHost, clickhousePort, caCert, clientCert, clientKey }`.";
    };

    generatedConfig = lib.mkOption {
      type = lib.types.path;
      readOnly = true;
      default = generatedConfig;
      description = "Synthetic check JSON configuration for mirror-s3-backfill (uses placeholder loopback ClickHouse endpoint and cert paths).";
    };

    script = lib.mkOption {
      type = lib.types.package;
      readOnly = true;
      default = backfillScript;
      description = "Packaged mirror-s3-backfill Python executable.";
    };
  };

  config = lib.mkIf (cfg.enable && bfCfg.enable) {
    assertions = [
      {
        assertion = bfCfg.environmentFile != null;
        message = "mirror.s3Backfill.environmentFile (or mirror.storage.s3.environmentFile) must be set when mirror.s3Backfill.enable is true.";
      }
      {
        assertion = bfCfg.configFile != null;
        message = "mirror.s3Backfill.configFile must be set when mirror.s3Backfill.enable is true.";
      }
      {
        assertion = bfCfg.s3.bucket != "" && bfCfg.s3.endpoint != "";
        message = "mirror.s3Backfill.s3.bucket and mirror.s3Backfill.s3.endpoint (or mirror.storage.s3.*) must be set when mirror.s3Backfill.enable is true.";
      }
      {
        assertion = bfCfg.enabledStorages != [ ];
        message = "mirror.s3Backfill.enabledStorages must not be empty when mirror.s3Backfill.enable is true.";
      }
      {
        assertion = lib.all (s: builtins.hasAttr s bfCfg.allowlist) bfCfg.enabledStorages;
        message = "Every entry in mirror.s3Backfill.enabledStorages must exist in mirror.s3Backfill.allowlist.";
      }
    ];

    systemd.tmpfiles.rules = [
      "d ${bfCfg.stateDir} 0750 root root -"
    ];

    systemd.services.mirror-s3-backfill = {
      description = "ClickHouse-driven S3 backfill for timed-out and hot mirror-intel artifacts";
      shipLogs = true;
      restartIfChanged = false;
      after = [
        "network-online.target"
      ]
      ++ config.runtimeFiles.readyUnits
      ++ lib.optional mihomoCfg.enable "mihomo.service";
      wants = [
        "network-online.target"
      ]
      ++ config.runtimeFiles.readyUnits
      ++ lib.optional mihomoCfg.enable "mihomo.service";
      serviceConfig = {
        Type = "oneshot";
        Environment = [ "PYTHONUNBUFFERED=1" ];
        EnvironmentFile = bfCfg.environmentFile;
        ExecStart = "${bfCfg.script} --config ${bfCfg.configFile}";
        RuntimeDirectory = "mirror-s3-backfill";
        RuntimeDirectoryMode = "0700";
        Nice = 10;
        IOSchedulingClass = "best-effort";
        IOSchedulingPriority = 6;
        MemoryMax = bfCfg.memoryMax;
        PrivateTmp = true;
        ProtectHome = true;
        NoNewPrivileges = true;
      };
    };

    systemd.timers.mirror-s3-backfill = {
      description = "Periodic ClickHouse-driven S3 backfill for mirror-intel artifacts";
      wantedBy = [ "timers.target" ];
      timerConfig = {
        OnCalendar = bfCfg.schedule;
        RandomizedDelaySec = bfCfg.randomizedDelaySec;
        Persistent = false;
      };
    };
  };
}
