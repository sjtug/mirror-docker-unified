"""Focused offline tests for mirror_workers.mirrorz."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "python"))

from mirror_workers import mirrorz


def test_mirrorz_publish_upstream_link_to_and_ftp_overlay(tmp_path: Path) -> None:
    templates = tmp_path / "templates.kdl"
    templates.write_text(
        """
template "rsync" {
    param "interval"
    param "source"
    sync script="/opt/mirror-workers/bin/rsync" interval="{interval}" source="{source}" path="/srv/mirror/{name}"
}
template "ftp-redir" {
    sync external
    serve redir target="{{scheme}}://ftp.sjtu.edu.cn/{name}"
}
""",
        encoding="utf-8",
    )
    site_kdl = tmp_path / "siyuan.kdl"
    site_kdl.write_text(
        """
(rsync)repo "archlinux" interval="4h" source="rsync://upstream.example/arch/"
(rsync)repo "flutter_infra" interval="6h" source="https://nju.example/flutter" {
    mirrorz publish=#false
}
repo "flutter" hidden=#true {
    sync external
    serve mirror-intel
    mirrorz link-to="flutter_infra"
}
repo "rust-static" {
    sync script="/opt/mirror-workers/bin/mirror-clone" interval="12h"
    serve mirror-intel
    mirrorz upstream="https://static.rust-lang.org/"
}
(ftp-redir)repo "fedora/linux"
""",
        encoding="utf-8",
    )
    ftp_kdl = tmp_path / "ftp.kdl"
    ftp_kdl.write_text(
        '(rsync)repo "fedora/linux" interval="4h" source="rsync://dl.fedoraproject.org/fedora-enchilada/linux/"\n',
        encoding="utf-8",
    )

    catalog = mirrorz.load_sisyphus_config(site_kdl, templates_path=templates)
    ftp_catalog = mirrorz.load_sisyphus_config(ftp_kdl, templates_path=templates)

    summary = {
        "WorkerStatus": {
            "archlinux": {
                "Idle": True,
                "Result": True,
                "LastFinished": "2026-12-13T10:00:00Z",
            },
            "flutter_infra": {
                "Idle": True,
                "Result": True,
                "LastFinished": "2026-12-13T11:00:00Z",
            },
            "rust-static": {
                "Idle": True,
                "Result": True,
                "LastFinished": "2026-12-13T12:00:00Z",
            },
            "fedora/linux": {
                "Idle": True,
                "Result": True,
                "LastFinished": "2026-12-13T00:00:00Z",
            },
        }
    }
    ftp_summary = {
        "WorkerStatus": {
            "fedora/linux": {
                "Idle": True,
                "Result": True,
                "LastFinished": "2026-12-13T13:00:00Z",
            },
        }
    }
    doc = mirrorz.build_mirrorz_document(
        site={"abbr": "SJTUG", "url": "https://mirror.sjtu.edu.cn"},
        catalog=catalog,
        summary=summary,
        cname_map={},
        ftp_summary=ftp_summary,
        ftp_catalog=ftp_catalog,
        local_sizes={"archlinux": 2048},
        ftp_meta={"sizes": {"fedora/linux": 4096}},
    )
    by_cname = {m["cname"]: m for m in doc["mirrors"]}
    assert "flutter_infra" not in by_cname
    assert "flutter" in by_cname
    assert by_cname["flutter"]["upstream"] == "https://nju.example/flutter"
    assert by_cname["rust-static"]["upstream"] == "https://static.rust-lang.org/"
    assert by_cname["archlinux"]["size"] == "2.00KiB"
    assert (
        by_cname["fedora/linux"]["upstream"]
        == "rsync://dl.fedoraproject.org/fedora-enchilada/linux/"
    )
    assert by_cname["fedora/linux"]["size"] == "4.00KiB"
