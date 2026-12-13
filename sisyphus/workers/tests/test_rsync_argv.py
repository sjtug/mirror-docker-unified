"""Focused subprocess checks for mirror-workers bin/rsync argument preservation and exit-24 handling."""

from __future__ import annotations

import json
import os
import stat
import subprocess
import sys
from pathlib import Path

WORKERS_ROOT = Path(__file__).resolve().parent.parent
RSYNC_WORKER = WORKERS_ROOT / "bin" / "rsync"


def _install_fake_rsync(
    bin_dir: Path, exit_code: int = 0, stderr_msg: str = ""
) -> Path:
    capture = bin_dir / "captured.json"
    script = bin_dir / "rsync"
    script.write_text(
        f"""#!{sys.executable}
import json, os, sys
from pathlib import Path
Path({str(capture)!r}).write_text(json.dumps({{
    "argv": sys.argv[1:],
    "RSYNC_PROXY": os.environ.get("RSYNC_PROXY"),
    "RSYNC_PASSWORD": os.environ.get("RSYNC_PASSWORD"),
    "RSYNC_RSH": os.environ.get("RSYNC_RSH"),
}}))
if {stderr_msg!r}:
    sys.stderr.write({stderr_msg!r} + "\\n")
raise SystemExit({exit_code})
""",
        encoding="utf-8",
    )
    script.chmod(script.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)
    return capture


def test_rsync_preserves_literal_globs_spaces_and_proxy_toggle(tmp_path: Path) -> None:
    fake_bin = tmp_path / "bin"
    fake_bin.mkdir()
    capture = _install_fake_rsync(fake_bin)
    dest = tmp_path / "dest"

    env = {
        **os.environ,
        "PATH": f"{fake_bin}:{os.environ['PATH']}",
        "SISYPHUS_source": "rsync://example.org/repo/",
        "SISYPHUS_path": str(dest),
        "SISYPHUS_use_proxy": "0",
        "MIRROR_RSYNC_PROXY": "mihomo:8080",
    }
    res = subprocess.run(
        [
            "bash",
            str(RSYNC_WORKER),
            "--exclude",
            "*/debug/*",
            "--exclude",
            "with spaces",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert res.returncode == 0, res.stderr
    data = json.loads(capture.read_text())
    assert data["RSYNC_PROXY"] is None
    assert data["argv"][-6:] == [
        "--exclude",
        "*/debug/*",
        "--exclude",
        "with spaces",
        "rsync://example.org/repo/",
        str(dest),
    ]


def test_rsync_ignores_exit_24_when_enabled(tmp_path: Path) -> None:
    fake_bin = tmp_path / "bin"
    fake_bin.mkdir()
    _install_fake_rsync(fake_bin, exit_code=24, stderr_msg="file has vanished: foo")
    dest = tmp_path / "dest"

    env = {
        **os.environ,
        "PATH": f"{fake_bin}:{os.environ['PATH']}",
        "SISYPHUS_source": "rsync://example.org/repo/",
        "SISYPHUS_path": str(dest),
        "SISYPHUS_ignore_vanish": "1",
    }
    res = subprocess.run(
        ["bash", str(RSYNC_WORKER)],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert res.returncode == 0, res.stderr
