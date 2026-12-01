"""Thin import adapter around the canonical Rust ``sisyphus_schema`` PyO3 extension."""

from __future__ import annotations

import os
from typing import Any

import sisyphus_schema

ConfigError = sisyphus_schema.ConfigError


def load_config(path: str | os.PathLike[str]) -> dict[str, Any]:
    """Load, validate, and resolve a canonical sisyphus TOML config file."""
    return sisyphus_schema.load_config(os.fspath(path))


def loads_config(text: str) -> dict[str, Any]:
    """Load, validate, and resolve a canonical sisyphus TOML config string."""
    return sisyphus_schema.loads_config(text)


__all__ = ["ConfigError", "load_config", "loads_config"]
