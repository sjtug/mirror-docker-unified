from __future__ import annotations

import importlib.util
import json
import sys
from pathlib import Path

import pytest
import toml


def _load_gateway_gen_module():
    src_dir = Path(__file__).resolve().parent
    if str(src_dir) not in sys.path:
        sys.path.insert(0, str(src_dir))
    module_path = src_dir / "gateway-gen.py"
    spec = importlib.util.spec_from_file_location("gateway_gen_mod", module_path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_extract_endpoints_prefers_serve_bucket_over_default():
    gateway_gen = _load_gateway_gen_module()
    cfg = {
        "repos": [
            {
                "name": "override-bucket",
                "sync": {"env": {}},
                "serve": {"mode": "rsync_gateway", "s3_bucket": "custom-bucket"},
            },
            {
                "name": "uses-default",
                "sync": {"env": {}},
                "serve": {"mode": "rsync_gateway", "s3_bucket": None},
            },
            {
                "name": "not-gateway",
                "sync": {"env": {}},
                "serve": {"mode": "default", "s3_bucket": None},
            },
        ]
    }
    endpoints = gateway_gen.extract_endpoints(cfg, default_s3_bucket="host-bucket")
    assert list(endpoints.keys()) == ["override-bucket", "uses-default"]
    assert endpoints["override-bucket"] == {
        "namespace": "override-bucket",
        "s3_bucket": "custom-bucket",
        "s3_prefix": "rsync/override-bucket",
    }
    assert endpoints["uses-default"] == {
        "namespace": "uses-default",
        "s3_bucket": "host-bucket",
        "s3_prefix": "rsync/uses-default",
    }


def test_extract_endpoints_missing_s3_bucket_raises():
    gateway_gen = _load_gateway_gen_module()
    cfg = {
        "repos": [
            {
                "name": "broken",
                "sync": {"env": {}},
                "serve": {"mode": "rsync_gateway", "s3_bucket": None},
            }
        ]
    }
    with pytest.raises(ValueError, match="s3_bucket"):
        gateway_gen.extract_endpoints(cfg)


def test_run_spec_with_live_sisyphus_schema_extension(tmp_path: Path):
    gateway_gen = _load_gateway_gen_module()

    templates_path = tmp_path / "templates.kdl"
    templates_path.write_text(
        """
template "rsync-s3" {
    param "interval"
    param "source"
    sync script="/opt/mirror-workers/bin/rsync-fetcher" \\
         interval="{interval}" source="{source}"
    serve rsync-gateway
}
""",
        encoding="utf-8",
    )

    kdl_path = tmp_path / "config.kdl"
    kdl_path.write_text(
        """
(rsync-s3)repo "from-default" interval="1h" source="rsync://example.org/a/"
(rsync-s3)repo "from-override" interval="1h" source="rsync://example.org/b/" {
    serve s3-bucket="override-bucket"
}
""",
        encoding="utf-8",
    )
    spec_path = tmp_path / "spec.json"
    out_path = tmp_path / "rsync-gateway.toml"
    spec_path.write_text(
        json.dumps(
            {
                "templates": str(templates_path),
                "input": str(kdl_path),
                "default_s3_bucket": "host-bucket",
                "bind": ["0.0.0.0:8000"],
                "s3_url": "https://s3.example.org",
                "s3_region": "jCloud S3",
                "database_url": "postgres://user@db/db",
                "log": {"format": "json"},
                "extra_endpoints": {
                    "extra": {
                        "namespace": "extra",
                        "s3_bucket": "extra-bucket",
                        "s3_prefix": "rsync/extra",
                    }
                },
            }
        ),
        encoding="utf-8",
    )
    gateway_gen.run_spec(str(spec_path), str(out_path))
    rendered = toml.loads(out_path.read_text(encoding="utf-8"))
    assert rendered["s3_region"] == "jCloud S3"
    assert rendered["endpoints"] == {
        "extra": {
            "namespace": "extra",
            "s3_bucket": "extra-bucket",
            "s3_prefix": "rsync/extra",
        },
        "from-default": {
            "namespace": "from-default",
            "s3_bucket": "host-bucket",
            "s3_prefix": "rsync/from-default",
        },
        "from-override": {
            "namespace": "from-override",
            "s3_bucket": "override-bucket",
            "s3_prefix": "rsync/from-override",
        },
    }
