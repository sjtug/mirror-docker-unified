"""Focused offline tests for sisyphus/worker-script/mirrorz.py and mirrorz.sh."""

from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parent.parent
MIRRORZ_PY = SCRIPT_DIR / "mirrorz.py"
MIRRORZ_SH = SCRIPT_DIR / "mirrorz.sh"
BASELINE_DIR = Path("/tmp/lug-migration-baseline/mirrorz")


def _run_mirrorz_py(
    site_json: Path,
    lug_config: Path,
    summary_json: Path,
    help_xml: Path,
    cname_json: Path,
    *,
    env: dict[str, str] | None = None,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        [
            sys.executable,
            str(MIRRORZ_PY),
            str(site_json),
            str(lug_config),
            str(summary_json),
            str(help_xml),
            str(cname_json),
        ],
        check=True,
        capture_output=True,
        text=True,
        env=env,
    )


def _write_synthetic_fixtures(tmp: Path) -> tuple[Path, Path, Path, Path]:
    site_json = tmp / "site.json"
    site_json.write_text(
        json.dumps(
            {
                "url": "https://mirror.example.edu.cn",
                "abbr": "Example",
                "name": "Example Mirror",
            }
        ),
        encoding="utf-8",
    )

    summary_json = tmp / "summary.json"
    summary_json.write_text(
        json.dumps(
            {
                "Running": True,
                "WorkerStatus": {
                    ".mirrorz": {
                        "Idle": True,
                        "Result": True,
                        "LastFinished": "2026-01-15T12:00:00Z",
                    },
                    "sjtug-internal": {
                        "Idle": True,
                        "Result": True,
                        "LastFinished": "2026-01-15T12:00:00Z",
                    },
                    "test": {
                        "Idle": True,
                        "Result": True,
                        "LastFinished": "2026-01-15T12:00:00Z",
                    },
                    "alpha": {
                        "Idle": True,
                        "Result": True,
                        "LastFinished": "2026-01-15T12:00:00Z",
                    },
                    "homebrew-bottles": {
                        "Idle": False,
                        "Result": True,
                        "LastFinished": "2026-01-15T12:05:00Z",
                    },
                    "git/crates.io-index": {
                        "Idle": True,
                        "Result": False,
                        "LastFinished": "2026-01-15T12:10:00Z",
                    },
                },
            }
        ),
        encoding="utf-8",
    )

    help_xml = tmp / "help.xml"
    help_xml.write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0">
  <channel>
    <item>
      <title>alpha</title>
      <link>https://mirror.example.edu.cn/docs/alpha</link>
    </item>
    <item>
      <title>crates.io-index</title>
      <link>https://mirror.example.edu.cn/docs/crates.io-index</link>
    </item>
  </channel>
</rss>
""",
        encoding="utf-8",
    )

    cname_json = tmp / "cname.json"
    cname_json.write_text(
        json.dumps(
            {
                "homebrew-bottles": "homebrew-bottles-cname",
                "git/crates.io-index": "crates.io-index.git",
            }
        ),
        encoding="utf-8",
    )

    return site_json, summary_json, help_xml, cname_json


class TestMirrorzPy(unittest.TestCase):
    def test_toml_resolution_and_adhocs(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            site_json, summary_json, help_xml, cname_json = _write_synthetic_fixtures(
                tmp
            )
            lug_toml = tmp / "config.toml"
            lug_toml.write_text(
                """
[defaults.sync]
type = "shell_script"
script = "/worker-script/rsync.sh"
interval = "1h"
source = "rsync://default.example/unused/"

[presets.sync.alpha_preset]
source = "rsync://upstream.example/alpha/"

[repos.alpha.sync]
presets = ["alpha_preset"]

[repos.homebrew-bottles.sync]
type = "external"
source = ""
[repos.homebrew-bottles.mirrorz]
url = "/homebrew-bottles/bottles"

[repos."git/crates.io-index".sync]
source = "https://github.com/rust-lang/crates.io-index.git"

[repos."crates.io-index"]
disabled = true
[repos."crates.io-index".sync]
type = "external"
source = ""
[repos."crates.io-index".mirrorz]
link_to = "git/crates.io-index"
""",
                encoding="utf-8",
            )

            res = _run_mirrorz_py(
                site_json, lug_toml, summary_json, help_xml, cname_json
            )
            data = json.loads(res.stdout)
            by_cname = {m["cname"]: m for m in data["mirrors"]}
            self.assertEqual(
                set(by_cname.keys()),
                {
                    "alpha",
                    "homebrew-bottles-cname",
                    "crates.io-index.git",
                    "crates.io-index",
                },
            )
            self.assertEqual(
                by_cname["alpha"]["upstream"], "rsync://upstream.example/alpha/"
            )
            self.assertEqual(
                by_cname["alpha"]["help"], "https://mirror.example.edu.cn/docs/alpha"
            )
            self.assertEqual(
                by_cname["homebrew-bottles-cname"]["url"], "/homebrew-bottles/bottles"
            )
            self.assertEqual(by_cname["homebrew-bottles-cname"]["upstream"], "")
            self.assertEqual(by_cname["crates.io-index"]["url"], "/crates.io-index")
            self.assertEqual(
                by_cname["crates.io-index"]["status"],
                by_cname["crates.io-index.git"]["status"],
            )
            self.assertEqual(
                by_cname["crates.io-index"]["help"],
                "https://mirror.example.edu.cn/docs/crates.io-index",
            )

    def test_enriched_sisyphus_status_fields(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            site_json, summary_json, help_xml, cname_json = _write_synthetic_fixtures(
                tmp
            )
            summary_json.write_text(
                json.dumps(
                    {
                        "Running": True,
                        "WorkerStatus": {
                            "ok-repo": {
                                "Idle": True,
                                "Result": True,
                                "State": "idle",
                                "LastOutcome": "success",
                                "LastFinished": "2026-01-15T12:00:00Z",
                            },
                            "running-after-timeout": {
                                "Idle": False,
                                "Result": False,
                                "State": "running",
                                "LastOutcome": "timeout",
                                "LastFinished": "2026-01-15T10:00:00Z",
                                "CurrentStartTime": "2026-01-15T12:30:00Z",
                                "LastAttemptFinished": "2026-01-15T12:00:00Z",
                            },
                            "failed-idle": {
                                "Idle": True,
                                "Result": False,
                                "State": "idle",
                                "LastOutcome": "fail",
                                "LastFinished": "2026-01-15T10:00:00Z",
                                "LastAttemptFinished": "2026-01-15T12:15:00Z",
                            },
                        },
                    }
                ),
                encoding="utf-8",
            )
            lug_toml = tmp / "config.toml"
            lug_toml.write_text(
                """
[defaults.sync]
type = "shell_script"
script = "/worker-script/rsync.sh"
interval = "1h"

[repos.ok-repo.sync]
source = "rsync://example/ok/"

[repos.running-after-timeout.sync]
source = "rsync://example/run/"

[repos.failed-idle.sync]
source = "rsync://example/fail/"
""",
                encoding="utf-8",
            )

            res = _run_mirrorz_py(
                site_json, lug_toml, summary_json, help_xml, cname_json
            )
            data = json.loads(res.stdout)
            by_cname = {m["cname"]: m for m in data["mirrors"]}
            # 2026-01-15T10:00:00Z = 1768471200
            # 2026-01-15T12:00:00Z = 1768478400
            # 2026-01-15T12:15:00Z = 1768479300
            # 2026-01-15T12:30:00Z = 1768480200
            self.assertEqual(by_cname["ok-repo"]["status"], "S1768478400")
            self.assertEqual(
                by_cname["running-after-timeout"]["status"],
                "Y1768480200O1768471200",
            )
            self.assertEqual(
                by_cname["failed-idle"]["status"],
                "F1768479300O1768471200",
            )

    def test_ftp_redirect_status_overlay(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            site_json, summary_json, help_xml, cname_json = _write_synthetic_fixtures(
                tmp
            )
            summary_json.write_text(
                json.dumps(
                    {
                        "Running": True,
                        "WorkerStatus": {
                            "debian": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:00:00Z",
                            },
                            "ubuntu": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:59:00Z",
                            },
                            "ubuntu-cdimage": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:59:00Z",
                            },
                            "fedora": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:59:00Z",
                            },
                        },
                    }
                ),
                encoding="utf-8",
            )
            ftp_summary_json = tmp / "ftp-summary.json"
            ftp_summary_json.write_text(
                json.dumps(
                    {
                        "Running": True,
                        "WorkerStatus": {
                            # Should NOT overwrite siyuan's own local debian!
                            "debian": {
                                "Idle": True,
                                "Result": False,
                                "LastFinished": "2026-01-15T09:00:00Z",
                            },
                            "ubuntu": {
                                "Idle": False,
                                "Result": True,
                                "State": "running",
                                "LastFinished": "2026-01-15T10:00:00Z",
                                "CurrentStartTime": "2026-01-15T12:30:00Z",
                            },
                            "ubuntu-cd": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T11:00:00Z",
                            },
                            "fedora": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:59:00Z",
                            },
                            "fedora/linux": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T10:00:00Z",
                            },
                            "fedora/epel": {
                                "Idle": True,
                                "Result": False,
                                "State": "idle",
                                "LastFinished": "2026-01-15T10:00:00Z",
                                "LastAttemptFinished": "2026-01-15T12:15:00Z",
                            },
                        },
                    }
                ),
                encoding="utf-8",
            )
            lug_toml = tmp / "config.toml"
            lug_toml.write_text(
                """
[defaults.sync]
type = "shell_script"
script = "/worker-script/rsync.sh"
interval = "1h"

[repos.debian.sync]
source = "rsync://example/debian/"

[repos.ubuntu.sync]
type = "external"
[repos.ubuntu.serve]
mode = "redir"
target = "{scheme}://ftp.sjtu.edu.cn/ubuntu/"

[repos.ubuntu-cdimage.sync]
type = "external"
[repos.ubuntu-cdimage.serve]
mode = "redir"
target = "{scheme}://ftp.sjtu.edu.cn/ubuntu-cd"

[repos.fedora.sync]
type = "external"
[repos.fedora.serve]
mode = "redir"
target = "{scheme}://ftp.sjtu.edu.cn/fedora"
""",
                encoding="utf-8",
            )

            res = subprocess.run(
                [
                    sys.executable,
                    str(MIRRORZ_PY),
                    "--ftp-summary",
                    str(ftp_summary_json),
                    str(site_json),
                    str(lug_toml),
                    str(summary_json),
                    str(help_xml),
                    str(cname_json),
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            data = json.loads(res.stdout)
            by_cname = {m["cname"]: m for m in data["mirrors"]}
            # Local debian stays untouched (S at 12:00Z = 1768478400)
            self.assertEqual(by_cname["debian"]["status"], "S1768478400")
            # Redirected ubuntu picks up ftp running status (Y at 12:30Z O 10:00Z)
            self.assertEqual(by_cname["ubuntu"]["status"], "Y1768480200O1768471200")
            # Aliased ubuntu-cdimage maps to ftp's ubuntu-cd (S at 11:00Z = 1768474800)
            self.assertEqual(by_cname["ubuntu-cdimage"]["status"], "S1768474800")
            # Umbrella fedora aggregates fedora/linux + fedora/epel (epel failed at 12:15Z O 10:00Z)
            self.assertEqual(by_cname["fedora"]["status"], "F1768479300O1768471200")

    def test_disabled_repos_excluded_from_worker_status(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            site_json, summary_json, help_xml, cname_json = _write_synthetic_fixtures(
                tmp
            )
            summary_json.write_text(
                json.dumps(
                    {
                        "Running": True,
                        "WorkerStatus": {
                            "fedora": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:59:00Z",
                            },
                            "fedora/linux": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T10:00:00Z",
                            },
                            "fedora/epel": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:00:00Z",
                            },
                            "git/crates.io-index": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:10:00Z",
                            },
                        },
                    }
                ),
                encoding="utf-8",
            )
            cname_json.write_text(
                json.dumps(
                    {
                        "fedora/linux": "fedora",
                        "fedora/epel": "epel",
                        "git/crates.io-index": "crates.io-index.git",
                    }
                ),
                encoding="utf-8",
            )
            lug_toml = tmp / "config.toml"
            lug_toml.write_text(
                """
[defaults.sync]
type = "external"

[repos.fedora]
disabled = true
[repos.fedora.serve]
mode = "redir"
target = "{scheme}://ftp.sjtu.edu.cn/fedora"

[repos."fedora/linux".serve]
mode = "redir"
target = "{scheme}://ftp.sjtu.edu.cn/fedora/linux"

[repos."fedora/epel".serve]
mode = "redir"
target = "{scheme}://ftp.sjtu.edu.cn/fedora/epel"

[repos."git/crates.io-index".serve]
mode = "git"

[repos."crates.io-index"]
disabled = true
[repos."crates.io-index".mirrorz]
link_to = "git/crates.io-index"
""",
                encoding="utf-8",
            )

            res = _run_mirrorz_py(
                site_json, lug_toml, summary_json, help_xml, cname_json
            )
            data = json.loads(res.stdout)
            fedora_entries = [m for m in data["mirrors"] if m["cname"] == "fedora"]
            self.assertEqual(len(fedora_entries), 1)
            self.assertEqual(fedora_entries[0]["url"], "/fedora/linux")
            by_cname = {m["cname"]: m for m in data["mirrors"]}
            self.assertEqual(by_cname["epel"]["url"], "/fedora/epel")
            # Disabled adhoc link_to alias still works.
            self.assertEqual(by_cname["crates.io-index"]["url"], "/crates.io-index")

    def test_siyuan_config_fedora_and_rustup_mirrorz_mapping(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            _, summary_json, help_xml, cname_json = _write_synthetic_fixtures(tmp)
            summary_json.write_text(
                json.dumps(
                    {
                        "Running": True,
                        "WorkerStatus": {
                            "fedora": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:59:00Z",
                            },
                            "fedora/linux": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T10:00:00Z",
                            },
                            "fedora/epel": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:00:00Z",
                            },
                            "rust-static": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:00:00Z",
                            },
                        },
                    }
                ),
                encoding="utf-8",
            )
            cname_json.write_text(
                json.dumps(
                    {
                        "fedora/linux": "fedora",
                        "fedora/epel": "epel",
                        "rust-static": "rustup",
                    }
                ),
                encoding="utf-8",
            )
            res = _run_mirrorz_py(
                SCRIPT_DIR / "mirrorz" / "siyuan.json",
                REPO_ROOT / "hosts/mirror-siyuan/config.toml",
                summary_json,
                help_xml,
                cname_json,
            )
            data = json.loads(res.stdout)
            fedora_entries = [m for m in data["mirrors"] if m["cname"] == "fedora"]
            self.assertEqual(len(fedora_entries), 1)
            self.assertEqual(fedora_entries[0]["url"], "/fedora/linux")
            by_cname = {m["cname"]: m for m in data["mirrors"]}
            self.assertEqual(by_cname["epel"]["url"], "/fedora/epel")
            self.assertEqual(by_cname["rustup"]["url"], "/rust-static")
            self.assertEqual(
                by_cname["rustup"]["upstream"], "https://static.rust-lang.org/"
            )

    def test_upstream_fallbacks_origin_redirect_and_ftp_config(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            site_json, summary_json, help_xml, cname_json = _write_synthetic_fixtures(
                tmp
            )
            summary_json.write_text(
                json.dumps(
                    {
                        "Running": True,
                        "WorkerStatus": {
                            "git/brew.git": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:00:00Z",
                            },
                            "mongodb": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:00:00Z",
                            },
                            "ubuntu-cdimage": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:00:00Z",
                            },
                            "fedora/linux": {
                                "Idle": True,
                                "Result": True,
                                "LastFinished": "2026-01-15T12:00:00Z",
                            },
                        },
                    }
                ),
                encoding="utf-8",
            )
            cname_json.write_text(
                json.dumps(
                    {
                        "git/brew.git": "brew.git",
                        "fedora/linux": "fedora",
                    }
                ),
                encoding="utf-8",
            )
            lug_toml = tmp / "config.toml"
            lug_toml.write_text(
                """
[defaults.sync]
type = "shell_script"
script = "/worker-script/rsync.sh"
interval = "1h"

[repos."git/brew.git".sync]
script = "/worker-script/zhiyuan/worker-script/git.sh"
[repos."git/brew.git".sync.env]
origin = "https://github.com/Homebrew/brew.git"
[repos."git/brew.git".serve]
mode = "git"

[repos.mongodb.sync]
type = "external"
[repos.mongodb.serve]
mode = "redir"
target = "{scheme}://mirror.nju.edu.cn/mongodb/"

[repos.ubuntu-cdimage.sync]
type = "external"
[repos.ubuntu-cdimage.serve]
mode = "redir"
target = "{scheme}://ftp.sjtu.edu.cn/ubuntu-cd"

[repos."fedora/linux".sync]
type = "external"
[repos."fedora/linux".serve]
mode = "redir"
target = "{scheme}://ftp.sjtu.edu.cn/fedora/linux"
""",
                encoding="utf-8",
            )
            ftp_toml = tmp / "config.ftp.toml"
            ftp_toml.write_text(
                """
[defaults.sync]
type = "shell_script"
script = "/worker-script/rsync.sh"
interval = "1h"

[repos.ubuntu-cd.sync]
source = "rsync://releases.ubuntu.com/releases/"

[repos."fedora/linux".sync]
source = "rsync://mirrors.kernel.org/fedora/"
""",
                encoding="utf-8",
            )

            res = subprocess.run(
                [
                    sys.executable,
                    str(MIRRORZ_PY),
                    "--ftp-config",
                    str(ftp_toml),
                    str(site_json),
                    str(lug_toml),
                    str(summary_json),
                    str(help_xml),
                    str(cname_json),
                ],
                check=True,
                capture_output=True,
                text=True,
            )
            data = json.loads(res.stdout)
            by_cname = {m["cname"]: m for m in data["mirrors"]}
            self.assertEqual(
                by_cname["brew.git"]["upstream"],
                "https://github.com/Homebrew/brew.git",
            )
            self.assertEqual(
                by_cname["mongodb"]["upstream"],
                "https://mirror.nju.edu.cn/mongodb/",
            )
            self.assertEqual(
                by_cname["ubuntu-cdimage"]["upstream"],
                "rsync://releases.ubuntu.com/releases/",
            )
            self.assertEqual(
                by_cname["fedora"]["upstream"],
                "rsync://mirrors.kernel.org/fedora/",
            )

    def test_all_active_repos_on_both_sites_have_upstream(self) -> None:
        import sisyphus_schema

        ftp_toml = REPO_ROOT / "hosts/mirror-ftp/config.toml"
        for site in ("siyuan", "zhiyuan"):
            toml_path = REPO_ROOT / f"hosts/mirror-{site}/config.toml"
            cfg = sisyphus_schema.load_config(os.fspath(toml_path))
            active_workers = {
                r["name"]: {
                    "Idle": True,
                    "Result": True,
                    "LastFinished": "2026-01-15T12:00:00Z",
                }
                for r in cfg["repos"]
                if not r.get("disabled")
            }
            with self.subTest(site=site), tempfile.TemporaryDirectory() as td:
                tmp = Path(td)
                _, summary_json, help_xml, cname_json = _write_synthetic_fixtures(tmp)
                summary_json.write_text(
                    json.dumps({"Running": True, "WorkerStatus": active_workers}),
                    encoding="utf-8",
                )
                cname_json.write_text("{}", encoding="utf-8")
                res = subprocess.run(
                    [
                        sys.executable,
                        str(MIRRORZ_PY),
                        "--ftp-config",
                        str(ftp_toml),
                        str(SCRIPT_DIR / "mirrorz" / f"{site}.json"),
                        str(toml_path),
                        str(summary_json),
                        str(help_xml),
                        str(cname_json),
                    ],
                    check=True,
                    capture_output=True,
                    text=True,
                )
                data = json.loads(res.stdout)
                missing = [m["cname"] for m in data["mirrors"] if not m.get("upstream")]
                self.assertEqual(missing, [])
                if site == "siyuan":
                    by_cname = {m["cname"]: m for m in data["mirrors"]}
                    self.assertEqual(
                        by_cname["homebrew-bottles"]["url"], "/homebrew-bottles"
                    )
                    self.assertNotIn("homebrew-bottles/api", by_cname)
                    self.assertEqual(
                        by_cname["crates.io-index"]["url"], "/crates.io-index"
                    )
                    self.assertEqual(
                        by_cname["crates.io-index"]["upstream"],
                        "https://github.com/rust-lang/crates.io-index.git",
                    )
                    self.assertNotIn("crates.io", by_cname)

    @unittest.skipUnless(
        BASELINE_DIR.is_dir(), "/tmp/lug-migration-baseline/mirrorz not present"
    )
    def test_baseline_direct_toml_parity_both_sites(self) -> None:
        fixtures = BASELINE_DIR / "fixtures"
        for site in ("siyuan", "zhiyuan"):
            toml_path = REPO_ROOT / f"hosts/mirror-{site}/config.toml"
            with self.subTest(site=site):
                res = _run_mirrorz_py(
                    SCRIPT_DIR / "mirrorz" / f"{site}.json",
                    toml_path,
                    fixtures / f"summary.{site}.json",
                    fixtures / "help.xml",
                    fixtures / "cname.json",
                )
                expected = (BASELINE_DIR / f"{site}.json").read_text(encoding="utf-8")
                self.assertEqual(res.stdout, expected)


class TestMirrorzSh(unittest.TestCase):
    def test_shell_syntax(self) -> None:
        subprocess.run(["bash", "-n", str(MIRRORZ_SH)], check=True)

    def test_resolve_site_config_returns_toml_path(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            env = os.environ.copy()
            env["MIRRORZ_CONFIG_DIR"] = td
            res = subprocess.run(
                [
                    "bash",
                    "-c",
                    f'source "{MIRRORZ_SH}" && resolve_site_config zhiyuan',
                ],
                check=True,
                capture_output=True,
                text=True,
                env=env,
            )
            self.assertEqual(res.stdout.strip(), f"{td}/config.zhiyuan.toml")


if __name__ == "__main__":
    unittest.main()
