#!/usr/bin/env python3
"""Sync rust-lang/crates.io-index into a Cargo sparse-index directory.

Maintains a bare git mirror + state file in ``LUG_state_dir`` and materializes
only crate metadata files plus a rewritten ``config.json`` into ``LUG_path``:
- Never exposes ``.git`` or dot-prefixed repository files in the served tree.
- Applies incremental ``git diff`` updates when history is fast-forwardable.
- Falls back to full tree reconciliation on first run or upstream history
  squashes while preserving ``mtime`` (and thus Caddy ETags) on unchanged files.
- Writes files and ``config.json`` atomically via temp-file + ``os.replace``.
"""

from __future__ import annotations

import fcntl
import json
import os
import subprocess
import sys
import threading
import time
from collections.abc import Iterable, Iterator
from pathlib import Path

STATE_VERSION = 1
DEFAULT_SOURCE = "https://github.com/rust-lang/crates.io-index.git"
DEFAULT_STATE_DIR = "/srv/mirror/.mirror-clone-buffer/crates.io"
DEFAULT_DL_URL = (
    "https://mirror.sjtu.edu.cn/crates.io/crates/{crate}/{crate}-{version}.crate"
)
DEFAULT_API_URL = "https://crates.io"
DEFAULT_PROXY = "http://mihomo:8080"
DEFAULT_TIMEOUT = 600


def is_index_rel_path(rel_path: str) -> bool:
    """Return True if ``rel_path`` is a crate index file to materialize."""
    if not rel_path or rel_path == "config.json" or rel_path.startswith("/"):
        return False
    parts = rel_path.split("/")
    for part in parts:
        if not part or part in (".", "..") or part.startswith("."):
            return False
    return True


def _apply_proxy_env(env: dict[str, str]) -> dict[str, str]:
    use_proxy = env.get("LUG_use_proxy", "").strip().lower()
    if use_proxy and use_proxy not in ("false", "0", "no"):
        for key in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY"):
            env.setdefault(key, DEFAULT_PROXY)
        no_proxy = (
            env.get("NO_PROXY") or env.get("no_proxy") or "localhost,127.0.0.1,::1"
        )
        env["NO_PROXY"] = no_proxy
        env["no_proxy"] = no_proxy
    return env


def _run_git(
    git_dir: Path | None,
    args: list[str],
    *,
    env: dict[str, str] | None = None,
    timeout: int | None = None,
) -> bytes:
    cmd = ["git"]
    if git_dir is not None:
        cmd.extend(["--git-dir", os.fspath(git_dir)])
    cmd.extend(args)
    res = subprocess.run(
        cmd,
        check=False,
        capture_output=True,
        env=env,
        timeout=timeout,
    )
    if res.returncode != 0:
        stderr = res.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError(
            f"git {' '.join(args)} failed (rc={res.returncode}): {stderr}"
        )
    return res.stdout


def _git_is_ancestor(git_dir: Path, ancestor: str, descendant: str) -> bool:
    res = subprocess.run(
        [
            "git",
            "--git-dir",
            os.fspath(git_dir),
            "merge-base",
            "--is-ancestor",
            ancestor,
            descendant,
        ],
        check=False,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    return res.returncode == 0


def _sync_bare_repo(
    git_dir: Path,
    source_url: str,
    *,
    env: dict[str, str],
    timeout: int,
) -> str:
    if not (git_dir / "HEAD").is_file():
        git_dir.parent.mkdir(parents=True, exist_ok=True)
        _run_git(None, ["init", "--bare", os.fspath(git_dir)], env=env)
    _run_git(
        git_dir,
        ["symbolic-ref", "HEAD", "refs/heads/master"],
        env=env,
    )
    _run_git(
        git_dir,
        ["fetch", "--force", "--no-tags", source_url, "HEAD:refs/heads/master"],
        env=env,
        timeout=timeout,
    )
    head_sha = (
        _run_git(git_dir, ["rev-parse", "refs/heads/master"], env=env)
        .decode("ascii")
        .strip()
    )
    _run_git(git_dir, ["gc", "--auto"], env=env)
    return head_sha


def _stream_git_blobs(
    git_dir: Path,
    head_sha: str,
    rel_paths: Iterable[str],
) -> Iterator[tuple[str, bytes]]:
    """Yield ``(rel_path, content)`` for each requested path via one cat-file process."""
    path_list = list(rel_paths)
    if not path_list:
        return

    proc = subprocess.Popen(
        ["git", "--git-dir", os.fspath(git_dir), "cat-file", "--batch"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    assert proc.stdin is not None
    assert proc.stdout is not None
    assert proc.stderr is not None

    write_error: list[OSError | ValueError] = []

    def _writer() -> None:
        try:
            for rel_path in path_list:
                proc.stdin.write(f"{head_sha}:{rel_path}\n".encode())
            proc.stdin.close()
        except (OSError, ValueError) as exc:  # pragma: no cover - defensive pipe guard
            write_error.append(exc)

    writer_thread = threading.Thread(target=_writer, daemon=True)
    writer_thread.start()

    try:
        for rel_path in path_list:
            header = proc.stdout.readline()
            if not header:
                raise RuntimeError(
                    f"unexpected EOF from git cat-file while reading {rel_path!r}"
                )
            line = header.decode("utf-8", errors="replace").rstrip("\r\n")
            if line.endswith(" missing"):
                continue
            parts = line.split()
            if len(parts) < 3:
                raise RuntimeError(f"unexpected git cat-file header: {line!r}")
            obj_type = parts[1]
            size = int(parts[2])
            data = proc.stdout.read(size)
            if len(data) != size:
                raise RuntimeError(
                    f"short read from git cat-file for {rel_path!r}: {len(data)} != {size}"
                )
            lf = proc.stdout.read(1)
            if lf != b"\n":
                raise RuntimeError(
                    f"missing trailing LF from git cat-file for {rel_path!r}"
                )
            if obj_type == "blob":
                yield rel_path, data
    finally:
        writer_thread.join()
        stderr = proc.stderr.read().decode("utf-8", errors="replace").strip()
        proc.stdout.close()
        proc.stderr.close()
        rc = proc.wait()
        if write_error:
            raise write_error[0]
        if rc != 0:
            raise RuntimeError(f"git cat-file --batch failed (rc={rc}): {stderr}")


def _write_if_changed(target: Path, content: bytes) -> bool:
    """Write ``content`` atomically only if ``target`` is missing or differs."""
    try:
        st = target.stat()
        if st.st_size == len(content) and target.read_bytes() == content:
            return False
    except FileNotFoundError:
        pass

    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.parent / f".{target.name}.tmp.{os.getpid()}"
    try:
        with open(tmp, "wb") as fp:
            fp.write(content)
        os.chmod(tmp, 0o644)
        os.replace(tmp, target)
    except BaseException:
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass
        raise
    return True


def _prune_empty_parents(start: Path, stop: Path) -> None:
    cur = start
    while cur != stop and stop in cur.parents:
        try:
            cur.rmdir()
        except OSError:
            break
        cur = cur.parent


def _parse_diff_name_status_z(raw: bytes) -> tuple[list[str], list[str]]:
    """Parse ``git diff --no-renames --name-status -z`` into (to_write, to_delete)."""
    tokens = raw.split(b"\x00")
    to_write: list[str] = []
    to_delete: list[str] = []
    idx = 0
    while idx + 1 < len(tokens):
        status_b = tokens[idx]
        path_b = tokens[idx + 1]
        idx += 2
        if not status_b:
            break
        status = status_b.decode("ascii", errors="replace")
        rel_path = path_b.decode("utf-8")
        if not is_index_rel_path(rel_path):
            continue
        if status.startswith("D"):
            to_delete.append(rel_path)
        else:
            to_write.append(rel_path)
    return to_write, to_delete


def _list_tree_paths(git_dir: Path, head_sha: str) -> list[str]:
    raw = _run_git(git_dir, ["ls-tree", "-r", "-z", "--name-only", head_sha])
    paths: list[str] = []
    for entry in raw.split(b"\x00"):
        if not entry:
            continue
        rel_path = entry.decode("utf-8")
        if is_index_rel_path(rel_path):
            paths.append(rel_path)
    return paths


def _load_state(state_file: Path) -> dict | None:
    try:
        data = json.loads(state_file.read_text(encoding="utf-8"))
    except (FileNotFoundError, json.JSONDecodeError, OSError):
        return None
    if not isinstance(data, dict) or data.get("version") != STATE_VERSION:
        return None
    return data


def _save_state(state_file: Path, commit: str, now_unix: int) -> None:
    state_file.parent.mkdir(parents=True, exist_ok=True)
    payload = (
        json.dumps(
            {
                "version": STATE_VERSION,
                "last_commit": commit,
                "last_sync_unix": now_unix,
            },
            indent=2,
        )
        + "\n"
    ).encode("utf-8")
    tmp = state_file.parent / f".{state_file.name}.tmp.{os.getpid()}"
    with open(tmp, "wb") as fp:
        fp.write(payload)
    os.chmod(tmp, 0o644)
    os.replace(tmp, state_file)


def _render_config_json(dl_url: str, api_url: str) -> bytes:
    return (
        json.dumps(
            {
                "dl": dl_url,
                "api": api_url,
            },
            indent=2,
        )
        + "\n"
    ).encode("utf-8")


def sync_crates_io_index(
    *,
    source_url: str,
    output_dir: Path,
    state_dir: Path,
    dl_url: str = DEFAULT_DL_URL,
    api_url: str = DEFAULT_API_URL,
    env: dict[str, str] | None = None,
    timeout: int = DEFAULT_TIMEOUT,
) -> dict[str, object]:
    """Sync upstream git repo and materialize Cargo sparse index."""
    run_env = _apply_proxy_env(dict(os.environ if env is None else env))
    state_dir.mkdir(parents=True, exist_ok=True)
    output_dir.mkdir(parents=True, exist_ok=True)

    lock_path = state_dir / "index.lock"
    with open(lock_path, "wb") as lock_fp:
        fcntl.flock(lock_fp.fileno(), fcntl.LOCK_EX)

        git_dir = state_dir / "index.git"
        state_file = state_dir / "index-state.json"
        config_path = output_dir / "config.json"

        head_sha = _sync_bare_repo(git_dir, source_url, env=run_env, timeout=timeout)
        prev_state = _load_state(state_file)
        prev_commit = (
            prev_state.get("last_commit")
            if isinstance(prev_state, dict)
            and isinstance(prev_state.get("last_commit"), str)
            else None
        )

        written = 0
        unchanged = 0
        deleted = 0

        if prev_commit == head_sha and config_path.is_file():
            mode = "noop"
        elif (
            prev_commit
            and config_path.is_file()
            and _git_is_ancestor(git_dir, prev_commit, head_sha)
        ):
            mode = "incremental"
            diff_raw = _run_git(
                git_dir,
                [
                    "diff",
                    "--no-renames",
                    "--name-status",
                    "-z",
                    f"{prev_commit}..{head_sha}",
                ],
                env=run_env,
            )
            to_write, to_delete = _parse_diff_name_status_z(diff_raw)
            for rel_path, content in _stream_git_blobs(git_dir, head_sha, to_write):
                if _write_if_changed(output_dir / rel_path, content):
                    written += 1
                else:
                    unchanged += 1
            for rel_path in to_delete:
                target = output_dir / rel_path
                try:
                    target.unlink()
                    deleted += 1
                except FileNotFoundError:
                    pass
                _prune_empty_parents(target.parent, output_dir)
        else:
            mode = "full"
            tracked_paths = _list_tree_paths(git_dir, head_sha)
            tracked_set = set(tracked_paths)

            # Remove stale files not present in the current index tree.
            for root, dirs, files in os.walk(output_dir, topdown=False):
                root_path = Path(root)
                for fname in files:
                    if fname == "config.json" and root_path == output_dir:
                        continue
                    full_path = root_path / fname
                    rel_path = full_path.relative_to(output_dir).as_posix()
                    if rel_path not in tracked_set:
                        try:
                            full_path.unlink()
                            deleted += 1
                        except FileNotFoundError:
                            pass
                if root_path != output_dir:
                    try:
                        root_path.rmdir()
                    except OSError:
                        pass

            for rel_path, content in _stream_git_blobs(
                git_dir, head_sha, tracked_paths
            ):
                if _write_if_changed(output_dir / rel_path, content):
                    written += 1
                else:
                    unchanged += 1

        config_bytes = _render_config_json(dl_url, api_url)
        config_updated = _write_if_changed(config_path, config_bytes)

        now_unix = int(time.time())
        _save_state(state_file, head_sha, now_unix)

        return {
            "mode": mode,
            "head": head_sha,
            "written": written,
            "unchanged": unchanged,
            "deleted": deleted,
            "config_updated": config_updated,
        }


def main() -> int:
    output_dir_str = os.environ.get("LUG_path", "").strip()
    if not output_dir_str:
        print("crates-io-index.py: LUG_path is required", file=sys.stderr)
        return 2

    source_url = os.environ.get("LUG_source", "").strip() or DEFAULT_SOURCE
    state_dir = Path(os.environ.get("LUG_state_dir", "").strip() or DEFAULT_STATE_DIR)
    dl_url = os.environ.get("LUG_dl_url", "").strip() or DEFAULT_DL_URL
    api_url = os.environ.get("LUG_api_url", "").strip() or DEFAULT_API_URL
    timeout_str = os.environ.get("LUG_timeout", "").strip()
    timeout = int(timeout_str) if timeout_str.isdigit() else DEFAULT_TIMEOUT

    stats = sync_crates_io_index(
        source_url=source_url,
        output_dir=Path(output_dir_str),
        state_dir=state_dir,
        dl_url=dl_url,
        api_url=api_url,
        timeout=timeout,
    )
    print(
        f"[crates-io-index] mode={stats['mode']} head={stats['head']} "
        f"written={stats['written']} unchanged={stats['unchanged']} "
        f"deleted={stats['deleted']} config_updated={stats['config_updated']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
