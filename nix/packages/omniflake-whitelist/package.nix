# Build-time pre-processed omniflake whitelist (ALL.txt).
#
# Uses the shared `mirror_workers.omniflake.normalize_whitelist` validator on
# `sisyphus/workers/share/omniflake/omniflake-whitelist.txt` so build-time and
# runtime share a single canonical allowlist parser.
{
  runCommand,
  python3,
  nixLib,
  whitelistFile ? nixLib.relativeToRoot "sisyphus/workers/share/omniflake/omniflake-whitelist.txt",
  workersPythonDir ? nixLib.relativeToRoot "sisyphus/workers/python",
}:
runCommand "omniflake-all.txt"
  {
    nativeBuildInputs = [ python3 ];
  }
  ''
    PYTHONPATH=${workersPythonDir} python3 - ${whitelistFile} "$out" <<'PY'
    import sys
    from pathlib import Path
    from mirror_workers.omniflake import normalize_whitelist, render_all_txt

    src = Path(sys.argv[1])
    dst = Path(sys.argv[2])
    entries = normalize_whitelist(src.read_text(encoding="utf-8"), strict_duplicates=True)
    if not entries:
        raise SystemExit("omniflake-whitelist: whitelist must not be empty")
    dst.write_bytes(render_all_txt(entries))
    PY
  ''
