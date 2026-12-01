#!/usr/bin/env python3
"""Validate a BanDream MaxMind DB file before atomic installation.

Traverses every reachable search-tree node directly instead of using
``Reader.__iter__`` (which mis-converts IPv4-compatible IPv6 prefixes such as
``::/64`` to negative prefix lengths), verifies search-tree acyclicity and
depth bounds, validates the BanDream metadata and ``reasons_str`` schema, and
performs IPv4/IPv6 smoke lookups.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from collections.abc import Iterator
from typing import Any

from maxminddb.reader import Reader

REASON_RE = re.compile(r"mirrorz\.[A-Za-z0-9][A-Za-z0-9_.-]*")


def iter_reachable_records(reader: Reader, metadata: Any) -> Iterator[Any]:
    """Yield every distinct data record reachable from node 0 of the search tree."""
    stack: list[tuple[int, int, bool]] = [(0, 0, False)]
    visited: set[int] = set()
    active: set[int] = set()
    seen_pointers: set[int] = set()
    bits = 128 if metadata.ip_version == 6 else 32

    while stack:
        node, depth, leaving = stack.pop()
        if leaving:
            active.remove(node)
            continue
        if node == metadata.node_count:
            continue
        if node > metadata.node_count:
            if node not in seen_pointers:
                seen_pointers.add(node)
                yield reader._resolve_data_pointer(node)
            continue
        if node in active or depth >= bits:
            raise ValueError("invalid BanDream search tree")
        if node in visited:
            continue
        visited.add(node)
        active.add(node)
        stack.append((node, depth, True))
        stack.append((reader._read_node(node, 1), depth + 1, False))
        stack.append((reader._read_node(node, 0), depth + 1, False))


def validate_mmdb(path: str) -> dict[str, int]:
    """Validate the BanDream MMDB at ``path`` and return summary statistics."""
    with Reader(path) as reader:
        metadata = reader.metadata()
        if metadata.database_type != "BanDream" or metadata.ip_version not in (4, 6):
            raise ValueError("expected IPv4/IPv6 BanDream database")

        count = 0
        for record in iter_reachable_records(reader, metadata):
            if (
                not isinstance(record, dict)
                or not isinstance(record.get("reasons_str"), str)
                or not record["reasons_str"]
            ):
                raise ValueError("invalid BanDream reasons_str")
            if any(
                REASON_RE.fullmatch(reason) is None
                for reason in record["reasons_str"].split(":")
            ):
                raise ValueError("invalid central reason identifiers")
            count += 1

        reader.get("198.51.100.10")
        if metadata.ip_version == 6:
            reader.get("2001:4860::1")

        return {
            "records": count,
            "ip_version": int(metadata.ip_version),
            "build_epoch": int(metadata.build_epoch),
        }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Validate a BanDream MaxMind DB file.")
    parser.add_argument("path", help="Path to the candidate BanDream .mmdb file")
    parser.add_argument(
        "--format",
        choices=("text", "json", "fields"),
        default="text",
        help="Output format (default: text)",
    )
    args = parser.parse_args(argv)

    summary = validate_mmdb(args.path)
    if args.format == "json":
        print(json.dumps(summary, sort_keys=True))
    elif args.format == "fields":
        print(f"{summary['records']} {summary['build_epoch']} {summary['ip_version']}")
    else:
        print(f"valid BanDream database: {summary['records']} distinct records")
    return 0


if __name__ == "__main__":
    sys.exit(main())
