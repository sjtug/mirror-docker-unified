#!/usr/bin/env python3

import argparse
import csv
import dataclasses as dc
import difflib
import io
import json
import os

from build_blocks import *
from config import *
from config_loader import load_config
from loguru import logger
from node import *
from repos import *
from storage import local_repository_dirs, validate_config_storage_paths

DESC = "A simple Caddyfile generator for siyuan."


def is_local(base: str):
    return base.startswith(":")


def write_generated(path: str, content: str, fail_on_change: bool) -> bool:
    try:
        with open(path) as fp:
            old_content = fp.read()
    except FileNotFoundError:
        old_content = None

    with open(path, "w") as fp:
        fp.write(content)

    if not fail_on_change or old_content == content:
        return False

    logger.error(f"{path}: has changed")
    print(
        "".join(
            difflib.unified_diff(
                (old_content or "").splitlines(keepends=True),
                content.splitlines(keepends=True),
                fromfile=f"{path} (current)",
                tofile=f"{path} (generated)",
            )
        ),
        end="",
    )
    return True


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
) -> list[Node]:
    up = upstreams or {}
    frontend_addr = up.get("frontend", "frontend:3000")
    sisyphus_addr = up.get("sisyphus", up.get("lug", SISYPHUS_ADDR))
    node_exporter_addr = up.get("node_exporter", NODE_EXPORTER_ADDR)
    cadvisor_addr = up.get("cadvisor", CADVISOR_ADDR)
    sisyphus_exporter_addr = up.get(
        "sisyphus_exporter", up.get("lug_exporter", SISYPHUS_EXPORTER_ADDR)
    )
    mirror_intel_addr = up.get("mirror_intel", MIRROR_INTEL_ADDR)
    vector_addr = up.get("vector", "vector:9598")
    rsync_gateway_addr = up.get("rsync_gateway", RSYNC_GATEWAY_ADDR)
    yadex_addr = up.get("yadex", YADEX_ADDR) if "yadex" not in up else up.get("yadex")
    if extra_monitor_proxies is None:
        extra_monitor_proxies = []

    if root_file_server:
        frontends = _root_file_server_handle(
            storage_container_dir, yadex_addr=yadex_addr
        )
    else:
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
                    Node("root /var/www/mirrorz"),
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
                    Node("root /var/www/.well-known"),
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
                    "reverse_proxy 127.0.0.1:2019",
                    [Node("header_up Host localhost:2019")],
                ),
            ],
        )
    )
    for proxy in extra_monitor_proxies:
        monitor_children.extend(reverse_proxy(proxy["prefix"], proxy["target"]))

    monitors = Node("handle /monitor/*", monitor_children)

    crawler_rewrite = Node(  # pyright: ignore[reportUnusedVariable]
        "rewrite",
        [
            Node("if_op or"),
            Node("if {>User-Agent} has bot"),
            Node("if {>User-Agent} has googlebot"),
            Node("if {>User-Agent} has crawler"),
            Node("if {>User-Agent} has spider"),
            Node("if {>User-Agent} has robot"),
            Node("if {>User-Agent} has crawling"),
            Node("to /render/{host}{uri}"),
        ],
    )

    render = Node(  # pyright: ignore[reportUnusedVariable]
        "route /render/*",
        [
            Node("uri strip_prefix /render"),
            Node("reverse_proxy https://service.prerender.io"),
        ],
    )

    return (
        log()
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
) -> list[Node]:
    if http_root_file_server:
        well_known = Node(
            "handle /.well-known/*",
            [
                Node("uri strip_prefix /.well-known"),
                Node(
                    "file_server",
                    [
                        Node("root /var/www/.well-known"),
                    ],
                ),
            ],
        )
        return (
            log()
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
    return log() + [BLANK_NODE] + [http_redirect_to_https]


def handle(repo: Repo, children: list[Node]) -> list[Node]:
    return [Node(f"handle /{repo.get_name()}", children)]


def repo_redir(repo: Repo) -> list[Node]:
    return [Node(f"redir /{name} /{name}/ 301") for name in repo.get_all_names()]


def load_site_config(path: str | os.PathLike[str]) -> dict:
    """Load, validate, and resolve a canonical sisyphus TOML site config."""
    return load_config(path)


def _resolve_input_path(base_dir: str, site: str, *, hosts_dir: bool) -> str:
    return (
        f"{base_dir}/mirror-{site}/config.toml"
        if hosts_dir
        else f"{base_dir}/config.{site}.toml"
    )


def _repo_unified(repo: dict) -> str:
    return repo["serve"].get("unified") or ""


def dict_to_repo(
    repo: dict,
    *,
    mirror_intel_addr: str = "mirror-intel:8000",
    rsync_gateway_addr: str = "rsync-gateway:8000",
    git_backend_addr: str = "git-backend",
    yadex_addr: str | None = None,
    storage_container_dir: str = "/srv/mirror",
) -> Repo | None:
    name = repo["name"]
    serve = repo["serve"]
    sync = repo.get("sync") if isinstance(repo.get("sync"), dict) else {}
    extra_directives = [
        Node(directive) for directive in (serve.get("extra_directives") or [])
    ]
    serve_mode = serve.get("mode", "default")
    target = serve.get("target")
    path = serve.get("path")
    if path is None:
        path = sync.get("path")
    show_hidden = serve.get("show_hidden", False)
    strip_prefix = serve.get("strip_prefix", False)
    proxy_to = serve.get("proxy_to")

    if serve_mode == "redir":
        return RedirRepo(name, target, False, extra_directives)
    if serve_mode == "redir_force":
        return RedirRepo(name, target, True, extra_directives)
    if serve_mode == "default":
        if not path or not path.endswith(name):
            logger.error(
                f'repo "{name}": {path} should have the same suffix as {name}, ignored'
            )
            return None
        real_root = path[: -len(name)][:-1]
        return FileServerRepo(
            name,
            path,
            show_hidden,
            extra_directives,
            yadex_addr=yadex_addr if real_root == storage_container_dir else None,
        )
    if serve_mode == "mirror_intel":
        return ProxyRepo(name, mirror_intel_addr, False, False, extra_directives)
    if serve_mode == "rsync_gateway":
        return ProxyRepo(name, rsync_gateway_addr, False, False, extra_directives)
    if serve_mode == "proxy":
        if strip_prefix:
            return ProxyRepo(name, proxy_to, False, True, extra_directives)
        else:
            return ProxyRepo(name, proxy_to, True, True, extra_directives)
    if serve_mode == "git":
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
) -> tuple[list[Node], list[Node], list[Node], list[str], list[str]]:
    outer_nodes = []

    http_bandwidth_quota_paths: list[str] = []
    https_bandwidth_quota_paths: list[str] = []
    http_gzip_disabled_list: list[str] = []
    https_gzip_disabled_list: list[str] = []

    up = upstreams or {}
    mirror_intel_addr = up.get("mirror_intel") or "mirror-intel:8000"
    rsync_gateway_addr = up.get("rsync_gateway") or "rsync-gateway:8000"
    git_backend_addr = up.get("git_backend") or "git-backend"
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

        no_redir_http = False
        if serve.get("no_redir_http", False):
            if is_local(base):
                logger.warning(
                    f'repo "{repo.get_name()}": BASE "{base}" might be a local url, "no_redir_http" will be ignored'
                )
            else:
                no_redir_http = True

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
            if subdomain_before_hooks is not None:
                before_nodes = render_site_hooks(
                    subdomain_before_hooks,
                    is_direct_serve_subdomain=is_direct_sub,
                )
                after_nodes = render_site_hooks(
                    subdomain_after_hooks or [],
                    is_direct_serve_subdomain=is_direct_sub,
                )
                children = (
                    (before_nodes + [BLANK_NODE] if before_nodes else [])
                    + repo.as_subdomain()
                    + [sjtug_mirror_id(site)]
                    + ([BLANK_NODE] + after_nodes if after_nodes else [])
                )
            else:
                subdomain_quota = (
                    bandwidth_quota_policy() + [BLANK_NODE] if is_direct_sub else []
                )
                children = (
                    waf_policy()
                    + [BLANK_NODE]
                    + subdomain_quota
                    + repo.as_subdomain()
                    + [sjtug_mirror_id(site)]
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


def sjtug_mirror_id(site: str) -> Node:
    return Node(f"header * x-sjtug-mirror-id {site}")


def cerberus_settings() -> list[Node]:
    large_file = Node(
        r"path_regexp \.(?:iso|exe|dmg|run|zip|tar|tgz|txz|raw|img|ova|vhd|grd|qcow2|7z)(?:\.gz|\.xz)?$"
    )
    browser_ua = [
        Node("header User-Agent *Mozilla*"),
        Node("header User-Agent *Opera*"),
        Node("header User-Agent *Go-http-client*"),
        Node("header User-Agent *web*spider*"),
    ]
    addresses = [
        Node("not remote_ip 10.0.0.0/8"),
    ]
    return [
        Node(
            "handle_path /.cerberus/*",
            [
                Node("cerberus_endpoint"),
            ],
        ),
        Node("@cerberus", [large_file, *browser_ua, *addresses]),
        Node(
            "@except_cerberus_endpoint",
            [
                Node("not path /.cerberus/*"),
                Node("not", [large_file, *browser_ua, *addresses]),
            ],
        ),
        Node(
            "cerberus @except_cerberus_endpoint",
            [
                Node("base_url /.cerberus"),
                Node("block_only"),
            ],
        ),
        Node(
            "cerberus @cerberus",
            [
                Node("base_url /.cerberus"),
            ],
        ),
    ]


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
) -> Node:  # pyright: ignore[reportMissingTypeArgument]
    before_hooks = (site_hooks or {}).get("before_common", {})
    after_hooks = (site_hooks or {}).get("after_common", {})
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
        subdomain_before_hooks=before_hooks.get("subdomain")
        if site_hooks is not None
        else None,
        subdomain_after_hooks=after_hooks.get("subdomain")
        if site_hooks is not None
        else None,
        upstreams=upstreams,
        storage_container_dir=storage_container_dir,
    )

    if site_hooks is not None:
        https_before = render_site_hooks(
            before_hooks.get("https", []),
            direct_serve_paths=https_bandwidth_quota_paths,
        )
        https_after = render_site_hooks(
            after_hooks.get("https", []),
            direct_serve_paths=https_bandwidth_quota_paths,
        )
        https_main_children = (
            (https_before + [BLANK_NODE] if https_before else [])
            + common(
                upstreams=upstreams,
                extra_monitor_proxies=extra_monitor_proxies,
                root_file_server=root_file_server,
                storage_container_dir=storage_container_dir,
            )
            + [BLANK_NODE]
            + [sjtug_mirror_id(site)]
            + cors("/mirrorz/*")
            + ([BLANK_NODE] + https_after if https_after else [])
            + ([BLANK_NODE] + extra_nodes if extra_nodes else [])
            + [BLANK_NODE]
            + https_file_server_nodes
        )
    else:
        https_quota = (
            bandwidth_quota_policy(https_bandwidth_quota_paths)
            if https_bandwidth_quota_paths
            else []
        )
        https_main_children = (
            waf_policy()
            + [BLANK_NODE]
            + https_quota
            + [BLANK_NODE]
            + common(
                upstreams=upstreams,
                root_file_server=root_file_server,
                storage_container_dir=storage_container_dir,
            )
            + [BLANK_NODE]
        )
        https_main_children += [sjtug_mirror_id(site)]  # SJTUG mirror ID header
        https_main_children += cors("/mirrorz/*")  # mirrorz.org protocol support
        https_main_children += [BLANK_NODE] + cerberus_settings()
        if extra_nodes:
            https_main_children += [BLANK_NODE] + extra_nodes
        https_main_children += [BLANK_NODE] + https_file_server_nodes

    # Local development listens on plain HTTP only. Reuse the full serving
    # configuration rather than generating an invalid https://:80 site.
    if is_local(base):
        return Node("", no_redir_nodes + [Node(f"http://{base}", https_main_children)])

    if site_hooks is not None:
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
            )
            + [BLANK_NODE]
            + [sjtug_mirror_id(site)]
            + ([BLANK_NODE] + http_after if http_after else [])
            + ([BLANK_NODE] + extra_nodes if extra_nodes else [])
            + [BLANK_NODE]
            + http_file_server_nodes
        )
    else:
        http_quota = (
            bandwidth_quota_policy(http_bandwidth_quota_paths)
            if http_bandwidth_quota_paths
            else []
        )
        http_main_children = (
            waf_policy()
            + [BLANK_NODE]
            + http_quota
            + [BLANK_NODE]
            + common_http(
                http_root_file_server=http_root_file_server,
                storage_container_dir=storage_container_dir,
                yadex_addr=yadex_addr,
            )
            + [BLANK_NODE]
        )
        http_main_children += [sjtug_mirror_id(site)]  # SJTUG mirror ID header
        http_main_children += [BLANK_NODE] + cerberus_settings()
        if extra_nodes:
            http_main_children += [BLANK_NODE] + extra_nodes
        http_main_children += [BLANK_NODE] + http_file_server_nodes
    http_main_node = Node(f"http://{base}", http_main_children)

    https_main_node = Node(f"https://{base}", https_main_children)

    return Node("", no_redir_nodes + [http_main_node] + [https_main_node])


def rewrite_config(repo: dict, site: str, bases_map: dict[str, list[str]] = BASES):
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
    for site_name in site_order:
        site_configs[site_name] = load_site_config(sites_spec[site_name]["config"])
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
        help="Path to Nix-composed JSON spec file (writes Caddyfile, repositories.csv, local-repositories.txt into -o/--output).",
    )
    parser.add_argument(
        "-i", "--input", help="Input folder for sisyphus's config.<site>.toml."
    )
    parser.add_argument(
        "-o", "--output", help="Output folder for generated Caddyfiles."
    )
    parser.add_argument(
        "--hosts-dir",
        help="Hosts root directory (reads <dir>/mirror-<site>/config.toml and writes outputs alongside it).",
    )
    parser.add_argument("-s", "--site", help="Site names.")
    parser.add_argument(
        "-I",
        "--indent",
        type=int,
        help="Number of spaces in indents (default: canonical Caddyfile tabs).",
    )
    parser.add_argument(
        "--fail-on-change",
        action="store_true",
        help="Exit with code 1 if output differs from existing files.",
    )
    args = parser.parse_args()
    set_indent(args.indent)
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
    local_top_level_repos = {}
    for site in sites:
        logger.info(f"parsing config for {site}")
        input_path = _resolve_input_path(
            args.hosts_dir if args.hosts_dir else args.input,
            site,
            hosts_dir=bool(args.hosts_dir),
        )
        site_configs[site] = load_site_config(input_path)
        local_top_level_repos[site] = local_repository_dirs(site_configs[site]["repos"])

    logger.info("rewriting configs")
    rewritten_repos = {}

    for site in sites:
        site_config = site_configs[site]
        for repo in site_config["repos"]:
            name = repo["name"]
            if name in rewritten_repos:
                logger.info(f"duplicated entry found: {name}")
                continue
            if _repo_unified(repo) == "disable":
                continue
            rewritten_repo = rewrite_config(repo, site)
            if rewritten_repo is not None:
                rewritten_repos[name] = rewritten_repo

    for site in sites:
        repos = site_configs[site]["repos"]
        names = [repo["name"] for repo in repos]
        new_repo_names = []
        for name, repo in rewritten_repos.items():
            if name not in names:
                repos.append(repo)
                new_repo_names.append(name)
        logger.info(
            f"{site}: {len(names)} local repos, {len(new_repo_names)} remote repos"
        )
        logger.info(f"local repos: {sorted(names)!s}")
        logger.info(f"remote repos: {sorted(new_repo_names)!s}")

    changed_outputs = []

    for site in sites:
        logger.info(f"generating {site}")

        config_yaml = site_configs[site]
        storage_dir = "/srv" if site == "local" else "/srv/mirror"
        roots = []
        roots.append(
            Node(
                " ",
                [
                    Node("key_type rsa4096"),
                    Node("email sjtug-mirror-maintainers@googlegroups.com"),
                    Node("cert_issuer acme"),
                    # Caddy >= 2.11.2 records metrics once per route and bounds
                    # unknown HTTP hosts to "_other"; keep catch-all observation disabled.
                    Node("metrics", [Node("per_host")]),
                    # timeout settings
                    Node(
                        "servers",
                        [
                            Node(
                                "timeouts",
                                [
                                    Node("read_body 10s"),
                                    Node("read_header 5s"),
                                    Node("write 600s"),
                                    Node("idle 10m"),
                                ],
                            ),
                        ],
                    ),
                    # cerberus settings
                    Node(
                        "cerberus",
                        [
                            Node(f"difficulty {12 if site == 'local' else 14}"),
                            Node("max_pending 16"),
                            Node("access_per_approval 8"),
                            Node("block_ttl 12h"),
                            Node("pending_ttl 10m"),
                            Node("approval_ttl 12h"),
                            Node("max_mem_usage 4GiB"),
                            Node("cookie_name cerberus-clearance"),
                            Node("header_name Cerberus-Sec"),
                            Node("mail sjtug-mirror-maintainers@googlegroups.com"),
                            Node("prefix_cfg 32 64"),
                        ],
                    ),
                    # Place the deepest dependency first, then move each outer
                    # middleware into position. Caddy applies repeated `order`
                    # options sequentially, so changing this sequence changes
                    # the resulting request pipeline.
                    *handler_order(),
                ],
            )
        )

        for idx, base in enumerate(BASES[site]):
            roots.append(
                build_root(
                    base,
                    config_yaml,
                    idx == 0,
                    site,
                    storage_container_dir=storage_dir,
                )
            )

        # allow local access for health check
        roots.append(Node("http://localhost", [Node("respond 204")]))
        roots.append(
            Node(
                "http://",
                [
                    Node("abort"),
                ],
            )
        )

        if args.hosts_dir:
            host_dir = f"{args.hosts_dir}/mirror-{site}"
            output = f"{host_dir}/Caddyfile"
            repositories_csv = f"{host_dir}/repositories.csv"
            local_repositories_file = f"{host_dir}/local-repositories.txt"
        else:
            output = f"{args.output}/Caddyfile.{site}"
            repositories_csv = f"{args.output}/repositories.{site}.csv"
            local_repositories_file = f"{args.output}/local-repositories.{site}.txt"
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
        generated_files = {
            output: "\n\n".join(str(root) for root in roots) + "\n",
            repositories_csv: csv_output.getvalue(),
            local_repositories_file: "\n".join(local_top_level_repos[site]) + "\n",
        }
        for path, content in generated_files.items():
            if write_generated(path, content, args.fail_on_change):
                changed_outputs.append(path)

        logger.info(f"{output}: done")

    if changed_outputs:
        raise SystemExit(1)
