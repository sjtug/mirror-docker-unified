import dataclasses as dc
import posixpath
import re
from typing import override

from build_blocks import (
    browse_block,
    gzip,
    hidden,
    log,
    yadex_route_children,
)
from config import DEFAULT_ACCESS_LOG_PATH, DEFAULT_BROWSE_FILE_LIMIT
from loguru import logger
from node import Node


def strip_repo_suffix(path: str, name: str) -> str | None:
    """Return parent directory if `path` ends with `/<name>` on a path segment boundary."""
    norm_path = posixpath.normpath(path)
    norm_name = name.strip("/")
    if not norm_path.startswith("/") or not norm_name:
        return None
    suffix = f"/{norm_name}"
    if not norm_path.endswith(suffix):
        return None
    root = norm_path[: -len(suffix)]
    return root or "/"


class Repo:
    def as_repo(self) -> list[Node]:  # pyright: ignore[reportReturnType]
        pass

    def enable_repo_gzip(self) -> bool:  # pyright: ignore[reportReturnType]
        pass

    def as_site(self, access_log_path: str = DEFAULT_ACCESS_LOG_PATH) -> list[Node]:  # pyright: ignore[reportReturnType]
        pass

    def as_subdomain(
        self, access_log_path: str = DEFAULT_ACCESS_LOG_PATH
    ) -> list[Node]:  # pyright: ignore[reportReturnType]
        pass

    def get_name(self) -> str:  # pyright: ignore[reportReturnType]
        pass

    def get_all_names(self) -> list[str]:
        return [self.get_name()]


@dc.dataclass
class FileServerRepo(Repo):
    name: str = ""
    path: str = ""
    show_hidden: str | bool = False
    extra_directives: list[Node] = dc.field(default_factory=list)
    force_gzip: bool = False
    yadex_addr: str | None = None
    browse_file_limit: int = DEFAULT_BROWSE_FILE_LIMIT

    def real_root(self) -> str:
        root = strip_repo_suffix(self.path, self.name)
        if root is None:
            raise ValueError(
                f'repo "{self.name}": path {self.path!r} does not end with "/{self.name}"'
            )
        return root

    def can_consolidate(self, storage_container_dir: str) -> bool:
        return (
            self.real_root() == storage_container_dir
            and not self.extra_directives
            and self.show_hidden is not True
        )

    @override
    def as_repo(self) -> list[Node]:
        real_root = self.real_root()
        base = f"/{self.name}/*"
        if self.yadex_addr and self.real_root() and self.show_hidden is not True:
            show_hidden_paths = (
                self.show_hidden if isinstance(self.show_hidden, str) else ""
            )
            force_gzip_paths = [base] if self.force_gzip else None
            return [
                Node(
                    f"handle {base}",
                    yadex_route_children(
                        real_root,
                        self.yadex_addr,
                        show_hidden_paths=show_hidden_paths,
                        force_gzip_paths=force_gzip_paths,
                        extra_directives=self.extra_directives,
                    ),
                )
            ]

        handle_prefix = [Node("encode gzip zstd")] if self.force_gzip else []
        browse = browse_block(self.browse_file_limit)
        if not self.show_hidden:  # '' or False, hide .*
            return [
                Node(
                    f"handle {base}",
                    [
                        *handle_prefix,
                        *self.extra_directives,
                        Node(
                            "file_server",
                            [
                                Node(f"root {real_root}"),
                                Node("hide .*"),
                                browse,
                            ],
                        ),
                        *hidden(),
                    ],
                )
            ]
        elif isinstance(self.show_hidden, str):  # show specific hidden files
            return [
                Node(
                    f"handle {base}",
                    [
                        *handle_prefix,
                        *self.extra_directives,
                        Node(f"@show_hidden path {self.show_hidden}"),
                        Node(
                            "file_server @show_hidden",
                            [
                                Node(f"root {real_root}"),
                            ],
                        ),
                        Node(
                            "file_server",
                            [
                                Node(f"root {real_root}"),
                                Node("hide .*"),
                                browse,
                            ],
                        ),
                        *hidden(self.show_hidden),
                    ],
                )
            ]
        else:  # do not hide any file
            return [
                Node(
                    f"handle {base}",
                    [
                        *handle_prefix,
                        *self.extra_directives,
                        Node(
                            "file_server",
                            [
                                Node(f"root {real_root}"),
                                browse,
                            ],
                        ),
                    ],
                )
            ]

    @override
    def enable_repo_gzip(self) -> bool:
        return True

    @override
    def as_subdomain(
        self, access_log_path: str = DEFAULT_ACCESS_LOG_PATH
    ) -> list[Node]:
        browse = browse_block(self.browse_file_limit)
        if not self.show_hidden:  # '' or False, hide .*
            return (
                gzip("/*")
                + log(access_log_path)
                + [
                    *self.extra_directives,
                    Node(
                        "file_server /*",
                        [
                            Node(f"root {self.path}"),
                            Node("hide .*"),
                            browse,
                        ],
                    ),
                ]
                + hidden()
            )
        elif isinstance(self.show_hidden, str):  # show specific hidden files
            return (
                gzip("/*")
                + log(access_log_path)
                + [
                    *self.extra_directives,
                    Node(f"@show_hidden path {self.show_hidden}"),
                    Node(
                        "file_server @show_hidden",
                        [
                            Node(f"root {self.path}"),
                        ],
                    ),
                    Node(
                        "file_server /*",
                        [
                            Node(f"root {self.path}"),
                            Node("hide .*"),
                            browse,
                        ],
                    ),
                ]
                + hidden(self.show_hidden)
            )
        else:  # do not hide any file
            return (
                gzip("/*")
                + log(access_log_path)
                + [
                    *self.extra_directives,
                    Node(
                        "file_server /*",
                        [
                            Node(f"root {self.path}"),
                            browse,
                        ],
                    ),
                ]
            )

    @override
    def get_name(self) -> str:
        return self.name


@dc.dataclass
class ProxyRepo(Repo):
    name: str = ""
    proxy_to: str = ""
    strip_prefix: bool = False
    rewrite_host: bool = True
    extra_directives: list[Node] = dc.field(default_factory=list)
    extra_names: list[str] = dc.field(default_factory=list)

    def can_consolidate(self) -> bool:
        return (
            not self.strip_prefix
            and not self.rewrite_host
            and not self.extra_directives
        )

    @override
    def get_all_names(self) -> list[str]:
        return [self.name, *self.extra_names]

    @override
    def as_repo(self) -> list[Node]:
        proxy_node = Node(
            f"reverse_proxy {self.proxy_to}",
            [Node("header_up Host {http.reverse_proxy.upstream.hostport}")]
            if self.rewrite_host
            else [],
        )
        directive = "handle_path" if self.strip_prefix else "handle"
        return [
            Node(f"{directive} /{name}/*", [proxy_node, *self.extra_directives])
            for name in self.get_all_names()
        ]

    @override
    def enable_repo_gzip(self) -> bool:
        return False

    @override
    def as_site(self, access_log_path: str = DEFAULT_ACCESS_LOG_PATH) -> list[Node]:
        return self.as_repo() + log(access_log_path)

    @override
    def as_subdomain(
        self, access_log_path: str = DEFAULT_ACCESS_LOG_PATH
    ) -> list[Node]:
        proxy_node = Node(
            f"reverse_proxy {self.proxy_to}",
            [Node("header_up Host {http.reverse_proxy.upstream.hostport}")]
            if self.rewrite_host
            else [],
        )
        proxy_node_prefix = [
            Node(f"rewrite * /{self.name}{{uri}}"),
            Node(f"reverse_proxy {self.proxy_to}"),
        ]
        if self.strip_prefix:
            return log(access_log_path) + [proxy_node, *self.extra_directives]
        else:
            return log(access_log_path) + [*proxy_node_prefix, *self.extra_directives]

    @override
    def get_name(self) -> str:
        return self.name


@dc.dataclass
class RedirRepo(Repo):
    name: str = ""
    target: str = ""
    always_target: bool = False
    extra_directives: list[Node] = dc.field(default_factory=list)

    @override
    def as_repo(self) -> list[Node]:
        redir_always_node = Node(f"redir * {self.target} 302")
        redir_node = Node(f"redir * {self.target}{{uri}} 302")
        if self.always_target:
            return [
                Node(
                    f"handle_path /{self.name}/*",
                    [redir_always_node, *self.extra_directives],
                )
            ]
        else:
            return [
                Node(
                    f"handle_path /{self.name}/*", [redir_node, *self.extra_directives]
                )
            ]

    @override
    def enable_repo_gzip(self) -> bool:
        return False

    @override
    def as_site(self, access_log_path: str = DEFAULT_ACCESS_LOG_PATH) -> list[Node]:
        logger.warning(f"{self.name}: site redirect repo is not supported")
        return []

    @override
    def as_subdomain(
        self, access_log_path: str = DEFAULT_ACCESS_LOG_PATH
    ) -> list[Node]:
        redir_always_node = Node(f"redir * {self.target} 302")
        redir_node = Node(f"redir * {self.target}{{uri}} 302")
        if self.always_target:
            return log(access_log_path) + [redir_always_node, *self.extra_directives]
        else:
            return log(access_log_path) + [redir_node, *self.extra_directives]

    @override
    def get_name(self) -> str:
        return self.name


def bandwidth_quota_paths(repo: Repo) -> list[str]:
    """Return directly served wildcard paths covered by download-byte quotas."""
    if isinstance(repo, (FileServerRepo, ProxyRepo)):
        return [f"/{name}/*" for name in repo.get_all_names()]
    return []


def bandwidth_quota_path(repo: Repo) -> str | None:
    """Return the primary directly served path covered by download-byte quotas."""
    paths = bandwidth_quota_paths(repo)
    return paths[0] if paths else None


def _sanitize_matcher_suffix(label: str) -> str:
    cleaned = re.sub(r"[^a-zA-Z0-9]+", "_", label).strip("_").lower()
    return cleaned or "upstream"


def consolidate_file_server_repos(
    repos: list[FileServerRepo],
    storage_container_dir: str,
    yadex_addr: str | None = None,
    browse_file_limit: int = DEFAULT_BROWSE_FILE_LIMIT,
) -> list[Node]:
    """Emit a single path-matched file_server (+ optional yadex) block for standard repos."""
    if not repos:
        return []

    slash_paths = [f"/{r.get_name()}" for r in repos]
    wildcard_paths = [f"/{r.get_name()}/*" for r in repos]
    force_gzip_paths = [f"/{r.get_name()}/*" for r in repos if r.force_gzip]
    show_hidden_tokens: list[str] = []
    for r in repos:
        if isinstance(r.show_hidden, str) and r.show_hidden.strip():
            show_hidden_tokens.append(r.show_hidden.strip())
    show_hidden_paths = " ".join(show_hidden_tokens)

    nodes: list[Node] = [
        Node(f"@static_repo_slash path {' '.join(slash_paths)}"),
        Node("redir @static_repo_slash {http.request.uri.path}/ 301"),
        Node(f"@static_repos path {' '.join(wildcard_paths)}"),
    ]

    if yadex_addr:
        handle_children = yadex_route_children(
            storage_container_dir,
            yadex_addr,
            show_hidden_paths=show_hidden_paths,
            force_gzip_paths=force_gzip_paths or None,
        )
    else:
        handle_children = []
        if force_gzip_paths:
            handle_children.append(
                Node(f"@static_force_gzip path {' '.join(force_gzip_paths)}")
            )
            handle_children.append(Node("encode @static_force_gzip gzip zstd"))
        if show_hidden_paths:
            handle_children.append(Node(f"@show_hidden path {show_hidden_paths}"))
            handle_children.append(
                Node(
                    "file_server @show_hidden",
                    [Node(f"root {storage_container_dir}")],
                )
            )
        handle_children.append(
            Node(
                "file_server",
                [
                    Node(f"root {storage_container_dir}"),
                    Node("hide .*"),
                    browse_block(browse_file_limit),
                ],
            )
        )
        handle_children.extend(hidden(show_hidden_paths))

    nodes.append(Node("handle @static_repos", handle_children))
    return nodes


def consolidate_proxy_repos(
    proxy_to: str,
    repos: list[ProxyRepo],
    *,
    include_git_index: bool = False,
    matcher_tag: str | None = None,
) -> list[Node]:
    """Emit a single path-matched reverse_proxy block for identical pass-through ProxyRepos."""
    if not repos:
        return []

    suffix = _sanitize_matcher_suffix(matcher_tag or proxy_to)
    slash_paths: list[str] = []
    match_paths: list[str] = []
    if include_git_index:
        slash_paths.append("/git")
        match_paths.append("/git/")
    for repo in repos:
        for name in repo.get_all_names():
            slash_paths.append(f"/{name}")
            match_paths.append(f"/{name}/*")

    return [
        Node(f"@proxy_{suffix}_slash path {' '.join(slash_paths)}"),
        Node(f"redir @proxy_{suffix}_slash {{http.request.uri.path}}/ 301"),
        Node(f"@proxy_{suffix} path {' '.join(match_paths)}"),
        Node(f"handle @proxy_{suffix}", [Node(f"reverse_proxy {proxy_to}")]),
    ]
