#!/usr/bin/env python3
"""Collect per-repository apparent sizes for node_exporter's textfile collector."""

from __future__ import annotations

import argparse
import fcntl
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

DEFAULT_OUTPUT_DIR = Path("/var/lib/node_exporter/textfile_collector")
DEFAULT_REPOSITORIES_FILE = Path("/etc/mirror-monitor/local-repositories.txt")
DEFAULT_LOCK_DIR = Path("/run/lock")
DEFAULT_THREADS = 2


def metric_label(value: str) -> str:
    return json.dumps(value, ensure_ascii=False)


def atomic_write(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=f".{path.name}.", dir=path.parent)
    try:
        with os.fdopen(descriptor, "w") as output:
            output.write(content)
        os.chmod(temporary, 0o644)
        os.replace(temporary, path)
    except BaseException:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass
        raise


def parse_extra_repos(data_dir: Path, raw_specs: list[str] | None) -> dict[str, Path]:
    extras: dict[str, Path] = {}
    if not raw_specs:
        return extras
    base = data_dir.resolve()
    for spec in raw_specs:
        if "=" not in spec:
            raise ValueError(
                f"invalid --extra-repo spec (expected NAME=PATH): {spec!r}"
            )
        name, raw_path = spec.split("=", 1)
        name = name.strip()
        raw_path = raw_path.strip()
        if not name or "/" in name or name in {".", ".."}:
            raise ValueError(f"invalid --extra-repo name: {name!r}")
        if not raw_path:
            raise ValueError(f"empty path for --extra-repo {name!r}")
        candidate = Path(raw_path)
        if not candidate.is_absolute():
            candidate = base / candidate
        if not candidate.is_dir():
            continue
        extras[name] = candidate
    return extras


def repository_paths(
    data_dir: Path,
    repositories_file: Path,
    extra_repos: list[str] | None = None,
) -> dict[str, Path]:
    allowed = set()
    for raw_line in repositories_file.read_text(encoding="utf-8").splitlines():
        line = raw_line.strip()
        if line and not line.startswith("#"):
            allowed.add(line)
    if not allowed:
        raise RuntimeError(f"no repository names found in {repositories_file}")

    repositories: dict[str, Path] = {}
    with os.scandir(data_dir) as entries:
        for entry in entries:
            try:
                if entry.name in allowed and entry.is_dir(follow_symlinks=True):
                    repositories[entry.name] = Path(entry.path)
            except OSError:
                continue
    for name, path in parse_extra_repos(data_dir, extra_repos).items():
        if name in repositories:
            raise ValueError(f"duplicate repository name in --extra-repo: {name!r}")
        repositories[name] = path
    if not repositories:
        raise RuntimeError(f"no repository directories found under {data_dir}")
    return repositories


def collect_sizes(
    data_dir: Path,
    repositories_file: Path,
    threads: int = DEFAULT_THREADS,
    extra_repos: list[str] | None = None,
) -> dict[str, int]:
    if threads < 1:
        raise ValueError(f"threads must be >= 1, got {threads}")
    repositories = repository_paths(
        data_dir, repositories_file, extra_repos=extra_repos
    )
    sizes: dict[str, int] = {}
    for name, path in sorted(repositories.items()):
        resolved_target = path.resolve(strict=True)
        result = subprocess.run(
            [
                "diskus",
                "--apparent-size",
                "--threads",
                str(threads),
                "--",
                str(resolved_target),
            ],
            check=True,
            capture_output=True,
            text=True,
        )
        raw_size = result.stdout.strip()
        try:
            size = int(raw_size)
        except ValueError as error:
            raise RuntimeError(
                f"unexpected diskus output for {path}: {result.stdout!r}"
            ) from error
        if size < 0:
            raise RuntimeError(f"negative size returned for {path}")
        sizes[name] = size
    return sizes


def size_metrics(
    host: str,
    sizes: dict[str, int],
    timestamp: int,
    duration_seconds: float | None = None,
) -> str:
    host_label = metric_label(host)
    lines = [
        "# HELP mirror_repo_size_bytes Repository apparent size in bytes.",
        "# TYPE mirror_repo_size_bytes gauge",
    ]
    for repo, size in sorted(sizes.items()):
        lines.append(
            f"mirror_repo_size_bytes{{host={host_label},repo={metric_label(repo)}}} {size}"
        )
    lines.extend(
        [
            "# HELP mirror_repo_size_scan_timestamp_seconds Unix timestamp of the latest successful repository size scan.",
            "# TYPE mirror_repo_size_scan_timestamp_seconds gauge",
            f"mirror_repo_size_scan_timestamp_seconds{{host={host_label}}} {timestamp}",
            "# HELP mirror_repo_size_repositories Number of repositories in the latest successful size scan.",
            "# TYPE mirror_repo_size_repositories gauge",
            f"mirror_repo_size_repositories{{host={host_label}}} {len(sizes)}",
        ]
    )
    if duration_seconds is not None:
        lines.extend(
            [
                "# HELP mirror_repo_size_scan_duration_seconds Duration in seconds of the latest successful repository size scan.",
                "# TYPE mirror_repo_size_scan_duration_seconds gauge",
                f"mirror_repo_size_scan_duration_seconds{{host={host_label}}} {duration_seconds:.3f}",
            ]
        )
    return "\n".join(lines) + "\n"


def status_metrics(host: str, success: bool, timestamp: int) -> str:
    host_label = metric_label(host)
    return "\n".join(
        [
            "# HELP mirror_repo_size_collector_success Whether the latest repository size collection attempt succeeded.",
            "# TYPE mirror_repo_size_collector_success gauge",
            f"mirror_repo_size_collector_success{{host={host_label}}} {int(success)}",
            "# HELP mirror_repo_size_collector_timestamp_seconds Unix timestamp of the latest repository size collection attempt.",
            "# TYPE mirror_repo_size_collector_timestamp_seconds gauge",
            f"mirror_repo_size_collector_timestamp_seconds{{host={host_label}}} {timestamp}",
            "",
        ]
    )


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", required=True)
    parser.add_argument("--data-dir", type=Path, required=True)
    parser.add_argument("--output-dir", type=Path, default=DEFAULT_OUTPUT_DIR)
    parser.add_argument(
        "--repositories-file", type=Path, default=DEFAULT_REPOSITORIES_FILE
    )
    parser.add_argument("--lock-dir", type=Path, default=DEFAULT_LOCK_DIR)
    parser.add_argument("--threads", type=int, default=DEFAULT_THREADS)
    parser.add_argument(
        "--extra-repo",
        action="append",
        default=[],
        metavar="NAME=PATH",
        help="Additional repository directory to measure (relative to --data-dir or absolute).",
    )
    args = parser.parse_args(argv)
    if not args.host or "/" in args.host or args.host in {".", ".."}:
        parser.error(f"invalid --host value: {args.host!r}")
    if args.threads < 1:
        parser.error(f"invalid --threads value: {args.threads!r}")
    return args


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    host: str = args.host
    data_dir: Path = args.data_dir
    output_dir: Path = args.output_dir
    timestamp = int(time.time())
    lock_path = args.lock_dir / f"mirror-repo-size-{host}.lock"
    success = False

    lock_path.parent.mkdir(parents=True, exist_ok=True)
    with lock_path.open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        started_at = time.monotonic()
        try:
            sizes = collect_sizes(
                data_dir,
                args.repositories_file,
                threads=args.threads,
                extra_repos=args.extra_repo,
            )
            duration_seconds = time.monotonic() - started_at
            timestamp = int(time.time())
            atomic_write(
                output_dir / "mirror_repo_sizes.prom",
                size_metrics(host, sizes, timestamp, duration_seconds=duration_seconds),
            )
            success = True
        except (OSError, RuntimeError, subprocess.SubprocessError, ValueError) as error:
            timestamp = int(time.time())
            print(f"repository size collection failed: {error}", file=sys.stderr)
        finally:
            atomic_write(
                output_dir / "mirror_repo_size_collector.prom",
                status_metrics(host, success, timestamp),
            )

    return 0 if success else 1


if __name__ == "__main__":
    raise SystemExit(main())
