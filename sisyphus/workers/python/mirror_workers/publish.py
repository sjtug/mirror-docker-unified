"""Shared atomic publication and filesystem helpers."""

from __future__ import annotations

import os
from pathlib import Path


def write_file_atomic(target: Path, content: bytes, *, mode: int = 0o644) -> bool:
    """Atomically write ``content`` to ``target`` only if missing or changed.

    Returns ``True`` if the file was written/replaced, ``False`` if unchanged.
    """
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
        os.chmod(tmp, mode)
        os.replace(tmp, target)
    except BaseException:
        try:
            tmp.unlink()
        except FileNotFoundError:
            pass
        raise
    return True


def prune_empty_parents(start: Path, stop: Path) -> None:
    """Remove empty directories walking upward from ``start`` until ``stop``."""
    cur = start
    while cur != stop and stop in cur.parents:
        try:
            cur.rmdir()
        except OSError:
            break
        cur = cur.parent
