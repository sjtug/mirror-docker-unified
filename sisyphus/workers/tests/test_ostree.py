"""Unit tests for mirror_workers.ostree ref selection."""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "python"))

from mirror_workers.ostree import select_ostree_refs


def test_selects_latest_releases_arches_and_toggles() -> None:
    refs = [
        "origin:fedora/43/x86_64/silverblue",
        "origin:fedora/42/x86_64/silverblue",
        "origin:fedora/42/aarch64/kinoite",
        "origin:fedora/41/x86_64/silverblue",
        "origin:fedora/40/x86_64/silverblue",
        "origin:fedora/43/s390x/silverblue",
        "origin:fedora/rawhide/x86_64/silverblue",
        "origin:fedora/x86_64/coreos/stable",
    ]
    selected, kept = select_ostree_refs(
        refs,
        keep_releases=2,
        arches=["x86_64", "aarch64"],
        include_rawhide=True,
        include_coreos=True,
    )
    assert kept == [43, 42]
    assert selected == [
        "fedora/42/aarch64/kinoite",
        "fedora/42/x86_64/silverblue",
        "fedora/43/x86_64/silverblue",
        "fedora/rawhide/x86_64/silverblue",
        "fedora/x86_64/coreos/stable",
    ]

    # Explicit false toggles exclude rawhide/coreos.
    selected_no_extra, _ = select_ostree_refs(
        refs,
        keep_releases=1,
        arches=["x86_64"],
        include_rawhide=False,
        include_coreos=False,
    )
    assert selected_no_extra == ["fedora/43/x86_64/silverblue"]
