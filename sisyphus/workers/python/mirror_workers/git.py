"""Shared bare-Git mirroring, locking, and cat-file --batch streaming helpers."""

from __future__ import annotations

import fcntl
import os
import subprocess
import threading
from collections.abc import Iterable, Iterator
from contextlib import contextmanager
from pathlib import Path


@contextmanager
def file_lock(lock_path: Path) -> Iterator[None]:
    """Acquire an exclusive advisory flock on ``lock_path``."""
    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with open(lock_path, "wb") as lock_fp:
        fcntl.flock(lock_fp.fileno(), fcntl.LOCK_EX)
        yield


def run_git(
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


def git_is_ancestor(git_dir: Path, ancestor: str, descendant: str) -> bool:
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


def sync_bare_repo(
    git_dir: Path,
    source_url: str,
    *,
    branch: str = "main",
    env: dict[str, str],
    timeout: int = 600,
) -> tuple[str, int]:
    """Initialize/fetch a bare mirror into ``refs/heads/<branch>`` and return ``(head_sha, commit_ts)``."""
    ref = f"refs/heads/{branch}"
    if not (git_dir / "HEAD").is_file():
        git_dir.parent.mkdir(parents=True, exist_ok=True)
        run_git(None, ["init", "--bare", os.fspath(git_dir)], env=env)
    run_git(git_dir, ["symbolic-ref", "HEAD", ref], env=env)
    run_git(
        git_dir,
        ["fetch", "--force", "--no-tags", source_url, f"HEAD:{ref}"],
        env=env,
        timeout=timeout,
    )
    head_sha = run_git(git_dir, ["rev-parse", ref], env=env).decode("ascii").strip()
    commit_ts = int(
        run_git(git_dir, ["show", "-s", "--format=%ct", head_sha], env=env)
        .decode("ascii")
        .strip()
    )
    run_git(git_dir, ["gc", "--auto"], env=env)
    return head_sha, commit_ts


def stream_git_batch(
    git_dir: Path,
    specs: Iterable[str],
    *,
    allow_missing: bool = False,
) -> Iterator[tuple[str, bytes]]:
    """Stream blob payloads for ``specs`` using a single ``git cat-file --batch`` process."""
    spec_list = list(specs)
    if not spec_list:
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

    write_error: list[BaseException] = []

    def _writer() -> None:
        try:
            for spec in spec_list:
                proc.stdin.write(f"{spec}\n".encode())
            proc.stdin.close()
        except BaseException as exc:  # noqa: BLE001
            write_error.append(exc)

    writer = threading.Thread(target=_writer, daemon=True)
    writer.start()

    try:
        for spec in spec_list:
            header = proc.stdout.readline()
            if not header:
                raise RuntimeError(f"unexpected EOF from git cat-file for {spec!r}")
            line = header.decode("utf-8", errors="replace").rstrip("\r\n")
            if line.endswith(" missing"):
                if allow_missing:
                    continue
                raise RuntimeError(f"missing git object for {spec!r}: {line!r}")
            parts = line.split()
            if len(parts) < 3:
                raise RuntimeError(f"unexpected git cat-file header: {line!r}")
            obj_type = parts[1]
            size = int(parts[2])
            data = proc.stdout.read(size)
            if len(data) != size:
                raise RuntimeError(
                    f"short read from git cat-file for {spec!r}: {len(data)} != {size}"
                )
            if proc.stdout.read(1) != b"\n":
                raise RuntimeError(
                    f"missing trailing LF from git cat-file for {spec!r}"
                )
            if obj_type == "blob":
                yield spec, data
    finally:
        writer.join()
        stderr = proc.stderr.read().decode("utf-8", errors="replace").strip()
        proc.stdout.close()
        proc.stderr.close()
        rc = proc.wait()
        if write_error:
            raise write_error[0]
        if rc != 0:
            raise RuntimeError(f"git cat-file --batch failed (rc={rc}): {stderr}")
