"""Thin import adapter around the canonical Rust ``sisyphus_schema`` PyO3 extension."""

from __future__ import annotations

import os
from collections.abc import Sequence
from typing import Any

import sisyphus_schema

ConfigError = sisyphus_schema.ConfigError


def load_config(path: str | os.PathLike[str]) -> dict[str, Any]:
    """Load, validate, and resolve a canonical sisyphus KDL config file."""
    return sisyphus_schema.load_config(os.fspath(path))


def load_configs(paths: Sequence[str | os.PathLike[str]]) -> dict[str, Any]:
    """Load, merge, validate, and resolve ordered sisyphus KDL config files."""
    return sisyphus_schema.load_configs([os.fspath(p) for p in paths])


def loads_config(text: str) -> dict[str, Any]:
    """Load, validate, and resolve a canonical sisyphus KDL config string."""
    return sisyphus_schema.loads_config(text)


__all__ = ["ConfigError", "load_config", "load_configs", "loads_config"]
