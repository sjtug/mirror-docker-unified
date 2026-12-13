#!/usr/bin/env python3

import argparse
import csv
import dataclasses as dc
import io
import json
import os

from build_blocks import (
    auth_guard,
    browse_block,
    cors,
    gzip,
    hidden,
    log,
    reverse_proxy,
    yadex_route_children,
)
from config import (
    CADVISOR_ADDR,
    DEFAULT_ACCESS_LOG_PATH,
    DEFAULT_ADMIN_ADDR,
    DEFAULT_BROWSE_FILE_LIMIT,
    DEFAULT_MIRRORZ_DIR,
    DEFAULT_WELL_KNOWN_DIR,
    FRONTEND_ADDR,
    GIT_BACKEND_ADDR,
    MIRROR_INTEL_ADDR,
    NODE_EXPORTER_ADDR,
    RSYNC_GATEWAY_ADDR,
    SISYPHUS_ADDR,
    SISYPHUS_EXPORTER_ADDR,
    VECTOR_ADDR,
    YADEX_ADDR,
)
from config_loader import load_config, load_configs
from loguru import logger
from node import BLANK_NODE, Node, node_from_spec, set_indent
from repos import (
    FileServerRepo,
    ProxyRepo,
    RedirRepo,
    Repo,
    bandwidth_quota_paths,
    consolidate_file_server_repos,
    consolidate_proxy_repos,
    strip_repo_suffix,
)
from storage import local_repository_dirs, validate_config_storage_paths

DESC = "Build-time Caddyfile and repository manifest generator for SJTUG mirrors."


def _resolve_container_paths(
    container_paths: dict[str, str] | None = None,
) -> dict[str, str]:
    cp = container_paths or {}
    return {
        "mirrorz": cp.get("mirrorz", DEFAULT_MIRRORZ_DIR),
        "well_known": cp.get("well_known", DEFAULT_WELL_KNOWN_DIR),
        "access_log": cp.get("access_log", DEFAULT_ACCESS_LOG_PATH),
        "admin_address": cp.get("admin_address", DEFAULT_ADMIN_ADDR),
    }


def _root_file_server_handle(
    storage_container_dir: str,
    yadex_addr: str | None = None,
) -> Node:
    if yadex_addr:
        return Node(
            "handle",
            yadex_route_children(
                storage_container_dir,
                yadex_addr,
                serve_root=True,
            ),
        )
    return Node(
        "handle",
        [
            Node(
                "file_server",
                [
                    Node(f"root {storage_container_dir}"),
                    Node("hide .*"),
                    browse_block(DEFAULT_BROWSE_FILE_LIMIT),
                ],
            ),
            *hidden(),
        ],
    )


def common(
    upstreams: dict[str, str | None] | None = None,
    extra_monitor_proxies: list[dict[str, str]] | None = None,
    *,
    root_file_server: bool = False,
    storage_container_dir: str = "/srv/mirror",
    container_paths: dict[str, str] | None = None,
) -> list[Node]:
    up = upstreams or {}
    paths = _resolve_container_paths(container_paths)
    frontend_addr = FRONTEND_ADDR if "frontend" not in up else up.get("frontend")
    sisyphus_addr = up.get("sisyphus", SISYPHUS_ADDR)
    node_exporter_addr = up.get("node_exporter", NODE_EXPORTER_ADDR)
    cadvisor_addr = up.get("cadvisor", CADVISOR_ADDR)
    sisyphus_exporter_addr = up.get("sisyphus_exporter", SISYPHUS_EXPORTER_ADDR)
    mirror_intel_addr = (
        MIRROR_INTEL_ADDR if "mirror_intel" not in up else up.get("mirror_intel")
    )
    vector_addr = up.get("vector", VECTOR_ADDR)
    rsync_gateway_addr = (
        RSYNC_GATEWAY_ADDR if "rsync_gateway" not in up else up.get("rsync_gateway")
    )
    yadex_addr = YADEX_ADDR if "yadex" not in up else up.get("yadex")
    if extra_monitor_proxies is None:
        extra_monitor_proxies = []

    if root_file_server:
        frontends = _root_file_server_handle(
            storage_container_dir, yadex_addr=yadex_addr
        )
    else:
        if not frontend_addr:
            raise ValueError(
                "root_file_server=False requires a non-null 'frontend' upstream"
            )
        frontends = Node(
            "handle",
            [
                Node(f"reverse_proxy /* {frontend_addr}"),
            ],
        )

    mirrorz = Node(
        "handle /mirrorz/*",
        [
            Node("uri strip_prefix /mirrorz"),
            Node(
                "file_server",
                [
                    Node(f"root {paths['mirrorz']}"),
                ],
            ),
        ],
    )

    well_known = Node(
        "handle /.well-known/*",
        [
            Node("uri strip_prefix /.well-known"),
            Node(
                "file_server",
                [
                    Node(f"root {paths['well_known']}"),
                ],
            ),
        ],
    )

    sisyphus = Node(
        "handle /sisyphus/*",
        [
            Node(
                "@allow_sisyphus_summary",
                [
                    Node("method GET HEAD OPTIONS"),
                    Node("path /sisyphus/v1/manager/summary"),
                ],
            ),
            Node(
                "handle @allow_sisyphus_summary",
                [
                    Node(
                        f"reverse_proxy {sisyphus_addr}",
                        [
                            Node("header_down Access-Control-Allow-Origin *"),
                            Node(
                                'header_down Access-Control-Allow-Methods "GET, HEAD, OPTIONS"'
                            ),
                        ],
                    ),
                ],
            ),
            Node("handle", [Node("respond 403")]),
        ],
    )

    lug_compat = Node(
        "handle /lug/*",
        [
            Node(
                "@allow_lug_summary",
                [
                    Node("method GET HEAD OPTIONS"),
                    Node("path /lug/v1/manager/summary"),
                ],
            ),
            Node(
                "handle @allow_lug_summary",
                [
                    Node(
                        f"reverse_proxy {sisyphus_addr}",
                        [
                            Node("header_down Access-Control-Allow-Origin *"),
                            Node(
                                'header_down Access-Control-Allow-Methods "GET, HEAD, OPTIONS"'
                            ),
                        ],
                    ),
                ],
            ),
            Node("handle", [Node("respond 403")]),
        ],
    )

    monitor_children = [
        *auth_guard("/monitor/*", "{$MONITOR_USER}", "{$MONITOR_PASSWORD_HASHED}"),
        *reverse_proxy("/monitor/node_exporter", node_exporter_addr),
        *reverse_proxy("/monitor/cadvisor", cadvisor_addr),
        *reverse_proxy("/monitor/sisyphus", sisyphus_exporter_addr),
        *reverse_proxy("/monitor/lug", sisyphus_exporter_addr),
    ]
    if mirror_intel_addr:
        monitor_children.extend(
            reverse_proxy("/monitor/mirror-intel", mirror_intel_addr)
        )
    if vector_addr:
        monitor_children.extend(reverse_proxy("/monitor/vector", vector_addr))
    if rsync_gateway_addr:
        monitor_children.extend(
            reverse_proxy("/monitor/rsync-gateway", rsync_gateway_addr)
        )
    monitor_children.append(
        Node(
            "handle /monitor/caddy/metrics",
            [
                Node("rewrite * /metrics"),
                Node(
                    f"reverse_proxy {paths['admin_address']}",
                    [Node("header_up Host localhost:2019")],
                ),
            ],
        )
    )
    for proxy in extra_monitor_proxies:
        monitor_children.extend(reverse_proxy(proxy["prefix"], proxy["target"]))

    monitors = Node("handle /monitor/*", monitor_children)

    return (
        log(paths["access_log"])
        + [BLANK_NODE]
        + [frontends]
        + [BLANK_NODE]
        + [mirrorz]
        + [BLANK_NODE]
        + [sisyphus]
        + [BLANK_NODE]
        + [lug_compat]
        + [BLANK_NODE]
        + [monitors]
        + [BLANK_NODE]
        + [well_known]
    )


def common_http(
    *,
    http_root_file_server: bool = False,
    storage_container_dir: str = "/srv/mirror",
    yadex_addr: str | None = YADEX_ADDR,
    container_paths: dict[str, str] | None = None,
) -> list[Node]:
    paths = _resolve_container_paths(container_paths)
    if http_root_file_server:
        well_known = Node(
            "handle /.well-known/*",
            [
                Node("uri strip_prefix /.well-known"),
                Node(
                    "file_server",
                    [
                        Node(f"root {paths['well_known']}"),
                    ],
                ),
            ],
        )
        return (
            log(paths["access_log"])
            + [BLANK_NODE]
            + [_root_file_server_handle(storage_container_dir, yadex_addr=yadex_addr)]
            + [BLANK_NODE]
            + [well_known]
        )

    http_redirect_to_https = Node(
        "handle",
        [
            Node(
                "redir https://{hostport}{uri} 308",
                [],
                "redirect remaining http requests to https",
            )
        ],
    )
    return log(paths["access_log"]) + [BLANK_NODE] + [http_redirect_to_https]


def repo_redir(repo: Repo) -> list[Node]:
    return [Node(f"redir /{name} /{name}/ 301") for name in repo.get_all_names()]


def load_site_config(
    path: str | os.PathLike[str],
    templates: str | os.PathLike[str] | None = None,
) -> dict:
    """Load, validate, and resolve a canonical sisyphus KDL site config."""
    if templates is not None:
        return load_configs([templates, path])
    return load_config(path)


def _repo_unified(repo: dict) -> str:
    return repo["serve"].get("unified") or ""


def dict_to_repo(
    repo: dict,
    *,
    mirror_intel_addr: str | None = MIRROR_INTEL_ADDR,
    rsync_gateway_addr: str | None = RSYNC_GATEWAY_ADDR,
    git_backend_addr: str | None = GIT_BACKEND_ADDR,
    yadex_addr: str | None = None,
    storage_container_dir: str = "/srv/mirror",
) -> Repo | None:
    name = repo["name"]
    serve = repo["serve"]
    extra_directives = [
        Node(directive) for directive in (serve.get("extra_directives") or [])
    ]
    serve_mode = serve.get("mode", "default")
    target = serve.get("target")
    path = serve.get("path")
    show_hidden = serve.get("show_hidden", False)
    strip_prefix = serve.get("strip_prefix", False)
    proxy_to = serve.get("proxy_to")

    if serve_mode == "redir":
        return RedirRepo(name, target, False, extra_directives)
    if serve_mode == "redir_force":
        return RedirRepo(name, target, True, extra_directives)
    if serve_mode == "default":
        real_root = strip_repo_suffix(path, name) if isinstance(path, str) else None
        if real_root is None:
            logger.error(
                f'repo "{name}": {path} should have the same suffix as {name}, ignored'
            )
            return None
        return FileServerRepo(
            name,
            path,
            show_hidden,
            extra_directives,
            yadex_addr=yadex_addr if real_root == storage_container_dir else None,
        )
    if serve_mode == "mirror_intel":
        if not mirror_intel_addr:
            raise ValueError(
                f'repo "{name}": serve.mode="mirror_intel" requires mirror_intel upstream'
            )
        return ProxyRepo(name, mirror_intel_addr, False, False, extra_directives)
    if serve_mode == "rsync_gateway":
        if not rsync_gateway_addr:
            raise ValueError(
                f'repo "{name}": serve.mode="rsync_gateway" requires rsync_gateway upstream'
            )
        return ProxyRepo(name, rsync_gateway_addr, False, False, extra_directives)
    if serve_mode == "proxy":
        return ProxyRepo(name, proxy_to, bool(strip_prefix), True, extra_directives)
    if serve_mode == "git":
        if not git_backend_addr:
            raise ValueError(
                f'repo "{name}": serve.mode="git" requires git_backend upstream'
            )
        extra_names = (
            [f"{name}.git"]
            if not name.endswith(".git")
            and isinstance(path, str)
            and path.endswith(".git")
            else []
        )
        return ProxyRepo(
            name,
            git_backend_addr,
            False,
            False,
            extra_directives,
            extra_names=extra_names,
        )
    if serve_mode == "ignore":
        return None
    logger.error(f'repo "{name}": unsupported serve mode {serve_mode}, ignored')
    return None


def render_site_hooks(
    hooks: list[dict],
    *,
    direct_serve_paths: list[str] | None = None,
    is_direct_serve_subdomain: bool = False,
) -> list[Node]:
    paths = direct_serve_paths or []
    subs = {"__DIRECT_SERVE_PATHS__": " ".join(paths)}
    rendered: list[list[Node]] = []
    for hook in hooks:
        when = hook.get("when", "always")
        if when == "always":
            pass
        elif when == "has_direct_serve_paths":
            if not paths:
                continue
        elif when == "direct_serve_subdomain":
            if not is_direct_serve_subdomain:
                continue
        else:
            raise ValueError(f"unsupported site hook condition: {when}")

        hook_nodes = [node_from_spec(item, subs) for item in hook.get("nodes", [])]
        if hook_nodes:
            rendered.append(hook_nodes)

    nodes: list[Node] = []
    for idx, block in enumerate(rendered):
        if idx > 0:
            nodes.append(BLANK_NODE)
        nodes.extend(block)
    return nodes


def _render_consolidated_scheme_repos(
    repos: list[Repo],
    *,
    storage_container_dir: str,
    yadex_addr: str | None,
    git_backend_addr: str | None,
) -> list[Node]:
    """Group standard FileServerRepos and identical pass-through ProxyRepos into compact routes."""
    non_git_repos = [r for r in repos if not r.get_name().startswith("git/")]
    git_repos = [r for r in repos if r.get_name().startswith("git/")]

    consolidated_fs: list[FileServerRepo] = []
    consolidated_proxies: dict[str, list[ProxyRepo]] = {}
    standalone_repos: list[Repo] = []

    for repo in non_git_repos:
        if isinstance(repo, FileServerRepo) and repo.can_consolidate(
            storage_container_dir
        ):
            consolidated_fs.append(repo)
        elif isinstance(repo, ProxyRepo) and repo.can_consolidate():
            consolidated_proxies.setdefault(repo.proxy_to, []).append(repo)
        else:
            standalone_repos.append(repo)

    consolidated_fs_prefixes = [r.get_name() for r in consolidated_fs]

    # Any non-FileServerRepo nested beneath a consolidated FileServerRepo prefix
    # must be evaluated ahead of `@static_repos` so the more specific route wins.
    early_overrides: list[Node] = []
    remaining_proxies: dict[str, list[ProxyRepo]] = {}
    for proxy_to, group in consolidated_proxies.items():
        normal_group: list[ProxyRepo] = []
        for repo in group:
            if any(
                repo.get_name().startswith(f"{prefix}/")
                for prefix in consolidated_fs_prefixes
            ):
                early_overrides.extend(repo_redir(repo) + repo.as_repo())
            else:
                normal_group.append(repo)
        if normal_group:
            remaining_proxies[proxy_to] = normal_group

    remaining_standalone: list[Repo] = []
    for repo in standalone_repos:
        if any(
            repo.get_name().startswith(f"{prefix}/")
            for prefix in consolidated_fs_prefixes
        ):
            early_overrides.extend(repo_redir(repo) + repo.as_repo())
        else:
            remaining_standalone.append(repo)

    nodes: list[Node] = []
    nodes.extend(early_overrides)
    nodes.extend(
        consolidate_file_server_repos(
            consolidated_fs,
            storage_container_dir,
            yadex_addr=yadex_addr,
        )
    )
    for proxy_to, group in remaining_proxies.items():
        nodes.extend(consolidate_proxy_repos(proxy_to, group))
    for repo in remaining_standalone:
        nodes.extend(repo_redir(repo) + repo.as_repo())

    # Render git/* repositories after non-git repositories (preserving historical ordering).
    consolidated_git_proxies: list[ProxyRepo] = []
    standalone_git_repos: list[Repo] = []
    for repo in git_repos:
        if (
            isinstance(repo, ProxyRepo)
            and git_backend_addr
            and repo.proxy_to == git_backend_addr
            and repo.can_consolidate()
        ):
            consolidated_git_proxies.append(repo)
        else:
            standalone_git_repos.append(repo)

    git_nodes: list[Node] = []
    if consolidated_git_proxies and git_backend_addr:
        git_nodes.extend(
            consolidate_proxy_repos(
                git_backend_addr,
                consolidated_git_proxies,
                include_git_index=True,
                matcher_tag="git_backend",
            )
        )
    for repo in standalone_git_repos:
        git_nodes.extend(repo_redir(repo) + repo.as_repo())

    if git_nodes:
        if nodes:
            nodes.append(BLANK_NODE)
        nodes.extend(git_nodes)
    elif nodes:
        nodes.append(BLANK_NODE)

    return nodes


def gen_repos(
    base: str,
    repos: list[dict],
    first_site: bool,
    site: str,
    subdomain_before_hooks: list[dict] | None = None,
    subdomain_after_hooks: list[dict] | None = None,
    upstreams: dict[str, str | None] | None = None,
    storage_container_dir: str = "/srv/mirror",
    container_paths: dict[str, str] | None = None,
    mirror_id_header: str | None = "x-sjtug-mirror-id",
) -> tuple[list[Node], list[Node], list[Node], list[str], list[str]]:
    outer_nodes = []

    http_bandwidth_quota_paths: list[str] = []
    https_bandwidth_quota_paths: list[str] = []
    http_gzip_disabled_list: list[str] = []
    https_gzip_disabled_list: list[str] = []

    up = upstreams or {}
    paths = _resolve_container_paths(container_paths)
    mirror_intel_addr = (
        MIRROR_INTEL_ADDR if "mirror_intel" not in up else up.get("mirror_intel")
    )
    rsync_gateway_addr = (
        RSYNC_GATEWAY_ADDR if "rsync_gateway" not in up else up.get("rsync_gateway")
    )
    git_backend_addr = (
        GIT_BACKEND_ADDR if "git_backend" not in up else up.get("git_backend")
    )
    yadex_addr = YADEX_ADDR if "yadex" not in up else up.get("yadex")

    parsed_repos: list[tuple[dict, Repo, bool]] = []
    for repo_ in repos:
        repo = dict_to_repo(
            repo_,
            mirror_intel_addr=mirror_intel_addr,
            rsync_gateway_addr=rsync_gateway_addr,
            git_backend_addr=git_backend_addr,
            yadex_addr=yadex_addr,
            storage_container_dir=storage_container_dir,
        )
        if repo is None:
            continue
        serve = repo_["serve"]
        if serve.get("no_direct_serve", False):
            continue

        no_redir_http = bool(serve.get("no_redir_http", False))

        if not repo.enable_repo_gzip():
            for name in repo.get_all_names():
                if no_redir_http:
                    http_gzip_disabled_list.append(name)
                https_gzip_disabled_list.append(name)

        parsed_repos.append((repo_, repo, no_redir_http))

    http_repos: list[Repo] = []
    https_repos: list[Repo] = []

    for repo_, repo, no_redir_http in parsed_repos:
        serve = repo_["serve"]
        https_repo = (
            dc.replace(
                repo,
                force_gzip=any(
                    repo.get_name().startswith(f"{prefix}/")
                    for prefix in https_gzip_disabled_list
                ),
            )
            if isinstance(repo, FileServerRepo)
            else repo
        )
        http_repo = (
            dc.replace(
                repo,
                force_gzip=any(
                    repo.get_name().startswith(f"{prefix}/")
                    for prefix in http_gzip_disabled_list
                ),
            )
            if isinstance(repo, FileServerRepo)
            else repo
        )

        quota_paths = bandwidth_quota_paths(repo)
        if quota_paths:
            https_bandwidth_quota_paths.extend(quota_paths)
            if no_redir_http:
                http_bandwidth_quota_paths.extend(quota_paths)

        https_repos.append(https_repo)
        if no_redir_http:
            http_repos.append(http_repo)

        subdomain = serve.get("subdomain")
        if subdomain and first_site:
            is_direct_sub = bool(quota_paths)
            before_nodes = render_site_hooks(
                subdomain_before_hooks or [],
                is_direct_serve_subdomain=is_direct_sub,
            )
            after_nodes = render_site_hooks(
                subdomain_after_hooks or [],
                is_direct_serve_subdomain=is_direct_sub,
            )
            children = (
                (before_nodes + [BLANK_NODE] if before_nodes else [])
                + repo.as_subdomain(paths["access_log"])
                + mirror_id_header_nodes(site, mirror_id_header)
                + ([BLANK_NODE] + after_nodes if after_nodes else [])
            )
            outer_nodes += [Node(subdomain, children)]

    http_file_server_nodes = _render_consolidated_scheme_repos(
        http_repos,
        storage_container_dir=storage_container_dir,
        yadex_addr=yadex_addr,
        git_backend_addr=git_backend_addr,
    )
    https_file_server_nodes = _render_consolidated_scheme_repos(
        https_repos,
        storage_container_dir=storage_container_dir,
        yadex_addr=yadex_addr,
        git_backend_addr=git_backend_addr,
    )

    # disable gzip for all proxy repos
    http_gzip_disabled = [
        Node(
            "@gzip_enabled",
            [Node(f"not path /{prefix}/*") for prefix in http_gzip_disabled_list],
        )
    ]
    http_file_server_nodes = [
        *http_gzip_disabled,
        *gzip("@gzip_enabled"),
        BLANK_NODE,
    ] + http_file_server_nodes

    https_gzip_disabled = [
        Node(
            "@gzip_enabled",
            [Node(f"not path /{prefix}/*") for prefix in https_gzip_disabled_list],
        )
    ]
    https_file_server_nodes = [
        *https_gzip_disabled,
        *gzip("@gzip_enabled"),
        BLANK_NODE,
    ] + https_file_server_nodes

    return (
        outer_nodes,
        http_file_server_nodes,
        https_file_server_nodes,
        http_bandwidth_quota_paths,
        https_bandwidth_quota_paths,
    )


def mirror_id_header_nodes(site: str, header_name: str | None) -> list[Node]:
    if not header_name:
        return []
    return [Node(f"header * {header_name} {site}")]


def build_root(
    base: str,
    config_yaml: dict,
    first_site: bool,
    site: str,
    *,
    site_hooks: dict | None = None,
    upstreams: dict[str, str | None] | None = None,
    extra_monitor_proxies: list[dict[str, str]] | None = None,
    root_file_server: bool = False,
    http_root_file_server: bool = False,
    storage_container_dir: str = "/srv/mirror",
    extra_site_nodes: list[Node] | None = None,
    container_paths: dict[str, str] | None = None,
    mirror_id_header: str | None = "x-sjtug-mirror-id",
) -> Node:  # pyright: ignore[reportMissingTypeArgument]
    hooks = site_hooks or {}
    before_hooks = hooks.get("before_common", {})
    after_hooks = hooks.get("after_common", {})
    extra_nodes = extra_site_nodes or []
    up = upstreams or {}
    yadex_addr = YADEX_ADDR if "yadex" not in up else up.get("yadex")
    (
        no_redir_nodes,
        http_file_server_nodes,
        https_file_server_nodes,
        http_bandwidth_quota_paths,
        https_bandwidth_quota_paths,
    ) = gen_repos(
        base,
        config_yaml["repos"],
        first_site,
        site,
        subdomain_before_hooks=before_hooks.get("subdomain", []),
        subdomain_after_hooks=after_hooks.get("subdomain", []),
        upstreams=upstreams,
        storage_container_dir=storage_container_dir,
        container_paths=container_paths,
        mirror_id_header=mirror_id_header,
    )

    https_before = render_site_hooks(
        before_hooks.get("https", []),
        direct_serve_paths=https_bandwidth_quota_paths,
    )
    https_after = render_site_hooks(
        after_hooks.get("https", []),
        direct_serve_paths=https_bandwidth_quota_paths,
    )
    mirror_id_nodes = mirror_id_header_nodes(site, mirror_id_header)
    https_main_children = (
        (https_before + [BLANK_NODE] if https_before else [])
        + common(
            upstreams=upstreams,
            extra_monitor_proxies=extra_monitor_proxies,
            root_file_server=root_file_server,
            storage_container_dir=storage_container_dir,
            container_paths=container_paths,
        )
        + [BLANK_NODE]
        + mirror_id_nodes
        + cors("/mirrorz/*")
        + ([BLANK_NODE] + https_after if https_after else [])
        + ([BLANK_NODE] + extra_nodes if extra_nodes else [])
        + [BLANK_NODE]
        + https_file_server_nodes
    )

    http_before = render_site_hooks(
        before_hooks.get("http", []),
        direct_serve_paths=http_bandwidth_quota_paths,
    )
    http_after = render_site_hooks(
        after_hooks.get("http", []),
        direct_serve_paths=http_bandwidth_quota_paths,
    )
    http_main_children = (
        (http_before + [BLANK_NODE] if http_before else [])
        + common_http(
            http_root_file_server=http_root_file_server,
            storage_container_dir=storage_container_dir,
            yadex_addr=yadex_addr,
            container_paths=container_paths,
        )
        + ([BLANK_NODE] + mirror_id_nodes if mirror_id_nodes else [])
        + ([BLANK_NODE] + http_after if http_after else [])
        + ([BLANK_NODE] + extra_nodes if extra_nodes else [])
        + [BLANK_NODE]
        + http_file_server_nodes
    )
    http_main_node = Node(f"http://{base}", http_main_children)

    https_main_node = Node(f"https://{base}", https_main_children)

    return Node("", no_redir_nodes + [http_main_node] + [https_main_node])


def rewrite_config(repo: dict, site: str, bases_map: dict[str, list[str]]):
    name = repo["name"]
    serve = repo["serve"]
    serve_mode = serve.get("mode", "default")
    if (serve.get("unified") or "") == "proxy":
        return {
            "name": name,
            "serve": {
                "mode": "proxy",
                "proxy_to": f"{bases_map[site][0]}",
                "strip_prefix": False,
            },
        }
    if serve_mode in ("default", "git", "rsync_gateway"):
        return {
            "name": name,
            "serve": {
                "mode": "redir",
                "target": f"https://{bases_map[site][0]}/{name}",
            },
        }
    if serve_mode in ("redir", "redir_force"):
        return {
            "name": name,
            "serve": {
                "mode": serve_mode,
                "target": serve["target"],
            },
        }
    if serve_mode == "mirror_intel":
        return {"name": name, "serve": {"mode": serve_mode}}
    if serve_mode == "proxy":
        return {
            "name": name,
            "serve": {
                "mode": "proxy",
                "proxy_to": serve["proxy_to"],
                "strip_prefix": serve.get("strip_prefix", False),
            },
        }
    return None


def generate_site_artifacts(
    site: str,
    bases: list[str],
    config_yaml: dict,
    local_repos: list[str],
    global_nodes: list[Node],
    *,
    site_hooks: dict | None = None,
    upstreams: dict[str, str | None] | None = None,
    extra_monitor_proxies: list[dict[str, str]] | None = None,
    root_file_server: bool = False,
    http_root_file_server: bool = False,
    storage_container_dir: str = "/srv/mirror",
    extra_site_nodes: list[Node] | None = None,
    container_paths: dict[str, str] | None = None,
    mirror_id_header: str | None = "x-sjtug-mirror-id",
) -> tuple[str, str, str]:
    roots: list[Node] = [Node(" ", global_nodes)]
    for idx, base in enumerate(bases):
        roots.append(
            build_root(
                base,
                config_yaml,
                idx == 0,
                site,
                site_hooks=site_hooks,
                upstreams=upstreams,
                extra_monitor_proxies=extra_monitor_proxies,
                root_file_server=root_file_server,
                http_root_file_server=http_root_file_server,
                storage_container_dir=storage_container_dir,
                extra_site_nodes=extra_site_nodes,
                container_paths=container_paths,
                mirror_id_header=mirror_id_header,
            )
        )

    # allow local access for health check
    roots.append(Node("http://localhost", [Node("respond 204")]))
    roots.append(Node("http://", [Node("abort")]))

    csv_output = io.StringIO(newline="")
    writer = csv.writer(csv_output, lineterminator="\n")
    writer.writerow(["repo"])
    writer.writerows(
        [name]
        for name in sorted(
            {
                "/" + repo["name"]
                if repo["name"].startswith("git/")
                else repo["name"].split("/", 1)[0]
                for repo in config_yaml["repos"]
            }
        )
    )
    caddyfile = "\n\n".join(str(root) for root in roots) + "\n"
    local_repositories = "\n".join(local_repos) + "\n"
    return caddyfile, csv_output.getvalue(), local_repositories


def run_spec(spec_path: str, output_dir: str) -> None:
    with open(spec_path, "r") as fp:
        spec = json.load(fp)

    target_site = spec["site"]
    sites_spec: dict[str, dict] = spec["sites"]
    bases_map = {name: entry["bases"] for name, entry in sites_spec.items()}
    site_order = spec.get("site_order", list(sites_spec.keys()))
    storage_container_dir = spec.get("storage_container_dir")

    site_configs: dict[str, dict] = {}
    local_top_level_repos: dict[str, list[str]] = {}
    default_templates = spec.get("templates")
    for site_name in site_order:
        site_templates = sites_spec[site_name].get("templates", default_templates)
        site_configs[site_name] = load_site_config(
            sites_spec[site_name]["config"], templates=site_templates
        )
        if site_name == target_site and storage_container_dir:
            validate_config_storage_paths(
                site_name, site_configs[site_name], storage_container_dir
            )
        local_top_level_repos[site_name] = local_repository_dirs(
            site_configs[site_name]["repos"],
            storage_container_dir if site_name == target_site else None,
        )

    rewritten_repos: dict[str, dict] = {}
    for site_name in site_order:
        for repo in site_configs[site_name]["repos"]:
            name = repo["name"]
            if name in rewritten_repos:
                continue
            if _repo_unified(repo) == "disable":
                continue
            rewritten_repo = rewrite_config(repo, site_name, bases_map=bases_map)
            if rewritten_repo is not None:
                rewritten_repos[name] = rewritten_repo

    for site_name in site_order:
        repos = site_configs[site_name]["repos"]
        names = {repo["name"] for repo in repos}
        for name, repo in rewritten_repos.items():
            if name not in names:
                repos.append(repo)

    global_nodes = [node_from_spec(item) for item in spec["global_nodes"]]
    extra_site_nodes = [
        node_from_spec(item) for item in spec.get("extra_site_nodes", [])
    ]
    mirror_id_header = spec.get("mirror_id_header", "x-sjtug-mirror-id")
    caddyfile, repositories_csv, local_repositories = generate_site_artifacts(
        target_site,
        bases_map[target_site],
        site_configs[target_site],
        local_top_level_repos[target_site],
        global_nodes,
        site_hooks=spec["site_hooks"],
        upstreams=spec.get("upstreams"),
        extra_monitor_proxies=spec.get("extra_monitor_proxies"),
        root_file_server=bool(spec.get("root_file_server", False)),
        http_root_file_server=bool(spec.get("http_root_file_server", False)),
        storage_container_dir=storage_container_dir or "/srv/mirror",
        extra_site_nodes=extra_site_nodes,
        container_paths=spec.get("container_paths"),
        mirror_id_header=mirror_id_header,
    )

    os.makedirs(output_dir, exist_ok=True)
    with open(os.path.join(output_dir, "Caddyfile"), "w") as fp:
        fp.write(caddyfile)
    with open(os.path.join(output_dir, "repositories.csv"), "w") as fp:
        fp.write(repositories_csv)
    with open(os.path.join(output_dir, "local-repositories.txt"), "w") as fp:
        fp.write(local_repositories)
    logger.info(
        f"{output_dir}: generated Caddyfile, repositories.csv, local-repositories.txt"
    )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=DESC)
    parser.add_argument(
        "--spec",
        required=True,
        help="Path to Nix-composed JSON spec file (writes Caddyfile, repositories.csv, local-repositories.txt into -o/--output).",
    )
    parser.add_argument(
        "-o",
        "--output",
        required=True,
        help="Output folder for generated artifacts.",
    )
    parser.add_argument(
        "-I",
        "--indent",
        type=int,
        help="Number of spaces in indents (default: canonical Caddyfile tabs).",
    )
    args = parser.parse_args()
    set_indent(args.indent)
    run_spec(args.spec, args.output)
