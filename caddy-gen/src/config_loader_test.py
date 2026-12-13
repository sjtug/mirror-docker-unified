from __future__ import annotations

from pathlib import Path

import pytest
from config_loader import ConfigError, load_config, load_configs, loads_config

REPO_ROOT = Path(__file__).resolve().parents[2]


def test_load_configs_merges_templates_and_repo_overrides(tmp_path: Path) -> None:
    templates = tmp_path / "templates.kdl"
    templates.write_text(
        """
defaults {
    sync max-attempts=5 retry-interval="1min"
}

template "rsync" {
    param "interval"
    param "source"
    sync script="/opt/mirror-workers/bin/rsync" \\
         interval="{interval}" source="{source}" path="/srv/mirror/{name}" timeout="6h"
}
""",
        encoding="utf-8",
    )
    site = tmp_path / "site.kdl"
    site.write_text(
        """
(rsync)repo "alpine" interval="4h" source="rsync://example.org/alpine/" {
    sync {
        args "--delete-excluded"
        env ignore_vanish=#true
    }
    serve no-redir-http=#true
}
""",
        encoding="utf-8",
    )

    cfg = load_configs([templates, site])
    assert len(cfg["repos"]) == 1
    repo = cfg["repos"][0]
    assert repo["name"] == "alpine"
    assert repo["sync"]["type"] == "command"
    assert repo["sync"]["script"] == "/opt/mirror-workers/bin/rsync"
    assert repo["sync"]["args"] == ["--delete-excluded"]
    assert repo["sync"]["path"] == "/srv/mirror/alpine"
    assert repo["sync"]["max_attempts"] == 5
    assert repo["sync"]["env"] == {"ignore_vanish": True}
    assert repo["serve"]["mode"] == "default"
    assert repo["serve"]["path"] == "/srv/mirror/alpine"
    assert repo["serve"]["no_redir_http"] is True


def test_invalid_kdl_raises_config_error(tmp_path: Path) -> None:
    with pytest.raises(ConfigError):
        loads_config('repo "broken" { sync script="/bin/true" }')  # missing interval

    bad_file = tmp_path / "broken.kdl"
    bad_file.write_text('repo "x" { unclosed\n', encoding="utf-8")
    with pytest.raises(ConfigError):
        load_config(bad_file)


@pytest.mark.parametrize("host", ["mirror-siyuan", "mirror-zhiyuan", "mirror-ftp"])
def test_fleet_kdl_catalogs_validate(host: str) -> None:
    templates = REPO_ROOT / "sisyphus" / "templates.kdl"
    catalog = REPO_ROOT / "hosts" / host / "config.kdl"
    if not templates.is_file() or not catalog.is_file():
        pytest.skip("fleet KDL catalogs not present in packaged test root")
    cfg = load_configs([templates, catalog])
    assert len(cfg["repos"]) > 0
