"""Sync rust-lang/crates.io-index into a Cargo sparse-index directory."""

from __future__ import annotations

import json
import os
import sys
import time
from collections.abc import Iterable, Iterator
from pathlib import Path

from mirror_workers.config import (
    apply_http_proxy_env,
    get_env,
    parse_timeout_seconds,
)
from mirror_workers.git import (
    file_lock,
    git_is_ancestor,
    run_git,
    stream_git_batch,
    sync_bare_repo,
)
from mirror_workers.publish import prune_empty_parents, write_file_atomic

STATE_VERSION = 1
DEFAULT_SOURCE = "https://github.com/rust-lang/crates.io-index.git"
DEFAULT_STATE_DIR = "/srv/mirror/.mirror-clone-buffer/crates.io"
DEFAULT_DL_URL = (
    "https://mirror.sjtu.edu.cn/crates.io/crates/{crate}/{crate}-{version}.crate"
)
DEFAULT_API_URL = "https://crates.io"
DEFAULT_TIMEOUT = 600


def is_index_rel_path(rel_path: str) -> bool:
    """Return True if ``rel_path`` is a crate index file to materialize."""
    if not rel_path or rel_path == "config.json" or rel_path.startswith("/"):
        return False
    for part in rel_path.split("/"):
        if not part or part in (".", "..") or part.startswith("."):
            return False
    return True


def _stream_git_blobs(
    git_dir: Path,
    head_sha: str,
    rel_paths: Iterable[str],
) -> Iterator[tuple[str, bytes]]:
    prefix = f"{head_sha}:"
    specs = [f"{prefix}{rel_path}" for rel_path in rel_paths]
    for spec, data in stream_git_batch(git_dir, specs, allow_missing=True):
        yield spec[len(prefix) :], data


def _parse_diff_name_status_z(raw: bytes) -> tuple[list[str], list[str]]:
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
    raw = run_git(git_dir, ["ls-tree", "-r", "-z", "--name-only", head_sha])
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
    write_file_atomic(state_file, payload)


def _render_config_json(dl_url: str, api_url: str) -> bytes:
    return (json.dumps({"dl": dl_url, "api": api_url}, indent=2) + "\n").encode("utf-8")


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
    run_env = apply_http_proxy_env(dict(os.environ if env is None else env))
    state_dir.mkdir(parents=True, exist_ok=True)
    output_dir.mkdir(parents=True, exist_ok=True)

    with file_lock(state_dir / "index.lock"):
        git_dir = state_dir / "index.git"
        state_file = state_dir / "index-state.json"
        config_path = output_dir / "config.json"

        head_sha, _ = sync_bare_repo(
            git_dir,
            source_url,
            branch="master",
            env=run_env,
            timeout=timeout,
        )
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
            and git_is_ancestor(git_dir, prev_commit, head_sha)
        ):
            mode = "incremental"
            diff_raw = run_git(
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
                if write_file_atomic(output_dir / rel_path, content):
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
                prune_empty_parents(target.parent, output_dir)
        else:
            mode = "full"
            tracked_paths = _list_tree_paths(git_dir, head_sha)
            tracked_set = set(tracked_paths)

            for root, _dirs, files in os.walk(output_dir, topdown=False):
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
                if write_file_atomic(output_dir / rel_path, content):
                    written += 1
                else:
                    unchanged += 1

        config_bytes = _render_config_json(dl_url, api_url)
        config_updated = write_file_atomic(config_path, config_bytes)
        _save_state(state_file, head_sha, int(time.time()))

        return {
            "mode": mode,
            "head": head_sha,
            "written": written,
            "unchanged": unchanged,
            "deleted": deleted,
            "config_updated": config_updated,
        }


def main() -> int:
    output_dir_str = get_env("path")
    if not output_dir_str:
        print("crates-io-index: SISYPHUS_path is required", file=sys.stderr)
        return 2

    source_url = get_env("source", DEFAULT_SOURCE)
    state_dir = Path(get_env("state_dir", DEFAULT_STATE_DIR))
    dl_url = get_env("dl_url", DEFAULT_DL_URL)
    api_url = get_env("api_url", DEFAULT_API_URL)
    timeout = parse_timeout_seconds(get_env("git_timeout"), DEFAULT_TIMEOUT)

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
