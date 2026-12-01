#!/usr/bin/env python3

import argparse
import difflib
import io
import json
import os

import sisyphus_schema
import toml
from config import *
from loguru import logger

DESC = "A simple rsync-gateway config generator for siyuan."


def load_site_config(path: str | os.PathLike[str]) -> dict:
    """Load, validate, and resolve a canonical sisyphus TOML site config."""
    return sisyphus_schema.load_config(os.fspath(path))


def _resolve_input_path(base_dir: str, site: str, *, hosts_dir: bool) -> str:
    return (
        f"{base_dir}/mirror-{site}/config.toml"
        if hosts_dir
        else f"{base_dir}/config.{site}.toml"
    )


def extract_endpoints(site_config: dict) -> dict[str, dict[str, str]]:
    endpoints: dict[str, dict[str, str]] = {}
    for repo in site_config["repos"]:
        name = repo["name"]
        serve = repo["serve"]
        serve_mode = serve.get("mode", "default")
        if serve_mode == "rsync_gateway":
            s3_bucket = serve.get("s3_bucket")
            if not s3_bucket:
                sync = repo.get("sync")
                if isinstance(sync, dict) and isinstance(sync.get("env"), dict):
                    s3_bucket = sync["env"].get("s3_bucket")
            if not s3_bucket:
                raise ValueError(
                    f"repo {name!r} uses serve.mode='rsync_gateway' without s3_bucket"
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

    site_config = load_site_config(spec["input"])

    endpoints = extract_endpoints(site_config)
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
        help="Path to Nix-composed JSON spec file (writes single TOML file to -o/--output).",
    )
    parser.add_argument(
        "-i", "--input", help="Input folder for sisyphus's config.<site>.toml."
    )
    parser.add_argument(
        "-o", "--output", help="Output folder (or file path with --spec)."
    )
    parser.add_argument(
        "--hosts-dir",
        help="Hosts root directory (reads <dir>/mirror-<site>/config.toml and writes <dir>/mirror-<site>/rsync-gateway.toml).",
    )
    parser.add_argument("-s", "--site", help="Site names.")
    parser.add_argument(
        "--fail-on-change",
        action="store_true",
        help="Exit with code 1 if output differs from existing files.",
    )
    args = parser.parse_args()
    if args.spec:
        if not args.output:
            parser.error("-o/--output is required with --spec")
        run_spec(args.spec, args.output)
        raise SystemExit(0)
    if not args.site:
        parser.error("-s/--site is required without --spec")
    if not args.hosts_dir and not (args.input and args.output):
        parser.error(
            "either --hosts-dir or both -i/--input and -o/--output must be set"
        )

    sites = args.site.split(",")
    site_configs = {}
    for site in sites:
        logger.info(f"parsing config for {site}")
        input_path = _resolve_input_path(
            args.hosts_dir if args.hosts_dir else args.input,
            site,
            hosts_dir=bool(args.hosts_dir),
        )
        site_configs[site] = load_site_config(input_path)

    logger.info("writing configs")
    base_config = {
        "bind": ["0.0.0.0:8000"],
        "s3_url": S3_API_URL,
        "s3_region": S3_REGION,
        "database_url": DATABASE_URL,
        "log": {
            "format": "json",
        },
    }
    gateway_configs = {}

    for site in sites:
        gateway_configs[site] = {
            "endpoints": extract_endpoints(site_configs[site]),
        }

    for site in sites:
        endpoints = gateway_configs[site].get("endpoints", {})
        logger.info(f"{site}: {len(endpoints)} gateway endpoints")
        logger.info(f"endpoints: {list(endpoints.keys())}")

    changed_outputs = []

    for site in sites:
        logger.info(f"generating {site}")

        config_toml = {**base_config, **gateway_configs[site]}
        config_toml["log"]["target"] = f"tcp://tunnel:{LOG_PORT[site]}"  # pyright: ignore[reportIndexIssue, reportCallIssue, reportArgumentType]

        output = (
            f"{args.hosts_dir}/mirror-{site}/rsync-gateway.toml"
            if args.hosts_dir
            else f"{args.output}/config.{site}.toml"
        )
        try:
            with open(output, "r") as fp:
                old_content = fp.read()
        except FileNotFoundError:
            old_content = None

        new_content = io.StringIO()
        toml.dump(config_toml, new_content)
        with open(output, "w") as fp:
            fp.write(new_content.getvalue())

        generated_content = new_content.getvalue()
        if args.fail_on_change and old_content != generated_content:
            logger.error(f"{output}: has changed")
            print(
                "".join(
                    difflib.unified_diff(
                        (old_content or "").splitlines(keepends=True),
                        generated_content.splitlines(keepends=True),
                        fromfile=f"{output} (current)",
                        tofile=f"{output} (generated)",
                    )
                ),
                end="",
            )
            changed_outputs.append(output)

        logger.info(f"{output}: done")

    if changed_outputs:
        raise SystemExit(1)
