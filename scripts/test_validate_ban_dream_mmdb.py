#!/usr/bin/env python3
"""Unit tests for validate-ban-dream-mmdb.py using synthetic MMDB fixtures."""

from __future__ import annotations

import importlib.util
import io
import json
import struct
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from typing import Any

METADATA_MARKER = b"\xab\xcd\xefMaxMind.com"


def _load_validator_module():
    script_path = Path(__file__).resolve().with_name("validate-ban-dream-mmdb.py")
    spec = importlib.util.spec_from_file_location(
        "validate_ban_dream_mmdb", script_path
    )
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _encode_ctrl_and_size(type_num: int, size: int) -> bytes:
    if size >= 29:
        if size < 285:
            size_bits = 29
            extra = bytes([size - 29])
        else:
            raise ValueError("test encoder only supports sizes < 285")
    else:
        size_bits = size
        extra = b""

    if type_num <= 7:
        return bytes([(type_num << 5) | size_bits]) + extra
    return bytes([size_bits, type_num - 7]) + extra


def _encode_uint(type_num: int, value: int) -> bytes:
    if value == 0:
        raw = b""
    else:
        raw = value.to_bytes((value.bit_length() + 7) // 8, "big")
    return _encode_ctrl_and_size(type_num, len(raw)) + raw


def _encode_value(value: Any) -> bytes:
    if isinstance(value, str):
        raw = value.encode("utf-8")
        return _encode_ctrl_and_size(2, len(raw)) + raw
    if isinstance(value, dict):
        out = bytearray(_encode_ctrl_and_size(7, len(value)))
        for key, item in value.items():
            out.extend(_encode_value(key))
            out.extend(_encode_value(item))
        return bytes(out)
    if isinstance(value, list):
        out = bytearray(_encode_ctrl_and_size(11, len(value)))
        for item in value:
            out.extend(_encode_value(item))
        return bytes(out)
    if (
        isinstance(value, tuple)
        and len(value) == 2
        and value[0] in ("u16", "u32", "u64")
    ):
        type_map = {"u16": 5, "u32": 6, "u64": 9}
        return _encode_uint(type_map[value[0]], int(value[1]))
    raise TypeError(f"unsupported value in test encoder: {value!r}")


def build_mmdb(
    *,
    nodes: list[tuple[int, int]],
    data_records: list[Any],
    database_type: str = "BanDream",
    ip_version: int = 6,
    build_epoch: int = 1763879100,
) -> bytes:
    """Build a spec-compliant MaxMind DB v2.0 (24-bit record_size) binary."""
    node_count = len(nodes)
    data_section = bytearray()
    offsets: list[int] = []
    for record in data_records:
        offsets.append(len(data_section))
        data_section.extend(_encode_value(record))

    def resolve_entry(entry: int) -> int:
        # Negative indices refer to data_records[-(entry + 1)]
        if entry < 0:
            idx = -entry - 1
            return node_count + 16 + offsets[idx]
        return entry

    tree = bytearray()
    for left, right in nodes:
        tree.extend(struct.pack("!I", resolve_entry(left))[1:])
        tree.extend(struct.pack("!I", resolve_entry(right))[1:])

    metadata = {
        "binary_format_major_version": ("u16", 2),
        "binary_format_minor_version": ("u16", 0),
        "build_epoch": ("u64", build_epoch),
        "database_type": database_type,
        "description": {"en": "BanDream test fixture"},
        "ip_version": ("u16", ip_version),
        "languages": ["en"],
        "node_count": ("u32", node_count),
        "record_size": ("u16", 24),
    }

    return (
        bytes(tree)
        + (b"\x00" * 16)
        + bytes(data_section)
        + METADATA_MARKER
        + _encode_value(metadata)
    )


class ValidateBanDreamMMDBTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.mod = _load_validator_module()

    def _write_and_validate(self, payload: bytes) -> dict[str, int]:
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "report.mmdb"
            db_path.write_bytes(payload)
            return self.mod.validate_mmdb(str(db_path))

    def test_valid_ipv6_with_ipv4_compatible_prefix(self):
        # Node 0 bit=0 -> record 0 (covers ::/1, including ::/64 and IPv4-mapped ::ffff:0:0/96)
        # Node 0 bit=1 -> empty (node_count=1)
        payload = build_mmdb(
            nodes=[(-1, 1)],
            data_records=[{"reasons_str": "mirrorz.crawler:mirrorz.rate_limit-v2"}],
            ip_version=6,
            build_epoch=1763879100,
        )
        summary = self._write_and_validate(payload)
        self.assertEqual(
            summary,
            {"records": 1, "ip_version": 6, "build_epoch": 1763879100},
        )

    def test_valid_ipv4_database_and_cli_formats(self):
        payload = build_mmdb(
            nodes=[(-1, -2)],
            data_records=[
                {"reasons_str": "mirrorz.abuse"},
                {"reasons_str": "mirrorz.scanner.http"},
            ],
            ip_version=4,
            build_epoch=1763879200,
        )
        with tempfile.TemporaryDirectory() as tmp:
            db_path = Path(tmp) / "report.mmdb"
            db_path.write_bytes(payload)

            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = self.mod.main([str(db_path), "--format", "fields"])
            self.assertEqual(rc, 0)
            self.assertEqual(buf.getvalue().strip(), "2 1763879200 4")

            buf = io.StringIO()
            with redirect_stdout(buf):
                rc = self.mod.main([str(db_path), "--format", "json"])
            self.assertEqual(rc, 0)
            self.assertEqual(
                json.loads(buf.getvalue()),
                {"build_epoch": 1763879200, "ip_version": 4, "records": 2},
            )

    def test_rejects_wrong_database_type(self):
        payload = build_mmdb(
            nodes=[(-1, 1)],
            data_records=[{"reasons_str": "mirrorz.abuse"}],
            database_type="GeoLite2-Country",
        )
        with self.assertRaisesRegex(ValueError, "BanDream database"):
            self._write_and_validate(payload)

    def test_rejects_empty_or_invalid_reasons_str(self):
        for bad_record in (
            {"reasons_str": ""},
            {"reasons_str": ("u32", 123)},
            {"other": "mirrorz.abuse"},
            "mirrorz.abuse",
        ):
            payload = build_mmdb(nodes=[(-1, 1)], data_records=[bad_record])
            with self.assertRaisesRegex(ValueError, "invalid BanDream reasons_str"):
                self._write_and_validate(payload)

    def test_rejects_non_mirrorz_reason_identifier(self):
        for bad_reason in (
            "custom.abuse",
            "mirrorz.",
            "mirrorz.-bad",
            "mirrorz.ok:bad_reason",
            "mirrorz.ok:",
        ):
            payload = build_mmdb(
                nodes=[(-1, 1)],
                data_records=[{"reasons_str": bad_reason}],
            )
            with self.assertRaisesRegex(
                ValueError, "invalid central reason identifiers"
            ):
                self._write_and_validate(payload)

    def test_rejects_cycle_in_search_tree(self):
        # Node 0 points to node 1, node 1 points back to node 0.
        payload = build_mmdb(
            nodes=[(1, 2), (0, 2)],
            data_records=[],
            ip_version=6,
        )
        with self.assertRaisesRegex(ValueError, "invalid BanDream search tree"):
            self._write_and_validate(payload)

    def test_rejects_excessive_tree_depth(self):
        # IPv4 database with 33 chained nodes exceeds max depth 32.
        nodes = [(i + 1, 33) for i in range(33)]
        payload = build_mmdb(
            nodes=nodes,
            data_records=[],
            ip_version=4,
        )
        with self.assertRaisesRegex(ValueError, "invalid BanDream search tree"):
            self._write_and_validate(payload)


if __name__ == "__main__":
    unittest.main()
