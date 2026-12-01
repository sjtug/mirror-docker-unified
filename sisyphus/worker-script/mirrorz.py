#!/usr/bin/env python3

"""
MIT License

Copyright (c) 2021 ZenithalHourlyRate

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""

import argparse
import json
import os
import re
import sys
from xml.dom import minidom

import sisyphus_schema
from dateutil.parser import parse

cname = {}
FTP_TARGET_RE = re.compile(
    r"^(?:\{scheme\}|https?)://ftp\.sjtu\.edu\.cn/(.+?)/?$", re.IGNORECASE
)
SCHEME_TARGET_RE = re.compile(r"^(?:\{scheme\}|https?)://", re.IGNORECASE)


def name(name):
    if name in cname:
        return cname[name]
    else:
        return name


def status(param):
    state = param.get("State")
    if state in ("running", "stopping") or not param["Idle"]:
        return "Y"
    if param["Result"]:
        return "S"
    return "F"


def status_str(param):
    code = status(param)
    last_ok_ts = int(parse(param["LastFinished"]).timestamp())
    if code == "Y":
        started = param.get("CurrentStartTime")
        if started:
            start_ts = int(parse(started).timestamp())
            return f"Y{start_ts}O{last_ok_ts}"
        return f"Y{last_ok_ts}"
    if code == "F":
        attempted = param.get("LastAttemptFinished")
        if attempted:
            attempt_ts = int(parse(attempted).timestamp())
            return f"F{attempt_ts}O{last_ok_ts}"
        return f"F{last_ok_ts}"
    return f"S{last_ok_ts}"


def help(name, items):
    for item in items:
        if item.getElementsByTagName("title")[0].childNodes[0].data == name:
            return item.getElementsByTagName("link")[0].childNodes[0].data
    return ""


def mirror_item(worker, param, help_items, sources):
    mirror = {
        "cname": name(worker),
        "desc": "",
        "url": "/" + worker,
        "status": status_str(param),
        "help": help(worker, help_items),
        "upstream": sources.get(worker, ""),
    }
    return mirror


def load_sisyphus_config(path):
    return sisyphus_schema.load_config(os.fspath(path))


def _status_priority(param):
    code = status(param)
    if code == "Y":
        return 2
    if param.get("State") == "retrying":
        return 3
    if code == "F":
        return 4
    return 1


def _choose_worker_param(current, incoming):
    cur_p = _status_priority(current)
    inc_p = _status_priority(incoming)
    if inc_p > cur_p:
        return incoming
    if inc_p < cur_p:
        return current
    cur_ts = int(parse(current["LastFinished"]).timestamp())
    inc_ts = int(parse(incoming["LastFinished"]).timestamp())
    return incoming if inc_ts >= cur_ts else current


def overlay_ftp_redirects(lug, summary, ftp_summary):
    if not ftp_summary:
        return summary
    ftp_workers = ftp_summary.get("WorkerStatus") or {}
    if not ftp_workers:
        return summary

    redirect_targets = {}
    for item in lug["repos"]:
        if item.get("disabled"):
            continue
        sync_cfg = item.get("sync") or {}
        serve_cfg = item.get("serve") or {}
        if sync_cfg.get("type") != "external":
            continue
        if serve_cfg.get("mode") not in ("redir", "redir_force"):
            continue
        target = serve_cfg.get("target") or ""
        match = FTP_TARGET_RE.match(target.strip())
        if match:
            redirect_targets[item["name"]] = match.group(1)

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


def _normalize_redirect_target(target):
    target = (target or "").strip()
    if not target or not SCHEME_TARGET_RE.match(target):
        return ""
    return re.sub(r"^\{scheme\}://", "https://", target, flags=re.IGNORECASE)


def resolve_sources(lug, ftp_lug=None):
    ftp_sources = {}
    if ftp_lug:
        for item in ftp_lug["repos"]:
            if item.get("disabled"):
                continue
            src = ((item.get("sync") or {}).get("source") or "").strip()
            if src:
                ftp_sources[item["name"]] = src

    sources = {}
    for item in lug["repos"]:
        sync_cfg = item.get("sync") or {}
        serve_cfg = item.get("serve") or {}
        source = (sync_cfg.get("source") or "").strip()
        if not source:
            env = sync_cfg.get("env") or {}
            origin = env.get("origin")
            if isinstance(origin, str) and origin.strip():
                source = origin.strip()
        if (
            not source
            and sync_cfg.get("type") == "external"
            and serve_cfg.get("mode") in ("redir", "redir_force")
        ):
            target = (serve_cfg.get("target") or "").strip()
            match = FTP_TARGET_RE.match(target)
            if match:
                target_path = match.group(1)
                if target_path in ftp_sources:
                    source = ftp_sources[target_path]
                else:
                    source = _normalize_redirect_target(target)
            else:
                source = _normalize_redirect_target(target)
        sources[item["name"]] = source
    return sources


def z_adhocs(lug, summary, mirrors, help_items, sources):
    for item in lug["repos"]:
        mirrorz_cfg = item.get("mirrorz") or {}
        link_to = mirrorz_cfg.get("link_to")
        if link_to is not None:
            for worker, param in summary["WorkerStatus"].items():
                if worker == link_to:
                    # use item name instead of worker, still use worker param
                    mirror = mirror_item(item["name"], param, help_items, sources)
                    mirrors.append(mirror)
        url = mirrorz_cfg.get("url")
        if url is not None:
            for mirror in mirrors:
                if mirror["cname"] == name(item["name"]):
                    mirror["url"] = url


def main():
    global cname
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--ftp-summary", default=None)
    parser.add_argument("--ftp-config", default=None)
    known, positional = parser.parse_known_args(sys.argv[1:])
    if len(positional) < 5:
        print(
            "help: mirrorz.py [--ftp-summary ftp-summary.json] [--ftp-config config.ftp.toml] site.json sisyphus.toml summary.json help.xml cname.json"
        )
        sys.exit(0)
    with open(positional[0]) as fp:
        site = json.load(fp)
    lug = load_sisyphus_config(positional[1])
    with open(positional[2]) as fp:
        summary = json.load(fp)
    ftp_summary = None
    if known.ftp_summary:
        with open(known.ftp_summary) as fp:
            ftp_summary = json.load(fp)
    ftp_lug = None
    if known.ftp_config:
        ftp_lug = load_sisyphus_config(known.ftp_config)
    summary = overlay_ftp_redirects(lug, summary, ftp_summary)
    help_items = minidom.parse(positional[3]).documentElement.getElementsByTagName(
        "item"
    )
    with open(positional[4]) as fp:
        cname = json.load(fp)
    mirrorz = {}
    mirrorz["site"] = site
    mirrorz["info"] = []
    mirrors = []
    disabled_repos = {item["name"] for item in lug["repos"] if item.get("disabled")}
    sources = resolve_sources(lug, ftp_lug)
    for worker, param in summary["WorkerStatus"].items():
        if (
            worker.startswith(".")
            or worker in ("sjtug-internal", "test", "homebrew-bottles/api", "crates.io")
            or worker in disabled_repos
        ):
            continue
        mirror = mirror_item(worker, param, help_items, sources)
        mirrors.append(mirror)

    z_adhocs(lug, summary, mirrors, help_items, sources)

    mirrorz["mirrors"] = mirrors
    mirrorz["extension"] = "D"
    mirrorz["endpoints"] = [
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
    ]

    print(json.dumps(mirrorz, indent=2))


if __name__ == "__main__":
    main()
