"""Testable OSTree upstream ref selection logic."""

from __future__ import annotations

import pathlib
import re
import sys
from collections.abc import Iterable

from mirror_workers.config import is_truthy

RELEASE_RE = re.compile(r"^fedora/([0-9]+)/([^/]+)/.+$")
RAWHIDE_RE = re.compile(r"^fedora/rawhide/([^/]+)/.+$")
COREOS_RE = re.compile(r"^fedora/([^/]+)/coreos/.+$")


def select_ostree_refs(
    raw_lines: Iterable[str],
    *,
    keep_releases: int = 3,
    arches: Iterable[str] = ("x86_64", "aarch64"),
    include_rawhide: bool = True,
    include_coreos: bool = True,
) -> tuple[list[str], list[int]]:
    """Filter upstream Fedora/CoreOS OSTree refs and return ``(selected_refs, kept_releases)``."""
    arch_set = set(arches)
    raw_refs: list[str] = []
    for line in raw_lines:
        stripped = line.strip()
        if not stripped:
            continue
        stripped = stripped.removeprefix("origin:")
        raw_refs.append(stripped)

    numeric_releases = sorted(
        {
            int(m.group(1))
            for ref in raw_refs
            if (m := RELEASE_RE.match(ref)) and m.group(2) in arch_set
        },
        reverse=True,
    )
    kept_releases = numeric_releases[:keep_releases] if keep_releases > 0 else []
    kept_set = set(kept_releases)

    selected: list[str] = []
    for ref in raw_refs:
        if (
            (
                (m := RELEASE_RE.match(ref))
                and int(m.group(1)) in kept_set
                and m.group(2) in arch_set
            )
            or include_rawhide
            and (m := RAWHIDE_RE.match(ref))
            and m.group(1) in arch_set
            or include_coreos
            and (m := COREOS_RE.match(ref))
            and m.group(1) in arch_set
        ):
            selected.append(ref)

    return sorted(set(selected)), kept_releases


def main(argv: list[str] | None = None) -> int:
    args = sys.argv[1:] if argv is None else argv
    if len(args) != 6:
        sys.stderr.write(
            "usage: python3 -m mirror_workers.ostree <all_refs> <target_refs> "
            "<keep_releases> <arches> <include_rawhide> <include_coreos>\n"
        )
        return 2

    all_refs_path, target_refs_path, keep_raw, arches_raw, rawhide_raw, coreos_raw = (
        args
    )
    keep_releases = int(keep_raw)
    arches = arches_raw.split()
    include_rawhide = is_truthy(rawhide_raw)
    include_coreos = is_truthy(coreos_raw)

    raw_lines = pathlib.Path(all_refs_path).read_text(encoding="utf-8").splitlines()
    selected, kept_releases = select_ostree_refs(
        raw_lines,
        keep_releases=keep_releases,
        arches=arches,
        include_rawhide=include_rawhide,
        include_coreos=include_coreos,
    )
    if not selected:
        sys.stderr.write(
            f"ERROR: 0 refs matched from {len(raw_lines)} upstream refs "
            f"(keep_releases={keep_releases}, arches={sorted(arches)})\n"
        )
        return 1

    pathlib.Path(target_refs_path).write_text(
        "\n".join(selected) + "\n", encoding="utf-8"
    )
    kept_str = ", ".join(str(r) for r in kept_releases)
    print(
        f"Selected {len(selected)} of {len(raw_lines)} upstream refs "
        f"(releases=[{kept_str}], rawhide={include_rawhide}, coreos={include_coreos}, arches={sorted(arches)})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
