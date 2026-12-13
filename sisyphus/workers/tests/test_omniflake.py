"""Unit tests for mirror_workers.omniflake and omniflake-mirror.nix."""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

WORKERS_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(WORKERS_ROOT / "python"))
import mirror_workers.omniflake as _omni_mod

MIRROR_NIX_PATH = WORKERS_ROOT / "share" / "omniflake" / "omniflake-mirror.nix"
WHITELIST_PATH = WORKERS_ROOT / "share" / "omniflake" / "omniflake-whitelist.txt"

SAMPLE_FLAKE_NIX = """{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    flake-utils.url = "github:numtide/flake-utils";
    systems.url = "github:nix-systems/default";
    flake-parts.url = "github:hercules-ci/flake-parts";
    flake-compat.url = "github:edolstra/flake-compat";
  };
  outputs = _: { ok = true; };
}
"""

SAMPLE_FLAKE_LOCK = (
    json.dumps(
        {
            "nodes": {
                "flake-compat": {
                    "locked": {
                        "lastModified": 1767039857,
                        "narHash": "sha256-vNpUSpF5Nuw8xvDLj2KCwwksIbjua2LZCqhV1LNRDns=",
                        "owner": "edolstra",
                        "repo": "flake-compat",
                        "rev": "5edf11c44bc78a0d334f6334cdaf7d60d732daab",
                        "type": "github",
                    },
                    "original": {
                        "owner": "edolstra",
                        "repo": "flake-compat",
                        "type": "github",
                    },
                },
                "flake-parts": {
                    "inputs": {"nixpkgs-lib": "nixpkgs-lib"},
                    "locked": {
                        "lastModified": 1787559586,
                        "narHash": "sha256-onL0VLf9vPllmT0H/OlURIU5r5t5WIEl7t4tVNKT0Nw=",
                        "owner": "hercules-ci",
                        "repo": "flake-parts",
                        "rev": "9d0d87172c374f89da73c1cfe6d81ae62feac1f1",
                        "type": "github",
                    },
                    "original": {
                        "owner": "hercules-ci",
                        "repo": "flake-parts",
                        "type": "github",
                    },
                },
                "flake-utils": {
                    "inputs": {"systems": "systems"},
                    "locked": {
                        "lastModified": 1731533236,
                        "narHash": "sha256-l0KFg5HjrsfsO/JpG+r7fRrqm12kzFHyUHqHCVpMMbI=",
                        "owner": "numtide",
                        "repo": "flake-utils",
                        "rev": "11707dc2f618dd54ca8739b309ec4fc024de578b",
                        "type": "github",
                    },
                    "original": {
                        "owner": "numtide",
                        "repo": "flake-utils",
                        "type": "github",
                    },
                },
                "nixpkgs": {
                    "locked": {
                        "lastModified": 1787736819,
                        "narHash": "sha256-cV5xEJJK3BvhU8rEd4mC9UsmDi5qscv/kzGPhBRC5WA=",
                        "owner": "NixOS",
                        "repo": "nixpkgs",
                        "rev": "9fbb54b33e91ee4ca368e35a78e0613c720600b3",
                        "type": "github",
                    },
                    "original": {
                        "owner": "NixOS",
                        "ref": "nixos-unstable",
                        "repo": "nixpkgs",
                        "type": "github",
                    },
                },
                "nixpkgs-lib": {
                    "locked": {
                        "lastModified": 1785031560,
                        "narHash": "sha256-OmshNvn2vupOFpYinLUu+1Dnpu4n7Q5N3ggGVNHpkUI=",
                        "owner": "nix-community",
                        "repo": "nixpkgs.lib",
                        "rev": "0e79af5e3d4dcfcd676ab5ba3f95d2e3352e078c",
                        "type": "github",
                    },
                    "original": {
                        "owner": "nix-community",
                        "repo": "nixpkgs.lib",
                        "type": "github",
                    },
                },
                "root": {
                    "inputs": {
                        "flake-compat": "flake-compat",
                        "flake-parts": "flake-parts",
                        "flake-utils": "flake-utils",
                        "nixpkgs": "nixpkgs",
                        "systems": "systems_2",
                    }
                },
                "systems": {
                    "locked": {
                        "lastModified": 1681028828,
                        "narHash": "sha256-Vy1rq5AaRuLzOxct8nz4T6wlgyUR7zLU309k9mBC768=",
                        "owner": "nix-systems",
                        "repo": "default",
                        "rev": "da67096a3b9bf56a91d16901293e51ba5b49a27e",
                        "type": "github",
                    },
                    "original": {
                        "owner": "nix-systems",
                        "repo": "default",
                        "type": "github",
                    },
                },
                "systems_2": {
                    "locked": {
                        "lastModified": 1681028828,
                        "narHash": "sha256-Vy1rq5AaRuLzOxct8nz4T6wlgyUR7zLU309k9mBC768=",
                        "owner": "nix-systems",
                        "repo": "default",
                        "rev": "da67096a3b9bf56a91d16901293e51ba5b49a27e",
                        "type": "github",
                    },
                    "original": {
                        "owner": "nix-systems",
                        "repo": "default",
                        "type": "github",
                    },
                },
            },
            "root": "root",
            "version": 7,
        },
        indent=2,
    )
    + "\n"
)

SAMPLE_LOAD_NIX = """{
  locked,
  lock ? null,
  overrides ? { },
}:
let
  inherit (builtins)
    fetchTree
    fromJSON
    ;
in
fetchTree locked
"""


def _load_module():
    return _omni_mod


def _git(cwd: Path, *args: str, env: dict[str, str] | None = None) -> str:
    res = subprocess.run(
        ["git", "-C", os.fspath(cwd), *args],
        check=True,
        capture_output=True,
        text=True,
        env=env,
    )
    return res.stdout.strip()


def _commit_files(
    repo: Path, files: dict[str, str], message: str, timestamp: int = 1_760_000_000
) -> str:
    for rel_path, content in files.items():
        target = repo / rel_path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content, encoding="utf-8")
        _git(repo, "add", rel_path)
    env = dict(os.environ)
    env["GIT_AUTHOR_DATE"] = f"{timestamp} +0000"
    env["GIT_COMMITTER_DATE"] = f"{timestamp} +0000"
    _git(
        repo,
        "-c",
        "user.name=Test",
        "-c",
        "user.email=test@example.com",
        "commit",
        "-m",
        message,
        env=env,
    )
    return _git(repo, "rev-parse", "HEAD")


class OmniflakeSyncTest(unittest.TestCase):
    def setUp(self) -> None:
        self.mod = _load_module()

    def test_shipped_whitelist_is_valid_and_includes_niri(self) -> None:
        entries = self.mod.normalize_whitelist(
            WHITELIST_PATH.read_text(encoding="utf-8")
        )
        lowered = {e.lower() for e in entries}
        self.assertGreater(len(entries), 80)
        self.assertIn("nixos/nixpkgs", lowered)
        self.assertIn("niri-wm/niri", lowered)
        self.assertIn("sodiboo/niri-flake", lowered)
        self.assertIn("edolstra/flake-compat", lowered)

    def test_deterministic_tarball_noop_and_retention(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            upstream = tmp / "upstream"
            upstream.mkdir()
            _git(upstream, "init", "-b", "main")
            c1 = _commit_files(
                upstream,
                {
                    "flake.nix": SAMPLE_FLAKE_NIX,
                    "flake.lock": SAMPLE_FLAKE_LOCK,
                    "lib/load.nix": SAMPLE_LOAD_NIX,
                    "index.json": "{}\n",
                },
                "initial",
                timestamp=1_760_000_000,
            )

            wl = tmp / "whitelist.txt"
            wl.write_text(
                "# comment\nNixOS/nixpkgs\nniri-wm/niri\nnixos/nixpkgs\n",
                encoding="utf-8",
            )

            out1 = tmp / "out1"
            out2 = tmp / "out2"
            s1 = self.mod.sync_omniflake(
                source_url=upstream.as_uri(),
                output_dir=out1,
                state_dir=tmp / "state1",
                whitelist_path=wl,
                retain_releases=2,
            )
            s2 = self.mod.sync_omniflake(
                source_url=upstream.as_uri(),
                output_dir=out2,
                state_dir=tmp / "state2",
                whitelist_path=wl,
                retain_releases=2,
            )
            self.assertEqual(s1["mode"], "built")
            self.assertEqual(s1["release"], s2["release"])
            self.assertEqual(s1["rev"], c1)

            # Bit-for-bit identical tarballs across independent builds!
            tb1 = (out1 / "releases" / str(s1["release"])).read_bytes()
            tb2 = (out2 / "releases" / str(s2["release"])).read_bytes()
            self.assertEqual(
                hashlib.sha256(tb1).hexdigest(), hashlib.sha256(tb2).hexdigest()
            )

            # Inspect tarball contents & normalized metadata.
            with tarfile.open(out1 / "releases" / str(s1["release"]), "r:gz") as tf:
                names = tf.getnames()
                prefix = f"omniflake-{c1}"
                self.assertIn(f"{prefix}/ALL.txt", names)
                self.assertIn(f"{prefix}/lib/sjtug-mirror.nix", names)
                self.assertIn(f"{prefix}/lib/load.nix", names)
                load_src = (
                    tf.extractfile(f"{prefix}/lib/load.nix").read().decode("utf-8")
                )
                self.assertIn(
                    "fetchTree = (import ./sjtug-mirror.nix).fetchTree;", load_src
                )
                flake_src = tf.extractfile(f"{prefix}/flake.nix").read().decode("utf-8")
                self.assertIn('"github:NixOS/nixpkgs/nixos-unstable"', flake_src)
                self.assertIn(
                    '"git+https://mirror.sjtu.edu.cn/git/nix-flakes/hercules-ci/flake-parts.git"',
                    flake_src,
                )
                self.assertIn(
                    '"git+https://mirror.sjtu.edu.cn/git/nix-flakes/nix-systems/default.git"',
                    flake_src,
                )
                lock_data = json.loads(
                    tf.extractfile(f"{prefix}/flake.lock").read().decode("utf-8")
                )
                # nixpkgs stays untouched
                self.assertEqual(
                    lock_data["nodes"]["nixpkgs"]["locked"]["type"], "github"
                )
                # direct foundation inputs rewrite both locked & original
                self.assertEqual(
                    lock_data["nodes"]["flake-parts"]["locked"]["type"], "git"
                )
                self.assertEqual(
                    lock_data["nodes"]["flake-parts"]["locked"]["url"],
                    "https://mirror.sjtu.edu.cn/git/nix-flakes/hercules-ci/flake-parts.git",
                )
                self.assertEqual(
                    lock_data["nodes"]["flake-parts"]["original"],
                    {
                        "type": "git",
                        "url": "https://mirror.sjtu.edu.cn/git/nix-flakes/hercules-ci/flake-parts.git",
                    },
                )
                # indirect foundation inputs rewrite locked but keep original matching subflake
                self.assertEqual(
                    lock_data["nodes"]["nixpkgs-lib"]["locked"]["url"],
                    "https://mirror.sjtu.edu.cn/git/nix-flakes/nix-community/nixpkgs.lib.git",
                )
                self.assertEqual(
                    lock_data["nodes"]["nixpkgs-lib"]["original"]["type"], "github"
                )
                self.assertEqual(
                    lock_data["nodes"]["systems"]["locked"]["url"],
                    "https://mirror.sjtu.edu.cn/git/nix-flakes/nix-systems/default.git",
                )
                self.assertEqual(
                    lock_data["nodes"]["systems"]["original"]["type"], "github"
                )
                for member in tf.getmembers():
                    self.assertEqual(member.uid, 0)
                    self.assertEqual(member.gid, 0)
                    self.assertEqual(member.mtime, 1_760_000_000)

            # Second run on same output is a no-op.
            s1_again = self.mod.sync_omniflake(
                source_url=upstream.as_uri(),
                output_dir=out1,
                state_dir=tmp / "state1",
                whitelist_path=wl,
                retain_releases=2,
            )
            self.assertEqual(s1_again["mode"], "noop")

            # Push two more commits and verify retention prunes oldest release.
            _commit_files(
                upstream, {"index.json": '{"a": 1}\n'}, "c2", timestamp=1_760_000_100
            )
            s_c2 = self.mod.sync_omniflake(
                source_url=upstream.as_uri(),
                output_dir=out1,
                state_dir=tmp / "state1",
                whitelist_path=wl,
                retain_releases=2,
            )
            _commit_files(
                upstream, {"index.json": '{"a": 2}\n'}, "c3", timestamp=1_760_000_200
            )
            s_c3 = self.mod.sync_omniflake(
                source_url=upstream.as_uri(),
                output_dir=out1,
                state_dir=tmp / "state1",
                whitelist_path=wl,
                retain_releases=2,
            )
            self.assertEqual(s_c3["pruned"], 1)
            remaining = sorted(p.name for p in (out1 / "releases").iterdir())
            self.assertEqual(
                remaining, sorted([str(s_c2["release"]), str(s_c3["release"])])
            )
            latest = json.loads((out1 / "latest.json").read_text(encoding="utf-8"))
            self.assertEqual(latest["filename"], s_c3["release"])
            self.assertEqual(
                (out1 / "latest.txt").read_text(encoding="utf-8").strip(),
                s_c3["release"],
            )

    def test_fails_loudly_when_load_nix_anchor_changes(self) -> None:
        with self.assertRaises(RuntimeError):
            self.mod.patch_load_nix(b"let foo = builtins.fetchTree; in foo\n")

    @unittest.skipUnless(shutil.which("nix"), "nix binary not available")
    def test_mirror_nix_timestamp_and_allowlist_in_nix(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            (tmp / "ALL.txt").write_text(
                "NixOS/nixpkgs\nniri-wm/niri\n", encoding="utf-8"
            )
            (tmp / "lib").mkdir()
            (tmp / "lib" / "sjtug-mirror.nix").write_bytes(
                self.mod.render_mirror_nix(
                    MIRROR_NIX_PATH.read_text(encoding="utf-8"),
                    "https://mirror.sjtu.edu.cn/omniflake/tarballs",
                )
            )
            expr = f"""
              let m = import {tmp}/lib/sjtug-mirror.nix; in {{
                epoch = m.formatTimestamp 0;
                leap = m.formatTimestamp 1709251199;
                y2026 = m.formatTimestamp 1796095853;
                hasNixpkgs = m.allowed ? "nixos/nixpkgs";
                hasNiri = m.allowed ? "niri-wm/niri";
                hasEvil = m.allowed ? "evil/repo";
              }}
            """
            res = subprocess.check_output(
                ["nix", "eval", "--impure", "--json", "--expr", expr],
                text=True,
            )
            got = json.loads(res)
            self.assertEqual(got["epoch"], "19700101000000")
            self.assertEqual(got["leap"], "20240229235959")
            self.assertEqual(got["y2026"], "20261201033053")
            self.assertTrue(got["hasNixpkgs"])
            self.assertTrue(got["hasNiri"])
            self.assertFalse(got["hasEvil"])


if __name__ == "__main__":
    unittest.main()
