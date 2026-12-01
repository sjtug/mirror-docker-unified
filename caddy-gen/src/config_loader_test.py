from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Any

import pytest

pytest.importorskip("sisyphus_schema", exc_type=ModuleNotFoundError)

from config_loader import ConfigError, load_config, loads_config
from storage import validate_config_storage_paths


def _find_shared_fixtures_dir() -> Path | None:
    env_dir = os.environ.get("SISYPHUS_SCHEMA_FIXTURES_DIR")
    if env_dir:
        return Path(env_dir)
    parents = Path(__file__).resolve().parents
    if len(parents) > 3:
        return parents[3] / "sisyphus" / "tests" / "fixtures" / "config"
    return None


SHARED_FIXTURES_DIR = _find_shared_fixtures_dir()


def _write_toml(tmp_path: Path, text: str, name: str = "config.toml") -> Path:
    path = tmp_path / name
    path.write_text(text, encoding="utf-8")
    return path


def _assert_subset_equal(path: str, expected: Any, actual: Any) -> None:
    if isinstance(expected, dict):
        assert isinstance(actual, dict), f"{path}: expected dict, got {type(actual)}"
        for key, exp_val in expected.items():
            assert key in actual, f"{path}.{key}: missing key"
            _assert_subset_equal(f"{path}.{key}", exp_val, actual[key])
        return
    if isinstance(expected, list):
        assert isinstance(actual, list), f"{path}: expected list, got {type(actual)}"
        assert len(actual) == len(expected), f"{path}: length mismatch"
        for idx, (exp_item, act_item) in enumerate(zip(expected, actual)):
            _assert_subset_equal(f"{path}[{idx}]", exp_item, act_item)
        return
    assert type(actual) is type(expected) and actual == expected, (
        f"{path}: expected {expected!r} ({type(expected).__name__}), "
        f"got {actual!r} ({type(actual).__name__})"
    )


def test_config_error_is_value_error_and_missing_file_raises_fnf(
    tmp_path: Path,
) -> None:
    assert issubclass(ConfigError, ValueError)
    with pytest.raises(FileNotFoundError):
        load_config(tmp_path / "does-not-exist.toml")


def test_load_config_accepts_str_and_path(tmp_path: Path) -> None:
    cfg_path = _write_toml(
        tmp_path,
        """
[repos.ext.sync]
type = "external"
""",
    )
    from_path = load_config(cfg_path)
    from_str = load_config(str(cfg_path))
    assert from_path == from_str
    assert from_path["repos"][0]["name"] == "ext"


def test_full_resolution_and_shallow_env_merge(tmp_path: Path) -> None:
    cfg_path = _write_toml(
        tmp_path,
        """
log_level = "debug"

[scheduler]
poll_interval = "15s"
concurrent_limit = 8
checkpoint = "/data/checkpoint.json"

[metrics]
listen = ["127.0.0.1:9090", "[::1]:9090"]

[api.public]
listen = ":7001"

[api.admin]
unix_socket = "/run/sisyphus/admin.sock"

[executor]
backend = "systemd"

[executor.systemd]
unit_template = "sisyphus-sync@.service"
slice = "sisyphus-sync.slice"
stop_on_exit = true
record_missing_grace = "45s"

[defaults.sync]
type = "shell_script"
retry = 5
retry_interval = "1min"
rlimit_mem = "1GiB"

[defaults.sync.env]
shared = "from-default"
override_p1 = "from-default"
override_p2 = "from-default"
override_repo = "from-default"
keep = 2
ratio = 0.75
flag_default = true

[defaults.serve]
unified = "disable"
extra_directives = ["header X-Default 1"]

[presets.sync.p1]
script = "/worker-script/p1.sh"
interval = "1h"
path = "/srv/mirror/from-p1"

[presets.sync.p1.env]
override_p1 = "from-p1"
override_p2 = "from-p1"
from_p1_only = "p1"

[presets.sync.p2]
script = "/worker-script/p2.sh"
retry = 3

[presets.sync.p2.env]
override_p2 = "from-p2"
override_repo = "from-p2"
from_p2_only = 42

[presets.serve.s1]
mode = "rsync_gateway"
s3_bucket = "bucket-a"
no_redir_http = true
extra_directives = ["header X-S1 1"]

[presets.serve.s2]
s3_bucket = "bucket-b"
subdomain = "sub.example.com"

[repos.alpha]
hidden = true

[repos.alpha.sync]
presets = ["p1", "p2"]
source = "rsync://example.com/alpha/"

[repos.alpha.sync.env]
override_repo = "from-repo"
partial = 5

[repos.alpha.serve]
presets = ["s1", "s2"]

[repos.alpha.mirrorz]
url = "/alpha-custom"
link_to = "beta"

[repos.beta]
disabled = true

[repos.beta.sync]
type = "external"
path = "/srv/mirror/beta-sync"

[repos.beta.serve]
mode = "default"
path = "/srv/mirror/beta-public"
""",
    )

    cfg = load_config(cfg_path)
    assert cfg["log_level"] == "debug"
    assert cfg["scheduler"] == {
        "poll_interval": "15s",
        "concurrent_limit": 8,
        "checkpoint": "/data/checkpoint.json",
    }
    assert cfg["metrics"] == {"listen": ["127.0.0.1:9090", "[::1]:9090"]}
    assert cfg["api"] == {
        "public": {"listen": [":7001"]},
        "admin": {"listen": [], "unix_socket": "/run/sisyphus/admin.sock"},
    }
    assert cfg["executor"]["backend"] == "systemd"
    assert cfg["executor"]["systemd"]["stop_on_exit"] is True
    assert cfg["executor"]["systemd"]["record_missing_grace"] == "45s"
    assert cfg["executor"]["systemd"]["runs_dir"] == "/data/runs"

    assert len(cfg["repos"]) == 2
    alpha, beta = cfg["repos"]

    assert alpha["name"] == "alpha"
    assert alpha["disabled"] is False
    assert alpha["hidden"] is True
    assert alpha["sync"] == {
        "type": "shell_script",
        "script": "/worker-script/p2.sh",
        "interval": "1h",
        "retry": 3,
        "retry_interval": "1min",
        "rlimit_mem": "1GiB",
        "source": "rsync://example.com/alpha/",
        "path": "/srv/mirror/from-p1",
        "env": {
            "shared": "from-default",
            "override_p1": "from-p1",
            "override_p2": "from-p2",
            "override_repo": "from-repo",
            "keep": 2,
            "ratio": 0.75,
            "flag_default": True,
            "from_p1_only": "p1",
            "from_p2_only": 42,
            "partial": 5,
        },
    }
    assert alpha["serve"] == {
        "mode": "rsync_gateway",
        "path": "/srv/mirror/from-p1",  # fallback to resolved sync.path
        "s3_bucket": "bucket-b",
        "target": None,
        "proxy_to": None,
        "strip_prefix": False,
        "show_hidden": False,
        "no_redir_http": True,
        "no_direct_serve": False,
        "subdomain": "sub.example.com",
        "unified": "disable",
        "extra_directives": ["header X-S1 1"],
    }
    assert alpha["mirrorz"] == {"url": "/alpha-custom", "link_to": "beta"}

    # Separate sync.path and serve.path are preserved independently.
    assert beta["name"] == "beta"
    assert beta["disabled"] is True
    assert beta["sync"]["type"] == "external"
    assert beta["sync"]["script"] is None
    assert beta["sync"]["interval"] is None
    assert beta["sync"]["path"] == "/srv/mirror/beta-sync"
    assert beta["serve"]["path"] == "/srv/mirror/beta-public"
    assert beta["serve"]["extra_directives"] == ["header X-Default 1"]

    # Mutating one resolved repo must not affect another resolved repo.
    alpha["sync"]["env"]["shared"] = "mutated"
    alpha["serve"]["extra_directives"].append("mutated")
    assert beta["sync"]["env"]["shared"] == "from-default"
    assert beta["serve"]["extra_directives"] == ["header X-Default 1"]


def test_false_and_empty_values_are_distinguished_from_absence() -> None:
    cfg = loads_config(
        """
[metrics]
listen = []

[api.admin]
unix_socket = "/run/sisyphus/admin.sock"

[defaults.sync]
type = "shell_script"
script = "/worker-script/default.sh"
interval = "10min"
retry = 5
retry_interval = "1min"

[defaults.sync.env]
use_proxy = true
keep_true = true
preset_false_kept = true

[defaults.serve]
no_redir_http = true
no_direct_serve = true
strip_prefix = true
show_hidden = "/anthon/.repotest"
unified = "disable"
extra_directives = ["header X-Default 1"]

[presets.sync.turn_off]
[presets.sync.turn_off.env]
preset_false_kept = false

[presets.sync.touch_nothing]
[presets.sync.touch_nothing.env]
unrelated = "x"

[presets.serve.override_show_hidden_true]
show_hidden = true

[repos.explicit-false.sync]
presets = ["turn_off", "touch_nothing"]
retry = 0
retry_interval = "0s"

[repos.explicit-false.sync.env]
use_proxy = false

[repos.explicit-false.serve]
presets = ["override_show_hidden_true"]
no_redir_http = false
no_direct_serve = false
strip_prefix = false
show_hidden = false
unified = ""
extra_directives = []

[repos.absent-inherits]
"""
    )

    assert cfg["metrics"]["listen"] == []
    assert cfg["api"]["public"]["listen"] == []
    assert cfg["api"]["admin"]["unix_socket"] == "/run/sisyphus/admin.sock"

    explicit_false, absent_inherits = cfg["repos"]

    assert explicit_false["sync"]["retry"] == 0
    assert explicit_false["sync"]["retry_interval"] == "0s"
    assert explicit_false["sync"]["env"]["use_proxy"] is False
    assert explicit_false["sync"]["env"]["keep_true"] is True
    assert explicit_false["sync"]["env"]["preset_false_kept"] is False

    assert explicit_false["serve"]["no_redir_http"] is False
    assert explicit_false["serve"]["no_direct_serve"] is False
    assert explicit_false["serve"]["strip_prefix"] is False
    assert explicit_false["serve"]["show_hidden"] is False
    assert explicit_false["serve"]["unified"] == ""
    assert explicit_false["serve"]["extra_directives"] == []

    assert absent_inherits["sync"]["retry"] == 5
    assert absent_inherits["sync"]["env"]["use_proxy"] is True
    assert absent_inherits["serve"]["no_redir_http"] is True
    assert absent_inherits["serve"]["no_direct_serve"] is True
    assert absent_inherits["serve"]["strip_prefix"] is True
    assert absent_inherits["serve"]["show_hidden"] == "/anthon/.repotest"
    assert absent_inherits["serve"]["unified"] == "disable"
    assert absent_inherits["serve"]["extra_directives"] == ["header X-Default 1"]


def test_serve_path_fallback_and_precedence() -> None:
    cfg = loads_config(
        """
[defaults.sync]
type = "shell_script"
script = "/worker-script/default.sh"
interval = "10min"

[presets.serve.custom_path]
path = "/srv/mirror/from-serve-preset"

[repos.fallback-to-sync.sync]
path = "/srv/mirror/from-sync"

[repos.serve-preset-wins.sync]
path = "/srv/mirror/from-sync"
[repos.serve-preset-wins.serve]
presets = ["custom_path"]

[repos.serve-explicit-wins.sync]
path = "/srv/mirror/from-sync"
[repos.serve-explicit-wins.serve]
presets = ["custom_path"]
path = "/srv/mirror/from-serve-explicit"

[repos.neither-path.sync]
type = "external"
[repos.neither-path.serve]
mode = "redir"
target = "https://example.com"
"""
    )

    by_name = {repo["name"]: repo for repo in cfg["repos"]}
    assert by_name["fallback-to-sync"]["serve"]["path"] == "/srv/mirror/from-sync"
    assert (
        by_name["serve-preset-wins"]["serve"]["path"] == "/srv/mirror/from-serve-preset"
    )
    assert (
        by_name["serve-explicit-wins"]["serve"]["path"]
        == "/srv/mirror/from-serve-explicit"
    )
    assert by_name["serve-explicit-wins"]["sync"]["path"] == "/srv/mirror/from-sync"
    assert by_name["neither-path"]["serve"]["path"] is None


def test_declared_storage_paths_include_unused_defaults_and_presets() -> None:
    cfg = loads_config(
        """
[defaults.sync]
path = "/srv/mirror/default-sync"

[defaults.sync.env]
tmp_path = "/srv/mirror/default-tmp"

[defaults.serve]
path = "/srv/mirror/default-serve"

[presets.sync.unused_sync]
path = "/mnt/outside-sync"

[presets.sync.unused_sync.env]
apt_mirror_path = "/mnt/outside-apt"
mirror_path = "/srv/mirror/ok-mirror"

[presets.serve.unused_serve]
path = "/mnt/outside-serve"

[repos.clean-repo.sync]
type = "external"
path = "/srv/mirror/clean-repo"
[repos.clean-repo.serve]
mode = "default"
path = "/srv/mirror/clean-repo"
"""
    )

    declared = cfg["declared_storage_paths"]
    assert isinstance(declared, list)
    by_field = {entry["field"]: entry["path"] for entry in declared}
    assert by_field["defaults.sync.path"] == "/srv/mirror/default-sync"
    assert by_field["defaults.sync.env.tmp_path"] == "/srv/mirror/default-tmp"
    assert by_field["defaults.serve.path"] == "/srv/mirror/default-serve"
    assert by_field["presets.sync.unused_sync.path"] == "/mnt/outside-sync"
    assert (
        by_field["presets.sync.unused_sync.env.apt_mirror_path"] == "/mnt/outside-apt"
    )
    assert (
        by_field["presets.sync.unused_sync.env.mirror_path"] == "/srv/mirror/ok-mirror"
    )
    assert by_field["presets.serve.unused_serve.path"] == "/mnt/outside-serve"
    assert by_field["repos.clean-repo.sync.path"] == "/srv/mirror/clean-repo"
    assert by_field["repos.clean-repo.serve.path"] == "/srv/mirror/clean-repo"

    # Storage validator must reject outside paths declared in unused presets.
    with pytest.raises(ValueError, match="/srv/mirror"):
        validate_config_storage_paths("test-site", cfg, "/srv/mirror")


def test_declared_storage_paths_accepts_valid_config() -> None:
    cfg = loads_config(
        """
[presets.sync.unused_ok]
path = "/srv/mirror/unused"
[presets.sync.unused_ok.env]
tmp_path = "/srv/mirror/tmp"

[repos.alpha.sync]
type = "external"
path = "/srv/mirror/alpha"
[repos.alpha.serve]
mode = "default"
"""
    )
    validate_config_storage_paths("test-site", cfg, "/srv/mirror")


def test_sync_type_inheritance_and_external_repos() -> None:
    cfg = loads_config(
        """
[presets.sync.sh]
type = "shell_script"
script = "/worker-script/a.sh"
interval = "10min"

[repos.inherited.sync]
presets = ["sh"]

[repos.ext.sync]
type = "external"
"""
    )
    inherited, ext = cfg["repos"]
    assert inherited["sync"]["type"] == "shell_script"
    assert ext["sync"]["type"] == "external"
    assert ext["sync"]["script"] is None
    assert ext["sync"]["interval"] is None


def test_systemd_time_spans_calendar_events_and_repo_order() -> None:
    cfg = loads_config(
        """
[scheduler]
poll_interval = "10s"

[executor.systemd]
record_missing_grace = "1min 30s"

[defaults.sync]
type = "shell_script"
retry_interval = "45s"

[repos."z/span".sync]
script = "/worker-script/a.sh"
interval = "6h"

[repos."a.cal".sync]
script = "/worker-script/b.sh"
interval = "daily UTC"

[repos.unitless-str.sync]
script = "/worker-script/c.sh"
interval = "3600"
retry_interval = "60"
"""
    )
    assert cfg["scheduler"]["poll_interval"] == "10s"
    assert cfg["executor"]["systemd"]["record_missing_grace"] == "1min 30s"
    assert [r["name"] for r in cfg["repos"]] == ["z/span", "a.cal", "unitless-str"]
    assert cfg["repos"][0]["sync"]["interval"] == "6h"
    assert cfg["repos"][0]["sync"]["retry_interval"] == "45s"
    assert cfg["repos"][1]["sync"]["interval"] == "*-*-* 00:00:00 UTC"
    assert cfg["repos"][2]["sync"]["interval"] == "1h"
    assert cfg["repos"][2]["sync"]["retry_interval"] == "1min"


def test_env_scalar_types_and_limits() -> None:
    i64_min = -(1 << 63)
    i64_max = (1 << 63) - 1
    u32_max = (1 << 32) - 1
    cfg = loads_config(
        f"""
[repos.scalars.sync]
type = "external"
retry = {u32_max}
[repos.scalars.sync.env]
b_true = true
b_false = false
i_min = {i64_min}
i_max = {i64_max}
f_val = 1.5
s_val = "hello"
_leading_underscore = "ok"
A_1 = 0
"""
    )
    assert cfg["repos"][0]["sync"]["retry"] == u32_max
    env = cfg["repos"][0]["sync"]["env"]
    assert env["b_true"] is True
    assert env["b_false"] is False
    assert env["i_min"] == i64_min
    assert env["i_max"] == i64_max
    assert env["f_val"] == 1.5
    assert env["s_val"] == "hello"


@pytest.mark.parametrize(
    "toml_text",
    [
        # Invalid TOML syntax
        "[scheduler]\npoll_interval = [unclosed\n",
        # Unknown and legacy fields at every schema level
        "unknown_top = 1\n",
        'interval = "10s"\n',
        "concurrent_limit = 5\n",
        'checkpoint = "/data/checkpoint.json"\n',
        'exporter_address = ":8081"\n',
        '[json_api]\naddress = ":7001"\n',
        "[scheduler]\nunknown_key = 1\n",
        "[metrics]\nunknown_key = 1\n",
        "[api]\nunknown_key = 1\n",
        "[api.public]\nunknown_key = 1\n",
        "[api.admin]\nunknown_key = 1\n",
        "[executor]\nunknown_key = 1\n",
        "[executor.systemd]\nunknown_key = 1\n",
        '[executor.systemd]\nmetrics_poll_interval = "15s"\n',
        "[defaults]\nunknown_key = 1\n",
        "[defaults.sync]\npresets = ['a']\n",
        "[defaults.serve]\npresets = ['a']\n",
        "[presets]\nunknown_key = 1\n",
        "[presets.sync.a]\npresets = ['b']\n",
        "[presets.serve.a]\npresets = ['b']\n",
        "[presets.sync.unused]\nbogus = 123\n",
        '[[repos]]\nname = "legacy"\n[repos.sync]\ntype = "external"\n',
        '[repos.r]\nname = "r"\n[repos.r.sync]\ntype = "external"\n',
        "[repos.r]\nunknown_repo_field = true\n[repos.r.sync]\ntype = 'external'\n",
        "[repos.r.sync]\ntype = 'external'\nfoo = 1\n",
        "[repos.r.sync]\ntype = 'external'\n[repos.r.serve]\nfoo = 1\n",
        "[repos.r.sync]\ntype = 'external'\n[repos.r.mirrorz]\nfoo = 1\n",
        # Unknown presets
        '[repos.a.sync]\npresets = ["missing"]\ntype = "external"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.serve]\npresets = ["missing"]\n',
        # Duplicate or blank repo names
        '[repos.dup.sync]\ntype = "external"\n[repos.dup.sync]\ntype = "external"\n',
        '[repos."   ".sync]\ntype = "external"\n',
        # Sync type & shell_script requirements
        '[repos.a.sync]\nscript = "/worker-script/a.sh"\ninterval = "10min"\n',
        '[repos.a.sync]\ntype = "shell_script"\ninterval = "10min"\n',
        '[repos.a.sync]\ntype = "shell_script"\nscript = "   "\ninterval = "10min"\n',
        '[repos.a.sync]\ntype = "shell_script"\nscript = "/worker-script/a.sh"\n',
        '[repos.a.sync]\ntype = "shell_script"\nscript = "/worker-script/a.sh"\ninterval = "0s"\n',
        '[repos.a.sync]\ntype = "shell_script"\nscript = "/worker-script/a.sh"\ninterval = 3600\n',
        '[repos.a.sync]\ntype = "shell_script"\nscript = "/worker-script/a.sh"\ninterval = "*/6:00"\n',
        '[scheduler]\npoll_interval = "daily"\n',
        '[scheduler]\npoll_interval = "0s"\n',
        "[scheduler]\npoll_interval = 10\n",
        '[executor.systemd]\nrecord_missing_grace = "0s"\n',
        "[executor.systemd]\nrecord_missing_grace = 30\n",
        '[defaults.sync]\nretry_interval = "daily"\n',
        "[defaults.sync]\nretry_interval = 60\n",
        '[repos.a.sync]\ntype = "rsync"\nscript = "/worker-script/a.sh"\ninterval = "10min"\n',
        # Invalid env values, identifiers, and reserved keys
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\narr = [1, 2]\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\ntbl = { a = 1 }\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\ndt = 2025-01-01T00:00:00Z\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\nd = 2025-01-01\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\nt = 12:34:56\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\nnan_v = nan\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\ninf_v = inf\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\nnul_v = "abc\\u0000def"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\n"1bad" = "x"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\n"bad-key" = "x"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\nname = "x"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\npath = "/srv/mirror/x"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\nsource = "https://example.com"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.sync.env]\nconfig_json = "{}"\n',
        # Invalid types, ranges, listen addrs, serve/systemd settings
        "[scheduler]\npoll_interval = true\n",
        "[scheduler]\nconcurrent_limit = false\n",
        '[scheduler]\ncheckpoint = ""\n',
        '[metrics]\nlisten = ""\n',
        '[api.public]\nlisten = ["  "]\n',
        "log_level = 4\n",
        'log_level = "verbose"\n',
        '[executor.systemd]\nslice = "sisyphus-sync.service"\n',
        '[executor.systemd]\nunit_template = "bad-template.service"\n',
        '[executor]\nbackend = "systemd"\n',
        f'[repos.a.sync]\ntype = "external"\nretry = {(1 << 32)}\n',
        '[repos.a.sync]\ntype = "external"\nrlimit_mem = "0MiB"\n',
        '[repos.a.sync]\ntype = "external"\nrlimit_mem = "not-a-size"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.serve]\nmode = "bogus"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.serve]\nunified = "invalid"\n',
        '[repos.a.sync]\ntype = "external"\n[repos.a.serve]\nshow_hidden = 123\n',
        (
            '[executor]\nbackend = "systemd"\n'
            '[executor.systemd]\nruns_dir = "/var/lib/sisyphus/runs"\n'
            f'[repos.{"a" * 248}.sync]\ntype = "external"\n'
        ),
    ],
)
def test_invalid_configs_raise_config_error(toml_text: str) -> None:
    with pytest.raises(ConfigError):
        loads_config(toml_text)


def test_load_config_invalid_toml_file_raises_config_error(tmp_path: Path) -> None:
    bad_file = _write_toml(
        tmp_path, "[scheduler]\npoll_interval = [unclosed\n", name="broken.toml"
    )
    with pytest.raises(ConfigError):
        load_config(bad_file)


def test_shared_contract_fixtures() -> None:
    if SHARED_FIXTURES_DIR is None or not SHARED_FIXTURES_DIR.is_dir():
        pytest.skip(f"shared fixtures not present at {SHARED_FIXTURES_DIR}")

    expected = json.loads(
        (SHARED_FIXTURES_DIR / "valid-overlay.expected.json").read_text(
            encoding="utf-8"
        )
    )
    actual = load_config(SHARED_FIXTURES_DIR / "valid-overlay.toml")
    _assert_subset_equal("$", expected, actual)

    invalid_files = sorted(SHARED_FIXTURES_DIR.glob("invalid*.toml"))
    assert invalid_files, f"no invalid*.toml fixtures found in {SHARED_FIXTURES_DIR}"
    for fixture_path in invalid_files:
        with pytest.raises(ConfigError):
            load_config(fixture_path)
