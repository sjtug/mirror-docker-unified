"""Shared SISYPHUS_* environment and proxy configuration helpers."""

from __future__ import annotations

import os
from collections.abc import Mapping

DEFAULT_PROXY = "http://mihomo:8080"


def is_truthy(raw: str | None) -> bool:
    if not raw:
        return False
    return raw.strip().lower() in ("1", "true", "yes", "on")


def get_env(
    key: str,
    default: str = "",
    *,
    env: Mapping[str, str] | None = None,
) -> str:
    source = os.environ if env is None else env
    val = source.get(f"SISYPHUS_{key}", "").strip()
    return val if val else default


def require_env(key: str, *, env: Mapping[str, str] | None = None) -> str:
    val = get_env(key, env=env)
    if not val:
        raise ValueError(f"SISYPHUS_{key} is required")
    return val


def parse_timeout_seconds(raw: str | None, default: int = 600) -> int:
    text = (raw or "").strip()
    if not text:
        return default
    if text.isdigit():
        return int(text)
    return default


def apply_http_proxy_env(env: dict[str, str]) -> dict[str, str]:
    """Return ``env`` with HTTP(S) proxy variables populated when ``SISYPHUS_use_proxy`` is truthy."""
    if is_truthy(env.get("SISYPHUS_use_proxy")):
        proxy = env.get("MIRROR_HTTP_PROXY", "").strip() or DEFAULT_PROXY
        for key in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY"):
            env.setdefault(key, proxy)
        no_proxy = (
            env.get("NO_PROXY") or env.get("no_proxy") or "localhost,127.0.0.1,::1"
        )
        env["NO_PROXY"] = no_proxy
        env["no_proxy"] = no_proxy
    return env
