#!/usr/bin/env python3

import argparse
import json
import os

import sisyphus_schema
import toml
from loguru import logger

DESC = "Build-time rsync-gateway TOML config generator for SJTUG mirrors."


def load_site_config(
    path: str | os.PathLike[str],
    templates: str | os.PathLike[str] | None = None,
) -> dict:
    """Load, validate, and resolve a canonical sisyphus KDL site config."""
    if templates is not None:
        return sisyphus_schema.load_configs([os.fspath(templates), os.fspath(path)])
    return sisyphus_schema.load_config(os.fspath(path))


def extract_endpoints(
    site_config: dict,
    *,
    default_s3_bucket: str | None = None,
) -> dict[str, dict[str, str]]:
    endpoints: dict[str, dict[str, str]] = {}
    for repo in site_config["repos"]:
        name = repo["name"]
        serve = repo["serve"]
        serve_mode = serve.get("mode", "default")
        if serve_mode == "rsync_gateway":
            s3_bucket = serve.get("s3_bucket") or default_s3_bucket
            if not s3_bucket:
                raise ValueError(
                    f"repo {name!r} uses serve.mode='rsync_gateway' without s3_bucket or default_s3_bucket"
                )
            endpoints[name] = {
                "namespace": name,
                "s3_bucket": s3_bucket,
                "s3_prefix": f"rsync/{name}",
            }
    return dict(sorted(endpoints.items()))


def run_spec(spec_path: str, output_path: str) -> None:
    with open(spec_path, "r") as fp:
        spec = json.load(fp)

    site_config = load_site_config(spec["input"], templates=spec.get("templates"))

    endpoints = extract_endpoints(
        site_config, default_s3_bucket=spec.get("default_s3_bucket")
    )
    endpoints.update(spec.get("extra_endpoints", {}))
    endpoints = dict(sorted(endpoints.items()))

    config_toml = {
        "bind": spec["bind"],
        "s3_url": spec["s3_url"],
        "s3_region": spec["s3_region"],
        "database_url": spec["database_url"],
        "log": spec["log"],
        "endpoints": endpoints,
    }
    with open(output_path, "w") as fp:
        toml.dump(config_toml, fp)
    logger.info(f"{output_path}: wrote {len(endpoints)} gateway endpoints")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=DESC)
    parser.add_argument(
        "--spec",
        required=True,
        help="Path to Nix-composed JSON spec file.",
    )
    parser.add_argument(
        "-o",
        "--output",
        required=True,
        help="Output TOML file path.",
    )
    args = parser.parse_args()
    run_spec(args.spec, args.output)
