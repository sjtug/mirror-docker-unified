"""Sync fzakaria/omniflake and build deterministic patched release tarballs."""

from __future__ import annotations

import argparse
import gzip
import hashlib
import io
import json
import os
import re
import sys
import tarfile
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
    run_git,
    stream_git_batch,
    sync_bare_repo,
)
from mirror_workers.publish import write_file_atomic

DEFAULT_SOURCE = "https://github.com/fzakaria/omniflake.git"
DEFAULT_STATE_DIR = "/srv/mirror/.mirror-clone-buffer/omniflake"
DEFAULT_MIRROR_BASE_URL = "https://mirror.sjtu.edu.cn/omniflake/tarballs"
DEFAULT_GIT_MIRROR_BASE_URL = "https://mirror.sjtu.edu.cn/git/nix-flakes"
DEFAULT_TIMEOUT = 600
DEFAULT_RETAIN_RELEASES = 90

WORKER_ROOT = Path(__file__).resolve().parents[2]
DEFAULT_MIRROR_NIX = WORKER_ROOT / "share" / "omniflake" / "omniflake-mirror.nix"
DEFAULT_WHITELIST = WORKER_ROOT / "share" / "omniflake" / "omniflake-whitelist.txt"

REPO_RE = re.compile(r"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$")
LOAD_NIX_ANCHOR = "  inherit (builtins)\n    fetchTree\n"
LOAD_NIX_REPLACEMENT = (
    "  fetchTree = (import ./sjtug-mirror.nix).fetchTree;\n\n  inherit (builtins)\n"
)

FOUNDATION_GIT_REPOS: dict[str, str] = {
    "edolstra/flake-compat": "edolstra/flake-compat.git",
    "hercules-ci/flake-parts": "hercules-ci/flake-parts.git",
    "nix-community/nixpkgs.lib": "nix-community/nixpkgs.lib.git",
    "nix-systems/default": "nix-systems/default.git",
    "numtide/flake-utils": "numtide/flake-utils.git",
}

FLAKE_NIX_INPUT_URLS: tuple[tuple[str, str], ...] = (
    ('"github:numtide/flake-utils"', "numtide/flake-utils.git"),
    ('"github:nix-systems/default"', "nix-systems/default.git"),
    ('"github:hercules-ci/flake-parts"', "hercules-ci/flake-parts.git"),
    ('"github:edolstra/flake-compat"', "edolstra/flake-compat.git"),
)


def normalize_whitelist(raw_text: str, *, strict_duplicates: bool = False) -> list[str]:
    """Strip comments/blank lines, validate owner/repo syntax, dedup & sort."""
    seen: set[str] = set()
    entries: list[str] = []
    for lineno, raw_line in enumerate(raw_text.splitlines(), start=1):
        cleaned = raw_line.split("#", 1)[0].strip().rstrip("/")
        if not cleaned:
            continue
        if not REPO_RE.match(cleaned):
            raise ValueError(f"invalid whitelist entry at line {lineno}: {raw_line!r}")
        owner, repo = cleaned.split("/", 1)
        if owner in (".", "..") or repo in (".", ".."):
            raise ValueError(
                f"invalid whitelist path segment at line {lineno}: {raw_line!r}"
            )
        key = cleaned.lower()
        if key in seen:
            if strict_duplicates:
                raise ValueError(
                    f"duplicate whitelist entry at line {lineno}: {cleaned!r}"
                )
            continue
        seen.add(key)
        entries.append(cleaned)
    entries.sort(key=lambda s: s.encode("utf-8"))
    return entries


def render_all_txt(entries: Iterable[str]) -> bytes:
    lines = list(entries)
    if not lines:
        return b""
    return ("\n".join(lines) + "\n").encode("utf-8")


def render_mirror_nix(template_text: str, mirror_base_url: str) -> bytes:
    if "@MIRROR_BASE_URL@" not in template_text:
        raise ValueError(
            "omniflake-mirror.nix template missing @MIRROR_BASE_URL@ placeholder"
        )
    return template_text.replace(
        "@MIRROR_BASE_URL@", mirror_base_url.rstrip("/")
    ).encode("utf-8")


def patch_load_nix(original: bytes) -> bytes:
    text = original.decode("utf-8")
    count = text.count(LOAD_NIX_ANCHOR)
    if count != 1:
        raise RuntimeError(
            f"expected exactly 1 occurrence of fetchTree anchor in lib/load.nix, found {count}"
        )
    return text.replace(LOAD_NIX_ANCHOR, LOAD_NIX_REPLACEMENT, 1).encode("utf-8")


def patch_flake_nix(original: bytes, git_mirror_base_url: str) -> bytes:
    text = original.decode("utf-8")
    base = git_mirror_base_url.rstrip("/")
    for old_literal, git_repo in FLAKE_NIX_INPUT_URLS:
        count = text.count(old_literal)
        if count != 1:
            raise RuntimeError(
                f"expected exactly 1 occurrence of {old_literal} in flake.nix, found {count}"
            )
        text = text.replace(old_literal, f'"git+{base}/{git_repo}"', 1)
    return text.encode("utf-8")


def patch_flake_lock(original: bytes, git_mirror_base_url: str) -> bytes:
    data = json.loads(original.decode("utf-8"))
    nodes = data.get("nodes")
    root_key = data.get("root", "root")
    if not isinstance(nodes, dict) or root_key not in nodes:
        raise RuntimeError("unexpected flake.lock structure")

    base = git_mirror_base_url.rstrip("/")
    root_inputs = nodes[root_key].get("inputs") or {}
    direct_node_keys = {
        target for target in root_inputs.values() if isinstance(target, str)
    }

    for node_key, node in nodes.items():
        if not isinstance(node, dict):
            continue
        locked = node.get("locked")
        if not isinstance(locked, dict) or locked.get("type") != "github":
            continue
        owner = locked.get("owner")
        repo = locked.get("repo")
        if not isinstance(owner, str) or not isinstance(repo, str):
            continue
        git_repo = FOUNDATION_GIT_REPOS.get(f"{owner}/{repo}".lower())
        if git_repo is None:
            continue

        git_url = f"{base}/{git_repo}"
        new_locked: dict[str, object] = {
            "lastModified": locked["lastModified"],
            "narHash": locked["narHash"],
            "rev": locked["rev"],
            "type": "git",
            "url": git_url,
        }
        if "dir" in locked:
            new_locked["dir"] = locked["dir"]
        node["locked"] = new_locked

        if node_key in direct_node_keys:
            node["original"] = {"type": "git", "url": git_url}

    return (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")


def _list_tree_blobs(git_dir: Path, head_sha: str) -> list[tuple[str, str, str]]:
    raw = run_git(git_dir, ["ls-tree", "-r", "-z", head_sha])
    entries: list[tuple[str, str, str]] = []
    for record in raw.split(b"\x00"):
        if not record:
            continue
        meta_b, path_b = record.split(b"\t", 1)
        parts = meta_b.decode("ascii").split()
        if len(parts) < 3 or parts[1] != "blob":
            continue
        entries.append((parts[0], parts[2], path_b.decode("utf-8")))
    return entries


def _stream_git_objects(
    git_dir: Path,
    entries: list[tuple[str, str, str]],
) -> Iterator[tuple[str, str, bytes]]:
    specs = [obj_sha for _, obj_sha, _ in entries]
    for (mode_str, _, rel_path), (_, data) in zip(
        entries, stream_git_batch(git_dir, specs, allow_missing=False), strict=True
    ):
        yield mode_str, rel_path, data


def _build_deterministic_tarball(
    *,
    git_dir: Path,
    head_sha: str,
    commit_ts: int,
    all_txt_bytes: bytes,
    mirror_nix_bytes: bytes,
    git_mirror_base_url: str,
    dest_path: Path,
) -> None:
    tree_entries = _list_tree_blobs(git_dir, head_sha)
    files: dict[str, tuple[str, bytes]] = {}
    for mode_str, rel_path, content in _stream_git_objects(git_dir, tree_entries):
        if rel_path == "lib/load.nix":
            content = patch_load_nix(content)
        elif rel_path == "flake.nix":
            content = patch_flake_nix(content, git_mirror_base_url)
        elif rel_path == "flake.lock":
            content = patch_flake_lock(content, git_mirror_base_url)
        files[rel_path] = (mode_str, content)

    for required in ("lib/load.nix", "flake.nix", "flake.lock"):
        if required not in files:
            raise RuntimeError(f"upstream omniflake repository is missing {required}")

    files["ALL.txt"] = ("100644", all_txt_bytes)
    files["lib/sjtug-mirror.nix"] = ("100644", mirror_nix_bytes)

    prefix = f"omniflake-{head_sha}"
    sorted_paths = sorted(files.keys(), key=lambda s: s.encode("utf-8"))

    dest_path.parent.mkdir(parents=True, exist_ok=True)
    tmp = dest_path.parent / f".{dest_path.name}.tmp.{os.getpid()}"
    try:
        with (
            open(tmp, "wb") as raw_fp,
            gzip.GzipFile(filename="", mode="wb", fileobj=raw_fp, mtime=0) as gz,
            tarfile.open(fileobj=gz, mode="w", format=tarfile.PAX_FORMAT) as tf,
        ):
            for rel_path in sorted_paths:
                mode_str, data = files[rel_path]
                ti = tarfile.TarInfo(name=f"{prefix}/{rel_path}")
                ti.uid = 0
                ti.gid = 0
                ti.uname = ""
                ti.gname = ""
                ti.mtime = commit_ts
                if mode_str == "120000":
                    ti.type = tarfile.SYMTYPE
                    ti.linkname = data.decode("utf-8")
                    ti.mode = 0o777
                    ti.size = 0
                    tf.addfile(ti)
                else:
                    ti.type = tarfile.REGTYPE
                    ti.mode = 0o755 if mode_str == "100755" else 0o644
                    ti.size = len(data)
                    tf.addfile(ti, io.BytesIO(data))
        os.chmod(tmp, 0o644)
        os.replace(tmp, dest_path)
    except BaseException:
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass
        raise


def _prune_old_releases(
    releases_dir: Path,
    keep_filename: str,
    retain: int,
) -> int:
    if retain <= 0 or not releases_dir.is_dir():
        return 0
    candidates = [
        p
        for p in releases_dir.iterdir()
        if p.is_file()
        and p.name.startswith("omniflake-")
        and p.name.endswith(".tar.gz")
    ]
    candidates.sort(key=lambda p: (p.stat().st_mtime, p.name), reverse=True)
    removed = 0
    kept = 0
    for p in candidates:
        if p.name == keep_filename or kept < retain:
            kept += 1
            continue
        try:
            p.unlink()
            removed += 1
        except FileNotFoundError:
            pass
    return removed


def sync_omniflake(
    *,
    source_url: str,
    output_dir: Path,
    state_dir: Path,
    whitelist_path: Path,
    mirror_nix_path: Path = DEFAULT_MIRROR_NIX,
    mirror_base_url: str = DEFAULT_MIRROR_BASE_URL,
    git_mirror_base_url: str = DEFAULT_GIT_MIRROR_BASE_URL,
    retain_releases: int = DEFAULT_RETAIN_RELEASES,
    env: dict[str, str] | None = None,
    timeout: int = DEFAULT_TIMEOUT,
) -> dict[str, object]:
    """Sync upstream omniflake and publish deterministic tarball + ALL.txt."""
    run_env = apply_http_proxy_env(dict(os.environ if env is None else env))
    state_dir.mkdir(parents=True, exist_ok=True)
    output_dir.mkdir(parents=True, exist_ok=True)
    releases_dir = output_dir / "releases"
    releases_dir.mkdir(parents=True, exist_ok=True)

    entries = normalize_whitelist(whitelist_path.read_text(encoding="utf-8"))
    all_txt_bytes = render_all_txt(entries)
    mirror_nix_bytes = render_mirror_nix(
        mirror_nix_path.read_text(encoding="utf-8"),
        mirror_base_url,
    )
    git_mirror_fingerprint = json.dumps(
        {
            "git_mirror_base_url": git_mirror_base_url.rstrip("/"),
            "foundation_git_repos": FOUNDATION_GIT_REPOS,
        },
        sort_keys=True,
    ).encode("utf-8")
    patch_hash = hashlib.sha256(
        mirror_nix_bytes + b"\x00" + all_txt_bytes + b"\x00" + git_mirror_fingerprint
    ).hexdigest()[:8]

    with file_lock(state_dir / "omniflake.lock"):
        git_dir = state_dir / "repo.git"
        head_sha, commit_ts = sync_bare_repo(
            git_dir, source_url, branch="main", env=run_env, timeout=timeout
        )

        release_name = f"omniflake-{head_sha[:12]}-{patch_hash}.tar.gz"
        release_path = releases_dir / release_name
        latest_txt_path = output_dir / "latest.txt"
        latest_path = output_dir / "latest.json"
        all_txt_path = output_dir / "ALL.txt"

        all_updated = write_file_atomic(all_txt_path, all_txt_bytes)

        built = False
        if not release_path.is_file():
            _build_deterministic_tarball(
                git_dir=git_dir,
                head_sha=head_sha,
                commit_ts=commit_ts,
                all_txt_bytes=all_txt_bytes,
                mirror_nix_bytes=mirror_nix_bytes,
                git_mirror_base_url=git_mirror_base_url,
                dest_path=release_path,
            )
            built = True

        write_file_atomic(latest_txt_path, f"{release_name}\n".encode())

        latest_payload = (
            json.dumps(
                {
                    "filename": release_name,
                    "rev": head_sha,
                    "commit_timestamp": commit_ts,
                    "patch_hash": patch_hash,
                    "whitelist_count": len(entries),
                    "updated_at": int(time.time()),
                },
                indent=2,
            )
            + "\n"
        ).encode("utf-8")

        need_latest_update = True
        if latest_path.is_file():
            try:
                cur = json.loads(latest_path.read_text(encoding="utf-8"))
                if (
                    cur.get("filename") == release_name
                    and cur.get("rev") == head_sha
                    and cur.get("patch_hash") == patch_hash
                ):
                    need_latest_update = False
            except (json.JSONDecodeError, OSError):
                pass
        if need_latest_update:
            write_file_atomic(latest_path, latest_payload)

        pruned = _prune_old_releases(releases_dir, release_name, retain_releases)
        return {
            "mode": "built" if built else "noop",
            "rev": head_sha,
            "patch_hash": patch_hash,
            "release": release_name,
            "whitelist_count": len(entries),
            "all_updated": all_updated,
            "pruned": pruned,
        }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Sync omniflake deterministic tarball mirror"
    )
    parser.add_argument(
        "--whitelist",
        default=get_env("whitelist_file") or os.fspath(DEFAULT_WHITELIST),
        help="Path to owner/repo whitelist file",
    )
    parser.add_argument(
        "--mirror-nix",
        default=get_env("mirror_nix") or os.fspath(DEFAULT_MIRROR_NIX),
        help="Path to omniflake-mirror.nix template",
    )
    parser.add_argument(
        "--mirror-base-url",
        default=get_env("mirror_base_url", DEFAULT_MIRROR_BASE_URL),
        help="Base URL for mirrored tarballs",
    )
    parser.add_argument(
        "--git-mirror-base-url",
        default=get_env("git_mirror_base_url", DEFAULT_GIT_MIRROR_BASE_URL),
        help="Base URL for mirrored foundation git repos",
    )
    parser.add_argument(
        "--retain-releases",
        type=int,
        default=int(get_env("retain_releases") or DEFAULT_RETAIN_RELEASES),
        help="Number of immutable release tarballs to retain",
    )
    args = parser.parse_args(argv)

    output_dir_str = get_env("path")
    if not output_dir_str:
        print("omniflake: SISYPHUS_path is required", file=sys.stderr)
        return 2

    source_url = get_env("source", DEFAULT_SOURCE)
    state_dir = Path(get_env("state_dir", DEFAULT_STATE_DIR))
    timeout = parse_timeout_seconds(get_env("git_timeout"), DEFAULT_TIMEOUT)

    stats = sync_omniflake(
        source_url=source_url,
        output_dir=Path(output_dir_str),
        state_dir=state_dir,
        whitelist_path=Path(args.whitelist),
        mirror_nix_path=Path(args.mirror_nix),
        mirror_base_url=args.mirror_base_url,
        git_mirror_base_url=args.git_mirror_base_url,
        retain_releases=args.retain_releases,
        timeout=timeout,
    )
    print(
        f"[omniflake] mode={stats['mode']} rev={stats['rev']} "
        f"release={stats['release']} whitelist={stats['whitelist_count']} "
        f"all_updated={stats['all_updated']} pruned={stats['pruned']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
