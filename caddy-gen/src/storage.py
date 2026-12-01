"""Storage path validation and local repository manifest helpers."""

from __future__ import annotations

import posixpath
from typing import Any

STORAGE_PATH_KEYS = ("path", "mirror_path", "apt_mirror_path", "tmp_path")
LOCAL_SERVE_MODES = frozenset({"default", "git", "ignore"})


def _norm_posix(path: str) -> str:
    normalized = posixpath.normpath(path)
    if normalized.startswith("//"):
        normalized = "/" + normalized.lstrip("/")
    return normalized


def normalize_dir(path: str) -> str:
    """Return a normalized non-root POSIX directory path."""
    if not isinstance(path, str) or not path.startswith("/"):
        raise ValueError(f"storage directory must be an absolute path: {path!r}")
    normalized = _norm_posix(path)
    if normalized == "/":
        raise ValueError(f"storage directory must not be '/': {path!r}")
    return normalized


def is_under_dir(path: str, base_dir: str) -> bool:
    """Return True iff `path` is normalized equal to or beneath `base_dir`."""
    base = normalize_dir(base_dir)
    if not isinstance(path, str) or not path.startswith("/"):
        return False
    normalized = _norm_posix(path)
    return normalized == base or normalized.startswith(f"{base}/")


def _repo_serve_mode(repo: dict[str, Any]) -> str:
    serve = repo.get("serve")
    if isinstance(serve, dict):
        return serve.get("mode", "default")
    return "default"


def _repo_unified(repo: dict[str, Any]) -> str:
    serve = repo.get("serve")
    if isinstance(serve, dict):
        return serve.get("unified") or ""
    return ""


def _repo_serve_path(repo: dict[str, Any]) -> Any:
    serve = repo.get("serve")
    if isinstance(serve, dict):
        path = serve.get("path")
        if path is not None:
            return path
    sync = repo.get("sync")
    if isinstance(sync, dict):
        return sync.get("path")
    return None


def validate_config_storage_paths(
    site: str, config: dict[str, Any], storage_container_dir: str
) -> None:
    """Assert every declared and resolved storage path in config lives under `storage_container_dir`."""
    base = normalize_dir(storage_container_dir)
    errors: list[str] = []

    # Resolved TOML declared storage paths (includes unused defaults and presets).
    declared_storage_paths = config.get("declared_storage_paths")
    if isinstance(declared_storage_paths, list):
        for entry in declared_storage_paths:
            if not isinstance(entry, dict):
                continue
            field = entry.get("field", "<unknown>")
            value = entry.get("path")
            if not is_under_dir(value, base):
                errors.append(f"{field}={value!r}")

    for repo in config.get("repos", []):
        if not isinstance(repo, dict):
            continue
        repo_name = repo.get("name", "<unnamed>")
        sync = repo.get("sync")
        serve = repo.get("serve")
        if isinstance(sync, dict):
            sync_path = sync.get("path")
            if sync_path is not None and not is_under_dir(sync_path, base):
                errors.append(f"repo {repo_name} sync.path={sync_path!r}")
            env = sync.get("env")
            if isinstance(env, dict):
                for key in STORAGE_PATH_KEYS:
                    if key in env:
                        value = env[key]
                        if value is not None and not is_under_dir(value, base):
                            errors.append(f"repo {repo_name} sync.env.{key}={value!r}")
        if isinstance(serve, dict):
            serve_path = serve.get("path")
            if serve_path is not None and not is_under_dir(serve_path, base):
                errors.append(f"repo {repo_name} serve.path={serve_path!r}")

    if errors:
        joined = ", ".join(errors)
        raise ValueError(f"site {site!r} has storage paths outside {base!r}: {joined}")


def local_repository_dirs(
    repos: list[dict[str, Any]], storage_container_dir: str | None = None
) -> list[str]:
    """Return sorted unique top-level directory names for locally stored repositories."""
    base = (
        normalize_dir(storage_container_dir)
        if storage_container_dir is not None
        else None
    )
    dirs: set[str] = set()
    for repo in repos:
        if _repo_unified(repo) == "disable":
            continue
        serve_mode = _repo_serve_mode(repo)
        serve = repo.get("serve")
        explicit_serve_path = serve.get("path") if isinstance(serve, dict) else None
        if serve_mode not in LOCAL_SERVE_MODES and not (
            serve_mode == "mirror_intel"
            and isinstance(explicit_serve_path, str)
            and explicit_serve_path
        ):
            continue
        path = _repo_serve_path(repo)
        if not isinstance(path, str) or not path:
            continue

        if base is not None:
            if not path.startswith("/"):
                raise ValueError(
                    f"repo {repo.get('name', '<unnamed>')!r} path must be absolute: {path!r}"
                )
            norm_path = _norm_posix(path)
            if not norm_path.startswith(f"{base}/"):
                raise ValueError(
                    f"repo {repo.get('name', '<unnamed>')!r} path {path!r} must be directly under {base!r}"
                )
            top_dir = norm_path[len(base) + 1 :].split("/", 1)[0]
        else:
            top_dir = repo["name"].split("/", 1)[0]

        if top_dir:
            dirs.add(top_dir)
    return sorted(dirs)
