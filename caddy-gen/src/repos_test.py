import importlib.util
import json
from pathlib import Path

import pytest
from build_blocks import gzip, hidden, log
from node import Node, node_from_spec
from repos import (
    FileServerRepo,
    ProxyRepo,
    RedirRepo,
    bandwidth_quota_path,
    bandwidth_quota_paths,
    consolidate_file_server_repos,
    strip_repo_suffix,
)
from storage import local_repository_dirs, validate_config_storage_paths


def _load_caddy_gen_module():
    module_path = Path(__file__).resolve().with_name("caddy-gen.py")
    spec = importlib.util.spec_from_file_location("caddy_gen_mod", module_path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_file_server_repo_fallback_browse_limit():
    repo = FileServerRepo("centos", "/srv/disk1/centos")
    node = Node(
        "handle /centos/*",
        [
            Node(
                "file_server",
                [
                    Node("root /srv/disk1", []),
                    Node("hide .*", []),
                    Node("browse", [Node("file_limit 1000")]),
                ],
            ),
            *hidden(),
        ],
    )
    assert str(Node("", repo.as_repo())) == str(Node("", [node]))


def test_file_server_subdomain():
    repo = FileServerRepo("centos", "/srv/disk1/centos")
    node = Node(
        "file_server /*",
        [
            Node("root /srv/disk1/centos", []),
            Node("hide .*", []),
            Node("browse", [Node("file_limit 1000")]),
        ],
    )
    assert str(Node("", repo.as_subdomain())) == str(
        Node("", gzip("/*") + log() + [node] + hidden())
    )


def test_consolidated_file_server_repos_with_yadex():
    repos = [
        FileServerRepo("alpine", "/srv/mirror/alpine", yadex_addr="yadex:8880"),
        FileServerRepo(
            "anthon",
            "/srv/mirror/anthon",
            show_hidden="/anthon/.repotest /anthon/.repotest.sha256sum",
            yadex_addr="yadex:8880",
        ),
        FileServerRepo(
            "homebrew-bottles/api",
            "/srv/mirror/homebrew-bottles/api",
            force_gzip=True,
            yadex_addr="yadex:8880",
        ),
    ]
    rendered = str(
        Node(
            "",
            consolidate_file_server_repos(
                repos, "/srv/mirror", yadex_addr="yadex:8880"
            ),
        )
    )
    assert "@static_repo_slash path /alpine /anthon /homebrew-bottles/api" in rendered
    assert "redir @static_repo_slash {http.request.uri.path}/ 301" in rendered
    assert "@static_repos path /alpine/* /anthon/* /homebrew-bottles/api/*" in rendered
    assert "@static_force_gzip path /homebrew-bottles/api/*" in rendered
    assert "encode @static_force_gzip gzip zstd" in rendered
    assert "@show_hidden path /anthon/.repotest /anthon/.repotest.sha256sum" in rendered
    assert "pass_thru" in rendered
    assert "try_files {path}/" in rendered
    assert "redir @dir_no_slash {http.request.uri.path}/ 308" in rendered
    assert "rewrite * {http.request.uri.path}" in rendered
    assert "reverse_proxy yadex:8880" in rendered
    assert "@yadex_root" not in rendered
    assert "browse" not in rendered


def test_root_file_server_with_yadex_handles_root_directory():
    caddy_gen = _load_caddy_gen_module()
    rendered = str(
        caddy_gen._root_file_server_handle("/srv/mirror", yadex_addr="yadex:8880")
    )
    assert "@yadex_root {\n\t\t\tmethod GET HEAD\n\t\t\tpath /\n\t\t}" in rendered
    assert (
        "handle @yadex_root {\n\t\t\trewrite * /\n\t\t\treverse_proxy yadex:8880\n\t\t}"
        in rendered
    )
    assert "try_files {path}/" in rendered
    assert rendered.index("file_server") < rendered.index("handle @yadex_root")
    assert rendered.index("handle @yadex_root") < rendered.index("handle @yadex_dir")


def test_bandwidth_quota_paths_cover_only_direct_serving():
    assert bandwidth_quota_path(FileServerRepo("centos", "/srv/centos")) == "/centos/*"
    assert (
        bandwidth_quota_path(ProxyRepo("git/linux.git", "git-backend"))
        == "/git/linux.git/*"
    )
    assert bandwidth_quota_paths(
        ProxyRepo(
            "git/lean4-packages/aesop",
            "git-backend",
            extra_names=["git/lean4-packages/aesop.git"],
        )
    ) == ["/git/lean4-packages/aesop/*", "/git/lean4-packages/aesop.git/*"]
    assert bandwidth_quota_path(RedirRepo("fedora", "https://example.test")) is None


def test_strip_repo_suffix_enforces_segment_boundary():
    assert strip_repo_suffix("/srv/mirror/alpine", "alpine") == "/srv/mirror"
    assert (
        strip_repo_suffix("/srv/mirror/homebrew-bottles/api", "homebrew-bottles/api")
        == "/srv/mirror"
    )
    assert strip_repo_suffix("/srv/mirror/not-alpine", "alpine") is None

    caddy_gen = _load_caddy_gen_module()
    assert (
        caddy_gen.dict_to_repo(
            {
                "name": "alpine",
                "sync": {"path": "/srv/mirror/not-alpine"},
                "serve": {"mode": "default"},
            }
        )
        is None
    )


def test_proxy_strip_prefix_polarity():
    caddy_gen = _load_caddy_gen_module()
    keep = caddy_gen.dict_to_repo(
        {
            "name": "pypi",
            "serve": {
                "mode": "proxy",
                "proxy_to": "mirror.sjtu.edu.cn",
                "strip_prefix": False,
            },
        }
    )
    assert isinstance(keep, ProxyRepo)
    assert keep.strip_prefix is False
    assert "handle /pypi/*" in str(Node("", keep.as_repo()))

    strip = caddy_gen.dict_to_repo(
        {
            "name": "pypi",
            "serve": {
                "mode": "proxy",
                "proxy_to": "mirror.sjtu.edu.cn",
                "strip_prefix": True,
            },
        }
    )
    assert isinstance(strip, ProxyRepo)
    assert strip.strip_prefix is True
    assert "handle_path /pypi/*" in str(Node("", strip.as_repo()))


def test_vector_monitor_route_respects_disabled_upstream():
    caddy_gen = _load_caddy_gen_module()
    assert "/monitor/vector" in str(Node("", caddy_gen.common()))
    disabled = caddy_gen.common(upstreams={"vector": None})
    assert "/monitor/vector" not in str(Node("", disabled))


def test_disabled_none_upstreams_fail_fast():
    caddy_gen = _load_caddy_gen_module()
    with pytest.raises(ValueError, match="mirror_intel"):
        caddy_gen.gen_repos(
            "ftp.sjtu.edu.cn",
            [{"name": "pypi", "serve": {"mode": "mirror_intel"}}],
            True,
            "ftp",
            upstreams={"mirror_intel": None},
        )
    with pytest.raises(ValueError, match="frontend"):
        caddy_gen.common(upstreams={"frontend": None}, root_file_server=False)


def test_node_from_spec_nested_and_substitutions():
    spec_node = {
        "name": "@bandwidth_quota_download",
        "children": [
            "method GET",
            "path __DIRECT_SERVE_PATHS__",
        ],
    }
    node = node_from_spec(
        spec_node, {"__DIRECT_SERVE_PATHS__": "/centos/* /git/linux.git/*"}
    )
    assert node == Node(
        "@bandwidth_quota_download",
        [Node("method GET"), Node("path /centos/* /git/linux.git/*")],
    )
    assert str(node) == (
        "@bandwidth_quota_download {\n"
        "\tmethod GET\n"
        "\tpath /centos/* /git/linux.git/*\n"
        "}"
    )


def test_local_repository_dirs_with_storage_container_dir():
    repos = [
        {
            "name": "alpine",
            "sync": {"path": "/srv/mirror/alpine"},
            "serve": {"mode": "default", "path": "/srv/mirror/alpine"},
        },
        {
            "name": "git/linux.git",
            "sync": {"path": "/srv/mirror/git/linux.git"},
            "serve": {"mode": "git", "path": "/srv/mirror/git/linux.git"},
        },
        {
            "name": "crates.io-index",
            "sync": {"path": "/srv/mirror/git/crates.io-index"},
            "serve": {"mode": "default", "path": "/srv/mirror/git/crates.io-index"},
            "hidden": True,
        },
        {
            "name": "dragonflybsd/dports",
            "sync": {"path": "/srv/mirror/dragonflybsd/dports"},
            "serve": {"mode": "ignore", "path": "/srv/mirror/dragonflybsd/dports"},
        },
        {
            "name": "internal",
            "sync": {"path": "/srv/mirror/internal"},
            "serve": {
                "mode": "default",
                "unified": "disable",
                "path": "/srv/mirror/internal",
            },
        },
        {
            "name": "kali-images",
            "sync": {"path": "/srv/mirror/kali-images"},
            "serve": {"mode": "rsync_gateway", "path": "/srv/mirror/kali-images"},
        },
        {
            "name": "pypi",
            "sync": {"path": "/srv/mirror/pypi"},
            "serve": {"mode": "mirror_intel", "path": None},
        },
        {
            "name": "archlinux",
            "sync": {"path": "/srv/mirror/archlinux"},
            "serve": {"mode": "redir", "path": "/srv/mirror/archlinux"},
        },
        {
            "name": "github-release",
            "sync": {"path": "/srv/mirror/github-release"},
            "serve": {"mode": "redir_force", "path": "/srv/mirror/github-release"},
        },
        {
            "name": "ext-proxy",
            "sync": {"path": "/srv/mirror/ext-proxy"},
            "serve": {"mode": "proxy", "path": "/srv/mirror/ext-proxy"},
        },
        {
            "name": "no-path-repo",
            "sync": {},
            "serve": {"mode": "redir", "target": "https://example.org", "path": None},
        },
    ]
    assert local_repository_dirs(repos, "/srv/mirror") == [
        "alpine",
        "dragonflybsd",
        "git",
        "internal",
    ]


def test_local_repository_dirs_without_storage_container_dir():
    repos = [
        {
            "name": "test",
            "sync": {"path": "/srv/test"},
            "serve": {"mode": "default", "path": "/srv/test"},
        },
        {
            "name": "TEST",
            "sync": {"path": "/srv/TEST"},
            "serve": {"mode": "default", "path": "/srv/TEST"},
            "hidden": True,
        },
        {
            "name": "git/linux.git",
            "sync": {"path": "/srv/git/linux.git"},
            "serve": {"mode": "git", "path": "/srv/git/linux.git"},
        },
        {"name": "msys2", "sync": {}, "serve": {"mode": "rsync_gateway", "path": None}},
        {
            "name": "unified-disabled",
            "sync": {"path": "/srv/unified-disabled"},
            "serve": {
                "mode": "default",
                "unified": "disable",
                "path": "/srv/unified-disabled",
            },
        },
    ]
    assert local_repository_dirs(repos) == ["TEST", "git", "test", "unified-disabled"]


def test_validate_config_storage_paths_resolved_kdl_and_declared_paths():
    cfg = {
        "declared_storage_paths": [
            {"field": "defaults.sync.env.tmp_path", "path": "/srv/mirror/tmp"},
            {
                "field": "templates.unused.sync.env.apt_mirror_path",
                "path": "/srv/mirror/apt",
            },
            {"field": "repos.beta.sync.path", "path": "/srv/mirror/beta-sync"},
            {"field": "repos.beta.serve.path", "path": "/srv/mirror/beta-public"},
        ],
        "repos": [
            {
                "name": "beta",
                "sync": {
                    "type": "command",
                    "path": "/srv/mirror/beta-sync",
                    "env": {"state_dir": "/srv/mirror/.state/beta"},
                },
                "serve": {
                    "mode": "default",
                    "path": "/srv/mirror/beta-public",
                },
            }
        ],
    }
    validate_config_storage_paths("siyuan", cfg, "/srv/mirror")


@pytest.mark.parametrize(
    "bad_cfg",
    [
        # Unused preset path reported via declared_storage_paths
        {
            "declared_storage_paths": [
                {
                    "field": "presets.sync.unused.path",
                    "path": "/mnt/outside/unused",
                }
            ],
            "repos": [],
        },
        # Separate sync.path outside while serve.path is valid
        {
            "repos": [
                {
                    "name": "beta",
                    "sync": {"path": "/mnt/outside/beta-sync", "env": {}},
                    "serve": {"mode": "default", "path": "/srv/mirror/beta"},
                }
            ]
        },
        # Separate serve.path outside while sync.path is valid
        {
            "repos": [
                {
                    "name": "beta",
                    "sync": {"path": "/srv/mirror/beta-sync", "env": {}},
                    "serve": {"mode": "default", "path": "/mnt/outside/beta"},
                }
            ]
        },
        # Outside sync.env.tmp_path
        {
            "repos": [
                {
                    "name": "alhp",
                    "sync": {
                        "path": None,
                        "env": {"tmp_path": "/mnt/outside/tmp"},
                    },
                    "serve": {"mode": "rsync_gateway", "path": None},
                }
            ]
        },
    ],
)
def test_validate_config_storage_paths_rejects_resolved_toml_outside_paths(bad_cfg):
    with pytest.raises(ValueError, match="/srv/mirror"):
        validate_config_storage_paths("test-site", bad_cfg, "/srv/mirror")


def test_local_repository_dirs_resolved_kdl_preserves_serve_vs_sync_path():
    repos = [
        {
            "name": "beta",
            "sync": {"path": "/srv/mirror/sync-only-dir/beta"},
            "serve": {"mode": "default", "path": "/srv/mirror/public-dir/beta"},
        },
        {
            "name": "git/linux.git",
            "sync": {"path": "/srv/mirror/git/linux.git"},
            "serve": {"mode": "git", "path": "/srv/mirror/git/linux.git"},
        },
        {
            "name": "disabled-unified",
            "sync": {"path": "/srv/mirror/disabled-unified"},
            "serve": {
                "mode": "default",
                "unified": "disable",
                "path": "/srv/mirror/disabled-unified",
            },
        },
        {
            "name": "gateway-repo",
            "sync": {"path": "/srv/mirror/gateway-repo"},
            "serve": {"mode": "rsync_gateway", "path": "/srv/mirror/gateway-repo"},
        },
    ]
    assert local_repository_dirs(repos, "/srv/mirror") == [
        "disabled-unified",
        "git",
        "public-dir",
    ]


def test_caddy_gen_resolved_toml_preserves_separate_serve_and_sync_values():
    caddy_gen = _load_caddy_gen_module()

    # Separate sync.path vs serve.path
    repo = caddy_gen.dict_to_repo(
        {
            "name": "beta",
            "sync": {
                "path": "/srv/mirror/sync-stage/beta",
                "env": {"target": "git@example.org:beta.git"},
            },
            "serve": {
                "mode": "default",
                "path": "/srv/mirror/public/beta",
                "show_hidden": False,
                "extra_directives": ["header X-Test 1"],
            },
        },
        yadex_addr="yadex:8880",
        storage_container_dir="/srv/mirror",
    )
    assert isinstance(repo, FileServerRepo)
    assert repo.path == "/srv/mirror/public/beta"
    # Non-standard real_root (`/srv/mirror/public` != `/srv/mirror`) must not
    # delegate to yadex rooted at `/srv/mirror`.
    assert repo.yadex_addr is None
    assert not repo.can_consolidate("/srv/mirror")

    # Separate sync.env.target vs serve.target
    redir = caddy_gen.dict_to_repo(
        {
            "name": "gamma",
            "sync": {
                "type": "shell_script",
                "env": {"target": "git@internal:gamma.git"},
            },
            "serve": {
                "mode": "redir",
                "target": "https://upstream.example.org/gamma",
                "extra_directives": [],
            },
        }
    )
    assert isinstance(redir, RedirRepo)
    assert redir.target == "https://upstream.example.org/gamma"

    # subdomain=None must not emit a subdomain outer block; explicit subdomain must.
    outer_nodes, _, _, _, _ = caddy_gen.gen_repos(
        "mirror.sjtu.edu.cn",
        [
            {
                "name": "no-sub",
                "sync": {"path": "/srv/mirror/no-sub"},
                "serve": {
                    "mode": "default",
                    "path": "/srv/mirror/no-sub",
                    "subdomain": None,
                    "no_redir_http": False,
                    "no_direct_serve": False,
                },
            },
            {
                "name": "with-sub",
                "sync": {"path": "/srv/mirror/with-sub"},
                "serve": {
                    "mode": "default",
                    "path": "/srv/mirror/with-sub",
                    "subdomain": "sub.sjtu.edu.cn",
                    "no_redir_http": False,
                    "no_direct_serve": False,
                },
            },
        ],
        True,
        "siyuan",
    )
    assert len(outer_nodes) == 1
    assert outer_nodes[0].name == "sub.sjtu.edu.cn"


def test_caddy_gen_rewrite_config_resolved_toml_roundtrip():
    caddy_gen = _load_caddy_gen_module()
    bases = {"siyuan": ["mirror.sjtu.edu.cn"], "zhiyuan": ["mirrors.sjtug.sjtu.edu.cn"]}

    rewritten_default = caddy_gen.rewrite_config(
        {
            "name": "alpine",
            "serve": {"mode": "default", "path": "/srv/mirror/alpine", "unified": ""},
        },
        "siyuan",
        bases_map=bases,
    )
    assert rewritten_default == {
        "name": "alpine",
        "serve": {"mode": "redir", "target": "https://mirror.sjtu.edu.cn/alpine"},
    }
    assert isinstance(caddy_gen.dict_to_repo(rewritten_default), RedirRepo)

    rewritten_proxy = caddy_gen.rewrite_config(
        {
            "name": "pypi",
            "serve": {"mode": "mirror_intel", "unified": "proxy"},
        },
        "siyuan",
        bases_map=bases,
    )
    assert rewritten_proxy == {
        "name": "pypi",
        "serve": {
            "mode": "proxy",
            "proxy_to": "mirror.sjtu.edu.cn",
            "strip_prefix": False,
        },
    }
    assert isinstance(caddy_gen.dict_to_repo(rewritten_proxy), ProxyRepo)

    assert (
        caddy_gen.rewrite_config(
            {"name": ".mirrorz", "serve": {"mode": "ignore"}},
            "siyuan",
            bases_map=bases,
        )
        is None
    )


def test_caddy_gen_run_spec_uses_sisyphus_schema(tmp_path: Path):
    caddy_gen = _load_caddy_gen_module()

    templates_kdl = tmp_path / "templates.kdl"
    templates_kdl.write_text(
        """
template "static" {
    sync external
    serve default path="/srv/mirror/{name}"
}
""",
        encoding="utf-8",
    )

    def _make_spec(kdl_path: Path, templates: Path | None = None) -> Path:
        spec_path = tmp_path / f"{kdl_path.stem}.spec.json"
        spec: dict = {
            "site": "siyuan",
            "site_order": ["siyuan"],
            "storage_container_dir": "/srv/mirror",
            "sites": {
                "siyuan": {
                    "bases": ["mirror.sjtu.edu.cn"],
                    "config": str(kdl_path),
                }
            },
            "global_nodes": ["email test@example.org"],
            "site_hooks": {"before_common": {}, "after_common": {}},
            "upstreams": {"yadex": "yadex:8880"},
        }
        if templates is not None:
            spec["templates"] = str(templates)
        spec_path.write_text(json.dumps(spec), encoding="utf-8")
        return spec_path

    bad_kdl = tmp_path / "bad.kdl"
    bad_kdl.write_text(
        """
template "unused" {
    sync script="/opt/mirror-workers/bin/rsync" interval="1h" path="/mnt/outside/unused"
}

(static)repo "alpine"
""",
        encoding="utf-8",
    )
    with pytest.raises(ValueError, match="/srv/mirror"):
        caddy_gen.run_spec(
            str(_make_spec(bad_kdl, templates_kdl)), str(tmp_path / "out-bad")
        )

    good_kdl = tmp_path / "good.kdl"
    good_kdl.write_text(
        """
template "unused-ok" {
    sync script="/opt/mirror-workers/bin/rsync" interval="1h" path="/srv/mirror/unused"
}

repo "beta" {
    sync script="/opt/mirror-workers/bin/rsync" interval="1h" path="/srv/mirror/beta-sync"
    serve default path="/srv/mirror/beta"
}
""",
        encoding="utf-8",
    )
    out_good = tmp_path / "out-good"
    caddy_gen.run_spec(str(_make_spec(good_kdl, templates_kdl)), str(out_good))
    assert (out_good / "Caddyfile").is_file()
    caddyfile_text = (out_good / "Caddyfile").read_text(encoding="utf-8")
    assert "root /srv/mirror" in caddyfile_text
    assert "reverse_proxy yadex:8880" in caddyfile_text
    assert "@allow_sisyphus_summary" in caddyfile_text
    assert "path /sisyphus/v1/manager/summary" in caddyfile_text
    assert "@allow_lug_summary" in caddyfile_text
    assert "path /lug/v1/manager/summary" in caddyfile_text
    assert "respond 403" in caddyfile_text
    assert (out_good / "local-repositories.txt").read_text(encoding="utf-8") == "beta\n"


def test_dart_pub_proxies_only_to_mirror_intel_and_tracks_local_storage():
    caddy_gen = _load_caddy_gen_module()
    repo_cfg = {
        "name": "dart-pub",
        "sync": {"path": "/srv/mirror/dart-pub"},
        "serve": {"mode": "mirror_intel", "path": "/srv/mirror/dart-pub"},
    }
    repo = caddy_gen.dict_to_repo(repo_cfg)
    assert isinstance(repo, ProxyRepo)
    assert bandwidth_quota_path(repo) == "/dart-pub/*"
    rendered = str(Node("", repo.as_repo()))
    assert "handle /dart-pub/*" in rendered
    assert "reverse_proxy mirror-intel:8000" in rendered
    assert "file_server" not in rendered
    assert "dart_pub_archive" not in rendered
    assert local_repository_dirs([repo_cfg], "/srv/mirror") == ["dart-pub"]


def test_nested_file_server_under_proxy_repo_enables_local_gzip_and_precedes_proxy():
    caddy_gen = _load_caddy_gen_module()
    repos = [
        {
            "name": "homebrew-bottles",
            "sync": {},
            "serve": {"mode": "mirror_intel"},
        },
        {
            "name": "homebrew-bottles/api",
            "sync": {"path": "/srv/mirror/homebrew-bottles/api"},
            "serve": {"mode": "default", "path": "/srv/mirror/homebrew-bottles/api"},
        },
    ]
    _, _, https_nodes, _, _ = caddy_gen.gen_repos(
        "mirror.sjtu.edu.cn", repos, True, "siyuan"
    )
    rendered = str(Node("", https_nodes))
    assert "not path /homebrew-bottles/*" in rendered
    assert "@static_repos path /homebrew-bottles/api/*" in rendered
    assert "@static_force_gzip path /homebrew-bottles/api/*" in rendered
    assert "encode @static_force_gzip gzip zstd" in rendered
    assert "reverse_proxy yadex:8880" in rendered
    assert "@proxy_mirror_intel_8000 path /homebrew-bottles/*" in rendered
    # Static sub-path handler must appear before the parent proxy handler.
    assert rendered.index("handle @static_repos") < rendered.index(
        "handle @proxy_mirror_intel_8000"
    )
    assert local_repository_dirs(repos, "/srv/mirror") == ["homebrew-bottles"]


def test_git_repos_consolidate_include_git_index_and_dot_git_alias():
    caddy_gen = _load_caddy_gen_module()
    repos = [
        {
            "name": "git/linux.git",
            "sync": {"path": "/srv/mirror/git/linux.git"},
            "serve": {"mode": "git", "path": "/srv/mirror/git/linux.git"},
        },
        {
            "name": "git/lean4-packages/aesop",
            "sync": {"path": "/srv/mirror/git/lean4-packages/aesop.git"},
            "serve": {
                "mode": "git",
                "path": "/srv/mirror/git/lean4-packages/aesop.git",
            },
        },
        {
            "name": "crates.io-index",
            "sync": {"path": "/srv/mirror/git/crates.io-index"},
            "serve": {"mode": "default", "path": "/srv/mirror/git/crates.io-index"},
        },
    ]
    _, _, https_nodes, _, quota_paths = caddy_gen.gen_repos(
        "mirror.sjtu.edu.cn", repos, True, "siyuan"
    )
    rendered = str(Node("", https_nodes))
    assert (
        "@proxy_git_backend_slash path /git /git/linux.git "
        "/git/lean4-packages/aesop /git/lean4-packages/aesop.git" in rendered
    )
    assert (
        "@proxy_git_backend path /git/ /git/linux.git/* "
        "/git/lean4-packages/aesop/* /git/lean4-packages/aesop.git/*" in rendered
    )
    assert "handle @proxy_git_backend {\n\treverse_proxy git-backend\n}" in rendered
    assert "/git/lean4-packages/aesop.git/*" in quota_paths
    # crates.io-index has real_root `/srv/mirror/git` != `/srv/mirror` and stays standalone with browse limit.
    assert "handle /crates.io-index/*" in rendered
    assert "root /srv/mirror/git" in rendered
    assert "file_limit 1000" in rendered


def test_file_server_extra_directives_are_route_siblings() -> None:
    repo_yadex = FileServerRepo(
        name="crates.io-index",
        path="/srv/mirror/crates.io-index",
        extra_directives=[
            Node('header Cache-Control "public, max-age=60"'),
            Node(
                'header /crates.io-index/config.json Cache-Control "public, max-age=3600"'
            ),
        ],
        yadex_addr="yadex:8880",
    )
    rendered_yadex = str(Node("", repo_yadex.as_repo()))
    assert (
        'header Cache-Control "public, max-age=60"\n'
        '\t\theader /crates.io-index/config.json Cache-Control "public, max-age=3600"\n'
        "\t\tfile_server {\n"
        "\t\t\troot /srv/mirror\n"
        "\t\t\thide .*\n"
        "\t\t\tpass_thru\n"
        "\t\t}"
    ) in rendered_yadex

    repo_plain = FileServerRepo(
        name="crates.io-index",
        path="/srv/mirror/crates.io-index",
        extra_directives=[Node('header Cache-Control "public, max-age=60"')],
    )
    rendered_plain = str(Node("", repo_plain.as_repo()))
    assert (
        "handle /crates.io-index/* {\n"
        '\theader Cache-Control "public, max-age=60"\n'
        "\tfile_server {"
    ) in rendered_plain


def test_mirror_id_header_custom_and_disabled() -> None:
    caddy_gen = _load_caddy_gen_module()
    cfg = {
        "repos": [
            {
                "name": "alpine",
                "sync": {"path": "/srv/mirror/alpine"},
                "serve": {"mode": "default", "path": "/srv/mirror/alpine"},
            }
        ]
    }
    custom_caddyfile, _, _ = caddy_gen.generate_site_artifacts(
        "example",
        ["mirror.example.org"],
        cfg,
        ["alpine"],
        [Node("email ops@example.org")],
        mirror_id_header="x-mirror-id",
    )
    assert "header * x-mirror-id example" in custom_caddyfile
    assert "x-sjtug-mirror-id" not in custom_caddyfile

    disabled_caddyfile, _, _ = caddy_gen.generate_site_artifacts(
        "example",
        ["mirror.example.org"],
        cfg,
        ["alpine"],
        [Node("email ops@example.org")],
        mirror_id_header=None,
    )
    assert "x-mirror-id" not in disabled_caddyfile
    assert "x-sjtug-mirror-id" not in disabled_caddyfile
