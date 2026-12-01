"""Unit tests for sisyphus/worker-script/crates-io-index.py."""

from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

SCRIPT_PATH = Path(__file__).resolve().parent / "crates-io-index.py"


def _load_module():
    spec = importlib.util.spec_from_file_location("crates_io_index", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _git(cwd: Path, *args: str) -> str:
    res = subprocess.run(
        ["git", "-C", os.fspath(cwd), *args],
        check=True,
        capture_output=True,
        text=True,
    )
    return res.stdout.strip()


def _commit_files(repo: Path, files: dict[str, str | None], message: str) -> str:
    for rel_path, content in files.items():
        target = repo / rel_path
        if content is None:
            if target.exists():
                target.unlink()
            _git(repo, "rm", "-f", rel_path)
        else:
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(content, encoding="utf-8")
            _git(repo, "add", rel_path)
    _git(
        repo,
        "-c",
        "user.name=Test",
        "-c",
        "user.email=test@example.com",
        "commit",
        "-m",
        message,
    )
    return _git(repo, "rev-parse", "HEAD")


class CratesIoIndexSyncTest(unittest.TestCase):
    def setUp(self) -> None:
        self.mod = _load_module()

    def test_full_incremental_noop_and_squash_preserve_mtimes(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            upstream = tmp / "upstream"
            output_dir = tmp / "served"
            state_dir = tmp / "state"
            upstream.mkdir()

            _git(upstream, "init", "-b", "master")
            c1 = _commit_files(
                upstream,
                {
                    "config.json": '{"dl":"https://static.crates.io/crates","api":"https://crates.io"}\n',
                    ".github/workflows/ci.yml": "name: ci\n",
                    "se/rd/serde": '{"name":"serde","vers":"1.0.0","cksum":"aaa"}\n',
                    "ra/nd/rand": '{"name":"rand","vers":"0.8.0","cksum":"bbb"}\n',
                    "1/a": '{"name":"a","vers":"0.1.0","cksum":"ccc"}\n',
                },
                "initial commit",
            )

            # 1. Initial sync -> full materialization, skips dot-files, rewrites config.json.
            s1 = self.mod.sync_crates_io_index(
                source_url=upstream.as_uri(),
                output_dir=output_dir,
                state_dir=state_dir,
                dl_url="https://mirror.sjtu.edu.cn/crates.io/crates/{crate}/{crate}-{version}.crate",
                api_url="https://crates.io",
            )
            self.assertEqual(s1["mode"], "full")
            self.assertEqual(s1["head"], c1)
            self.assertEqual(s1["written"], 3)
            self.assertTrue(s1["config_updated"])
            self.assertFalse((output_dir / ".git").exists())
            self.assertFalse((output_dir / ".github").exists())

            cfg = json.loads((output_dir / "config.json").read_text(encoding="utf-8"))
            self.assertEqual(
                cfg,
                {
                    "dl": "https://mirror.sjtu.edu.cn/crates.io/crates/{crate}/{crate}-{version}.crate",
                    "api": "https://crates.io",
                },
            )

            # Pin old mtimes to prove unchanged files and config.json are NOT touched.
            old_ts = 1_700_000_000
            for p in (
                output_dir / "config.json",
                output_dir / "se/rd/serde",
                output_dir / "ra/nd/rand",
            ):
                os.utime(p, (old_ts, old_ts))

            # 2. No-op sync when HEAD is unchanged.
            s2 = self.mod.sync_crates_io_index(
                source_url=upstream.as_uri(),
                output_dir=output_dir,
                state_dir=state_dir,
            )
            self.assertEqual(s2["mode"], "noop")
            self.assertFalse(s2["config_updated"])
            self.assertEqual(int((output_dir / "config.json").stat().st_mtime), old_ts)
            self.assertEqual(int((output_dir / "se/rd/serde").stat().st_mtime), old_ts)

            # 3. Incremental sync: modify serde, add tokio, delete 1/a.
            c2 = _commit_files(
                upstream,
                {
                    "se/rd/serde": (
                        '{"name":"serde","vers":"1.0.0","cksum":"aaa"}\n'
                        '{"name":"serde","vers":"1.0.1","cksum":"ddd"}\n'
                    ),
                    "to/ki/tokio": '{"name":"tokio","vers":"1.0.0","cksum":"eee"}\n',
                    "1/a": None,
                },
                "incremental update",
            )
            s3 = self.mod.sync_crates_io_index(
                source_url=upstream.as_uri(),
                output_dir=output_dir,
                state_dir=state_dir,
            )
            self.assertEqual(s3["mode"], "incremental")
            self.assertEqual(s3["head"], c2)
            self.assertEqual(s3["written"], 2)
            self.assertEqual(s3["deleted"], 1)
            self.assertFalse(s3["config_updated"])
            self.assertFalse((output_dir / "1/a").exists())
            self.assertFalse((output_dir / "1").exists())
            self.assertTrue((output_dir / "to/ki/tokio").is_file())
            self.assertIn(
                "1.0.1", (output_dir / "se/rd/serde").read_text(encoding="utf-8")
            )
            # Unchanged files kept their mtime.
            self.assertEqual(int((output_dir / "ra/nd/rand").stat().st_mtime), old_ts)
            self.assertEqual(int((output_dir / "config.json").stat().st_mtime), old_ts)

            # 4. Upstream history squash -> falls back to full sync, removes stale files,
            #    still preserves mtime on unchanged files!
            _git(upstream, "checkout", "--orphan", "squashed")
            _git(upstream, "rm", "-rf", ".")
            c3 = _commit_files(
                upstream,
                {
                    "config.json": '{"dl":"https://static.crates.io/crates","api":"https://crates.io"}\n',
                    "ra/nd/rand": '{"name":"rand","vers":"0.8.0","cksum":"bbb"}\n',
                    "se/rd/serde": (
                        '{"name":"serde","vers":"1.0.0","cksum":"aaa"}\n'
                        '{"name":"serde","vers":"1.0.1","cksum":"ddd"}\n'
                    ),
                },
                "squashed history",
            )
            _git(upstream, "branch", "-f", "master", "squashed")
            _git(upstream, "checkout", "master")

            s4 = self.mod.sync_crates_io_index(
                source_url=upstream.as_uri(),
                output_dir=output_dir,
                state_dir=state_dir,
            )
            self.assertEqual(s4["mode"], "full")
            self.assertEqual(s4["head"], c3)
            self.assertEqual(s4["written"], 0)
            self.assertEqual(s4["unchanged"], 2)
            self.assertEqual(s4["deleted"], 1)  # tokio removed
            self.assertFalse((output_dir / "to/ki/tokio").exists())
            self.assertFalse((output_dir / "to").exists())
            self.assertEqual(int((output_dir / "ra/nd/rand").stat().st_mtime), old_ts)
            self.assertEqual(int((output_dir / "config.json").stat().st_mtime), old_ts)

            # 5. Bare mirror HEAD points to refs/heads/master so mirror-clone can fetch HEAD.
            bare_head = _git(state_dir / "index.git", "symbolic-ref", "HEAD")
            self.assertEqual(bare_head, "refs/heads/master")
            bare_rev = _git(state_dir / "index.git", "rev-parse", "HEAD")
            self.assertEqual(bare_rev, c3)


if __name__ == "__main__":
    unittest.main()
