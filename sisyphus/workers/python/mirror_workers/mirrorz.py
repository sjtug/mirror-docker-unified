"""MirrorZ JSON renderer and site-level publisher (replaces mirrorz.sh + mirrorz.py)."""

from __future__ import annotations

import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
from datetime import datetime
from pathlib import Path
from typing import Any

import sisyphus_schema

from mirror_workers.publish import write_file_atomic

try:
    from dateutil.parser import parse as parse_timestamp
except ImportError:

    def parse_timestamp(value: str) -> datetime:
        normalized = re.sub(r"(\.\d{6})\d+", r"\1", value)
        return datetime.fromisoformat(normalized)


WORKER_ROOT = Path(__file__).resolve().parents[2]
SHARE_MIRRORZ_DIR = WORKER_ROOT / "share" / "mirrorz"
HTTP_TIMEOUT_SECS = 15

cname: dict[str, str] = {}
FTP_TARGET_RE = re.compile(
    r"^(?:\{scheme\}|https?)://ftp\.sjtu\.edu\.cn/(.+?)/?$", re.IGNORECASE
)
SCHEME_TARGET_RE = re.compile(r"^(?:\{scheme\}|https?)://", re.IGNORECASE)
PROM_REPO_SIZE_RE = re.compile(
    r'^mirror_repo_size_bytes\{[^}]*repo="((?:[^"\\]|\\.)+)"[^}]*\}\s+([0-9]+(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?)\s*$'
)


def name(repo_name: str) -> str:
    return cname.get(repo_name, repo_name)


def format_bytes(num_bytes: float) -> str:
    """Format a byte count using binary IEC units matching MirrorZ conventions."""
    value = float(num_bytes)
    units = ("B", "KiB", "MiB", "GiB", "TiB", "PiB")
    idx = 0
    while value >= 1024.0 and idx < len(units) - 1:
        value /= 1024.0
        idx += 1
    if idx == 0:
        return f"{int(value)}{units[idx]}"
    return f"{value:.2f}{units[idx]}"


def parse_sizes_prom(path: str | os.PathLike[str] | None) -> dict[str, int]:
    """Parse ``mirror_repo_size_bytes`` gauges from a Prometheus textfile."""
    sizes: dict[str, int] = {}
    if not path or not os.path.isfile(path):
        return sizes
    with open(path, encoding="utf-8") as fp:
        for line in fp:
            stripped = line.strip()
            if not stripped or stripped.startswith("#"):
                continue
            match = PROM_REPO_SIZE_RE.match(stripped)
            if not match:
                continue
            raw_repo, raw_val = match.groups()
            try:
                repo = json.loads(f'"{raw_repo}"')
                size_bytes = int(float(raw_val))
            except (ValueError, json.JSONDecodeError):
                continue
            if size_bytes >= 0:
                sizes[repo] = size_bytes
    return sizes


def measure_disk_capacity(disk_path: str | os.PathLike[str] | None) -> str:
    """Return formatted ``<used>/<total>`` disk capacity string via statvfs."""
    if not disk_path or not os.path.exists(disk_path):
        return ""
    st = os.statvfs(disk_path)
    total_bytes = st.f_blocks * st.f_frsize
    if total_bytes <= 0:
        return ""
    used_bytes = max(0, (st.f_blocks - st.f_bfree) * st.f_frsize)
    return f"{format_bytes(used_bytes)}/{format_bytes(total_bytes)}"


def status(param: dict[str, Any]) -> str:
    state = param.get("State")
    if state in ("running", "stopping") or not param["Idle"]:
        return "Y"
    if param["Result"]:
        return "S"
    return "F"


def status_str(param: dict[str, Any]) -> str:
    code = status(param)
    last_ok_ts = int(parse_timestamp(param["LastFinished"]).timestamp())
    if code == "Y":
        started = param.get("CurrentStartTime")
        if started:
            start_ts = int(parse_timestamp(started).timestamp())
            return f"Y{start_ts}O{last_ok_ts}"
        return f"Y{last_ok_ts}"
    if code == "F":
        attempted = param.get("LastAttemptFinished")
        if attempted:
            attempt_ts = int(parse_timestamp(attempted).timestamp())
            return f"F{attempt_ts}O{last_ok_ts}"
        return f"F{last_ok_ts}"
    return f"S{last_ok_ts}"


def mirror_item(
    worker: str,
    param: dict[str, Any],
    sources: dict[str, str],
    sizes: dict[str, int] | None = None,
) -> dict[str, Any]:
    mirror: dict[str, Any] = {
        "cname": name(worker),
        "desc": "",
        "url": "/" + worker,
        "status": status_str(param),
        "help": "",
        "upstream": sources.get(worker, ""),
    }
    if sizes and worker in sizes:
        mirror["size"] = format_bytes(sizes[worker])
    return mirror


def load_sisyphus_config(
    path_or_paths: str | os.PathLike[str] | list[str | os.PathLike[str]],
    *,
    templates_path: str | os.PathLike[str] | None = None,
) -> dict[str, Any]:
    """Load one or more layered Sisyphus KDL config files."""
    if isinstance(path_or_paths, (list, tuple)):
        paths = [os.fspath(p) for p in path_or_paths]
        return sisyphus_schema.load_configs(paths)
    if templates_path and os.path.isfile(templates_path):
        return sisyphus_schema.load_configs(
            [os.fspath(templates_path), os.fspath(path_or_paths)]
        )
    return sisyphus_schema.load_config(os.fspath(path_or_paths))


def _is_unpublished(item: dict[str, Any]) -> bool:
    mirrorz_cfg = item.get("mirrorz") or {}
    return mirrorz_cfg.get("publish") is False


def _ftp_redirect_target(item: dict[str, Any]) -> str | None:
    sync_cfg = item.get("sync") or {}
    serve_cfg = item.get("serve") or {}
    if sync_cfg.get("type") != "external":
        return None
    if serve_cfg.get("mode") not in ("redir", "redir_force"):
        return None
    target = (serve_cfg.get("target") or "").strip()
    match = FTP_TARGET_RE.match(target)
    return match.group(1) if match else None


def _status_priority(param: dict[str, Any]) -> int:
    code = status(param)
    if code == "Y":
        return 2
    if param.get("State") == "retrying":
        return 3
    if code == "F":
        return 4
    return 1


def _choose_worker_param(
    current: dict[str, Any], incoming: dict[str, Any]
) -> dict[str, Any]:
    cur_p = _status_priority(current)
    inc_p = _status_priority(incoming)
    if inc_p > cur_p:
        return incoming
    if inc_p < cur_p:
        return current
    cur_ts = int(parse_timestamp(current["LastFinished"]).timestamp())
    inc_ts = int(parse_timestamp(incoming["LastFinished"]).timestamp())
    return incoming if inc_ts >= cur_ts else current


def overlay_ftp_redirects(
    catalog: dict[str, Any],
    summary: dict[str, Any],
    ftp_summary: dict[str, Any] | None,
) -> dict[str, Any]:
    if not ftp_summary:
        return summary
    ftp_workers = ftp_summary.get("WorkerStatus") or {}
    if not ftp_workers:
        return summary

    redirect_targets: dict[str, str] = {}
    for item in catalog["repos"]:
        if item.get("hidden") or _is_unpublished(item):
            continue
        target_path = _ftp_redirect_target(item)
        if target_path:
            redirect_targets[item["name"]] = target_path

    if not redirect_targets:
        return summary

    merged_workers = dict(summary["WorkerStatus"])
    for worker, target_path in redirect_targets.items():
        if worker not in merged_workers:
            continue
        child_prefix = f"{target_path}/"
        child_params = [p for k, p in ftp_workers.items() if k.startswith(child_prefix)]
        if child_params:
            resolved = child_params[0]
            for p in child_params[1:]:
                resolved = _choose_worker_param(resolved, p)
            merged_workers[worker] = resolved
        elif target_path in ftp_workers:
            merged_workers[worker] = ftp_workers[target_path]

    return {**summary, "WorkerStatus": merged_workers}


def resolve_repo_sizes(
    catalog: dict[str, Any],
    local_sizes: dict[str, int] | None = None,
    ftp_sizes: dict[str, int] | None = None,
) -> dict[str, int]:
    local_sizes = dict(local_sizes or {})
    ftp_sizes = dict(ftp_sizes or {})
    resolved: dict[str, int] = {}

    for item in catalog["repos"]:
        if _is_unpublished(item):
            continue
        worker = item["name"]
        if worker in local_sizes:
            resolved[worker] = local_sizes[worker]
            continue
        if ftp_sizes:
            target_path = _ftp_redirect_target(item)
            if target_path and target_path in ftp_sizes:
                resolved[worker] = ftp_sizes[target_path]
    return resolved


def _normalize_redirect_target(target: str | None) -> str:
    text = (target or "").strip()
    if not text or not SCHEME_TARGET_RE.match(text):
        return ""
    return re.sub(r"^\{scheme\}://", "https://", text, flags=re.IGNORECASE)


def resolve_sources(
    catalog: dict[str, Any], ftp_catalog: dict[str, Any] | None = None
) -> dict[str, str]:
    ftp_sources: dict[str, str] = {}
    if ftp_catalog:
        for item in ftp_catalog["repos"]:
            mirrorz_cfg = item.get("mirrorz") or {}
            sync_cfg = item.get("sync") or {}
            src = (mirrorz_cfg.get("upstream") or "").strip() or (
                sync_cfg.get("source") or ""
            ).strip()
            if src:
                ftp_sources[item["name"]] = src

    sources: dict[str, str] = {}
    for item in catalog["repos"]:
        mirrorz_cfg = item.get("mirrorz") or {}
        sync_cfg = item.get("sync") or {}
        serve_cfg = item.get("serve") or {}
        source = (mirrorz_cfg.get("upstream") or "").strip()
        if not source:
            source = (sync_cfg.get("source") or "").strip()
        if (
            not source
            and sync_cfg.get("type") == "external"
            and serve_cfg.get("mode") in ("redir", "redir_force")
        ):
            target = (serve_cfg.get("target") or "").strip()
            target_path = _ftp_redirect_target(item)
            if target_path and target_path in ftp_sources:
                source = ftp_sources[target_path]
            else:
                source = _normalize_redirect_target(target)
        sources[item["name"]] = source
    return sources


def load_info_entries(path: str | os.PathLike[str] | None) -> list[dict[str, Any]]:
    if not path or not os.path.isfile(path):
        return []
    with open(path, encoding="utf-8") as fp:
        raw = fp.read().strip()
    if not raw:
        return []
    data = json.loads(raw)
    return data if isinstance(data, list) else []


def merge_info_lists(*info_lists: list[dict[str, Any]]) -> list[dict[str, Any]]:
    merged: dict[tuple[str, str], dict[str, Any]] = {}
    for entries in info_lists:
        if not entries:
            continue
        for item in entries:
            if not isinstance(item, dict):
                continue
            raw_distro = item.get("distro")
            urls = item.get("urls") or []
            if not raw_distro or not urls:
                continue
            distro = name(raw_distro)
            category = item.get("category") or "os"
            key = (distro, category)
            bucket = merged.setdefault(
                key,
                {"distro": distro, "category": category, "urls": [], "_seen": set()},
            )
            for entry in urls:
                if not isinstance(entry, dict):
                    continue
                url = entry.get("url")
                if not url or url in bucket["_seen"]:
                    continue
                bucket["_seen"].add(url)
                bucket["urls"].append(entry)

    return [
        {
            "distro": merged[key]["distro"],
            "category": merged[key]["category"],
            "urls": merged[key]["urls"],
        }
        for key in sorted(merged.keys(), key=lambda pair: (pair[0].lower(), pair[1]))
    ]


def z_adhocs(
    catalog: dict[str, Any],
    summary: dict[str, Any],
    mirrors: list[dict[str, Any]],
    sources: dict[str, str],
    sizes: dict[str, int] | None = None,
) -> None:
    for item in catalog["repos"]:
        mirrorz_cfg = item.get("mirrorz") or {}
        link_to = mirrorz_cfg.get("link_to")
        if link_to is not None:
            sync_cfg = item.get("sync") or {}
            explicit_source = (mirrorz_cfg.get("upstream") or "").strip() or (
                sync_cfg.get("source") or ""
            ).strip()
            for worker, param in summary["WorkerStatus"].items():
                if worker == link_to:
                    item_sources = sources
                    if not explicit_source and sources.get(link_to):
                        item_sources = {**sources, item["name"]: sources[link_to]}
                    item_sizes = sizes
                    if sizes and item["name"] not in sizes and link_to in sizes:
                        item_sizes = {**sizes, item["name"]: sizes[link_to]}
                    mirrors.append(
                        mirror_item(item["name"], param, item_sources, sizes=item_sizes)
                    )
        url = mirrorz_cfg.get("url")
        if url is not None:
            for mirror in mirrors:
                if mirror["cname"] == name(item["name"]):
                    mirror["url"] = url


def build_mirrorz_document(
    *,
    site: dict[str, Any],
    catalog: dict[str, Any],
    summary: dict[str, Any],
    cname_map: dict[str, str],
    ftp_summary: dict[str, Any] | None = None,
    ftp_catalog: dict[str, Any] | None = None,
    ftp_meta: dict[str, Any] | None = None,
    local_sizes: dict[str, int] | None = None,
    disk_str: str = "",
    info_lists: list[list[dict[str, Any]]] | None = None,
) -> dict[str, Any]:
    global cname
    cname = cname_map

    merged_summary = overlay_ftp_redirects(catalog, summary, ftp_summary)
    if disk_str:
        site = {**site, "disk": disk_str}

    ftp_sizes = ftp_meta.get("sizes") if isinstance(ftp_meta, dict) else None
    repo_sizes = resolve_repo_sizes(
        catalog, local_sizes=local_sizes, ftp_sizes=ftp_sizes
    )

    all_info = list(info_lists or [])
    ftp_info = ftp_meta.get("info") if isinstance(ftp_meta, dict) else None
    if ftp_info:
        all_info.append(ftp_info)
    info = merge_info_lists(*all_info)

    unpublished_repos = {
        item["name"]
        for item in catalog["repos"]
        if item.get("hidden") or _is_unpublished(item)
    }
    sources = resolve_sources(catalog, ftp_catalog)
    mirrors: list[dict[str, Any]] = []
    for worker, param in merged_summary["WorkerStatus"].items():
        if worker.startswith(".") or worker in unpublished_repos:
            continue
        mirrors.append(mirror_item(worker, param, sources, sizes=repo_sizes))

    z_adhocs(catalog, merged_summary, mirrors, sources, sizes=repo_sizes)

    return {
        "site": site,
        "info": info,
        "mirrors": mirrors,
        "extension": "D",
        "endpoints": [
            {
                "label": "sjtug",
                "public": True,
                "resolve": site["url"]
                .removeprefix("https://")
                .removeprefix("http://")
                .rstrip("/"),
                "filter": ["V4", "V6", "SSL", "NOSSL"],
                "range": [
                    "COUNTRY:CN",
                    "REGION:SH",
                    "ISP:CERNET",
                    "202.120.0.0/18",
                    "59.78.0.0/18",
                    "111.186.0.0/18",
                    "211.80.32.0/19",
                    "211.80.80.0/20",
                    "2001:250:6000::/48",
                    "2001:251:7801::/48",
                    "2001:256:100:2000::/56",
                    "2001:da8:8000::/48",
                    "2403:d400::/32",
                    "2408:8026:380::/52",
                ],
            }
        ],
    }


def _fetch_json(url: str, *, timeout: int = HTTP_TIMEOUT_SECS) -> Any:
    req = urllib.request.Request(url, headers={"User-Agent": "sjtug-mirrorz/0.1"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read().decode("utf-8"))


def _fetch_json_optional(url: str, *, label: str) -> Any | None:
    try:
        return _fetch_json(url)
    except (urllib.error.URLError, TimeoutError, json.JSONDecodeError, OSError) as exc:
        print(
            f"[mirrorz] WARN: failed to fetch {label} ({url}): {exc}", file=sys.stderr
        )
        return None


def _run_genisolist(ini_path: Path, mirror_root: Path) -> list[dict[str, Any]]:
    if (
        not shutil.which("genisolist")
        or not ini_path.is_file()
        or not mirror_root.is_dir()
    ):
        return []
    with tempfile.TemporaryDirectory(prefix="mirrorz-iso-") as tmp:
        out_file = Path(tmp) / "info.json"
        res = subprocess.run(
            ["genisolist", os.fspath(ini_path)],
            check=False,
            capture_output=True,
            timeout=120,
        )
        if res.returncode != 0:
            print(
                f"[mirrorz] WARN: genisolist {ini_path.name} exited {res.returncode}",
                file=sys.stderr,
            )
            return []
        out_file.write_bytes(res.stdout)
        return load_info_entries(out_file)


def _detect_local_site() -> str:
    explicit = os.environ.get("MIRROR_SITE", "").strip()
    if explicit:
        return explicit
    domain = (
        os.environ.get("MIRROR_DOMAIN") or os.environ.get("MIRROR_CLONE_SITE") or ""
    ).strip()
    return {
        "mirror.sjtu.edu.cn": "siyuan",
        "mirrors.sjtug.sjtu.edu.cn": "zhiyuan",
        "ftp.sjtu.edu.cn": "ftp",
    }.get(domain, "")


def _resolve_site_config_path(site: str) -> Path:
    cfg_dir = os.environ.get("MIRRORZ_CONFIG_DIR", "").rstrip("/")
    return Path(f"{cfg_dir}/config.{site}.kdl")


def _resolve_templates_path() -> Path | None:
    explicit = os.environ.get("MIRRORZ_TEMPLATES_PATH", "").strip()
    if explicit:
        p = Path(explicit)
        return p if p.is_file() else None
    default = Path("/templates.kdl")
    return default if default.is_file() else None


def publish_site() -> int:
    """Orchestrate MirrorZ publication for the current host (replaces mirrorz.sh)."""
    mirror_root = Path(os.environ.get("MIRRORZ_STORAGE_DIR", "/srv/mirror"))
    sizes_prom = os.environ.get(
        "MIRRORZ_SIZES_PROM", "/run/mirror-textfile/mirror_repo_sizes.prom"
    )
    out_dir = Path(os.environ.get("MIRRORZ_OUT_DIR", "/mirrorz"))
    out_dir.mkdir(parents=True, exist_ok=True)

    local_site = _detect_local_site()
    local_sizes = parse_sizes_prom(sizes_prom)
    disk_str = measure_disk_capacity(mirror_root)

    if local_site == "ftp":
        info = merge_info_lists(
            _run_genisolist(SHARE_MIRRORZ_DIR / "genisolist.ftp.ini", mirror_root)
        )
        payload = (
            json.dumps({"disk": disk_str, "sizes": local_sizes, "info": info}, indent=2)
            + "\n"
        ).encode("utf-8")
        write_file_atomic(out_dir / "ftp-meta.json", payload)
        return 0

    cname_map = _fetch_json("https://mirrorz.org/static/json/cname.json")
    templates_path = _resolve_templates_path()

    siyuan_cfg_path = _resolve_site_config_path("siyuan")
    zhiyuan_cfg_path = _resolve_site_config_path("zhiyuan")
    ftp_cfg_path = _resolve_site_config_path("ftp")

    ftp_summary = _fetch_json_optional(
        "https://ftp.sjtu.edu.cn/sisyphus/v1/manager/summary", label="ftp summary"
    )
    ftp_catalog = (
        load_sisyphus_config(ftp_cfg_path, templates_path=templates_path)
        if ftp_cfg_path.is_file()
        else None
    )
    ftp_meta = _fetch_json_optional(
        "https://ftp.sjtu.edu.cn/mirrorz/ftp-meta.json", label="ftp-meta.json"
    )

    def render_and_publish(site_name: str, is_local: bool) -> None:
        cfg_path = siyuan_cfg_path if site_name == "siyuan" else zhiyuan_cfg_path
        summary_url = (
            "https://mirror.sjtu.edu.cn/sisyphus/v1/manager/summary"
            if site_name == "siyuan"
            else "https://mirrors.sjtug.sjtu.edu.cn/sisyphus/v1/manager/summary"
        )
        site_meta = json.loads(
            (SHARE_MIRRORZ_DIR / f"{site_name}.json").read_text(encoding="utf-8")
        )
        catalog = load_sisyphus_config(cfg_path, templates_path=templates_path)
        summary = _fetch_json(summary_url)
        info_lists = (
            [
                _run_genisolist(
                    SHARE_MIRRORZ_DIR / f"genisolist.{site_name}.ini", mirror_root
                )
            ]
            if is_local
            else []
        )
        doc = build_mirrorz_document(
            site=site_meta,
            catalog=catalog,
            summary=summary,
            cname_map=cname_map,
            ftp_summary=ftp_summary if site_name == "siyuan" else None,
            ftp_catalog=ftp_catalog if site_name == "siyuan" else None,
            ftp_meta=ftp_meta if site_name == "siyuan" else None,
            local_sizes=local_sizes if is_local else None,
            disk_str=disk_str if is_local else "",
            info_lists=info_lists,
        )
        write_file_atomic(
            out_dir / f"{site_name}.json",
            (json.dumps(doc, indent=2) + "\n").encode("utf-8"),
        )

    def try_peer_or_fallback(peer_site: str, peer_url: str) -> None:
        peer_doc = _fetch_json_optional(peer_url, label=f"peer {peer_site}.json")
        if isinstance(peer_doc, dict) and "mirrors" in peer_doc:
            write_file_atomic(
                out_dir / f"{peer_site}.json",
                (json.dumps(peer_doc, indent=2) + "\n").encode("utf-8"),
            )
            return
        print(
            f"[mirrorz] falling back to local synthesis for {peer_site}.json",
            file=sys.stderr,
        )
        render_and_publish(peer_site, is_local=False)

    if local_site == "siyuan":
        render_and_publish("siyuan", is_local=True)
        try_peer_or_fallback(
            "zhiyuan", "https://mirrors.sjtug.sjtu.edu.cn/mirrorz/zhiyuan.json"
        )
    elif local_site == "zhiyuan":
        render_and_publish("zhiyuan", is_local=True)
        try_peer_or_fallback("siyuan", "https://mirror.sjtu.edu.cn/mirrorz/siyuan.json")
    else:
        render_and_publish("siyuan", is_local=False)
        render_and_publish("zhiyuan", is_local=False)
    return 0


def main(argv: list[str] | None = None) -> int:
    raw_argv = sys.argv[1:] if argv is None else argv
    if not raw_argv or raw_argv == ["publish"]:
        return publish_site()

    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--templates", default=None)
    parser.add_argument("--ftp-summary", default=None)
    parser.add_argument("--ftp-config", default=None)
    parser.add_argument("--ftp-meta", default=None)
    parser.add_argument("--sizes-prom", default=None)
    parser.add_argument("--disk-path", default=None)
    parser.add_argument("--info-json", action="append", default=[])
    parser.add_argument("--export-host-meta", action="store_true")
    known, positional = parser.parse_known_args(raw_argv)

    if known.export_host_meta:
        sizes = parse_sizes_prom(known.sizes_prom)
        disk = measure_disk_capacity(known.disk_path)
        info_lists = [load_info_entries(p) for p in known.info_json]
        merged_info = merge_info_lists(*info_lists)
        print(json.dumps({"disk": disk, "sizes": sizes, "info": merged_info}, indent=2))
        return 0

    if len(positional) < 4:
        print(
            "usage: mirrorz [publish] | mirrorz [--templates templates.kdl] "
            "[--ftp-summary ...] [--ftp-config ...] [--ftp-meta ...] "
            "[--sizes-prom ...] [--disk-path ...] [--info-json ...] "
            "site.json config.kdl summary.json cname.json",
            file=sys.stderr,
        )
        return 2

    site = json.loads(Path(positional[0]).read_text(encoding="utf-8"))
    catalog = load_sisyphus_config(positional[1], templates_path=known.templates)
    summary = json.loads(Path(positional[2]).read_text(encoding="utf-8"))
    cname_map = json.loads(Path(positional[3]).read_text(encoding="utf-8"))
    ftp_summary = (
        json.loads(Path(known.ftp_summary).read_text(encoding="utf-8"))
        if known.ftp_summary
        else None
    )
    ftp_catalog = (
        load_sisyphus_config(known.ftp_config, templates_path=known.templates)
        if known.ftp_config
        else None
    )
    ftp_meta = None
    if known.ftp_meta and os.path.isfile(known.ftp_meta):
        raw_meta = Path(known.ftp_meta).read_text(encoding="utf-8").strip()
        if raw_meta:
            ftp_meta = json.loads(raw_meta)

    doc = build_mirrorz_document(
        site=site,
        catalog=catalog,
        summary=summary,
        cname_map=cname_map,
        ftp_summary=ftp_summary,
        ftp_catalog=ftp_catalog,
        ftp_meta=ftp_meta,
        local_sizes=parse_sizes_prom(known.sizes_prom),
        disk_str=measure_disk_capacity(known.disk_path),
        info_lists=[load_info_entries(p) for p in known.info_json],
    )
    print(json.dumps(doc, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
