#!/usr/bin/env python3
"""Self-rotate the SJTU GitLab PAT inside secrets/mirrors/git-credentials.sops."""

from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass
from datetime import date, timedelta
from pathlib import Path
from urllib.error import HTTPError, URLError
from urllib.parse import SplitResult, quote, unquote, urlsplit, urlunsplit
from urllib.request import Request, urlopen

DEFAULT_SOPS_FILE = Path("secrets/mirrors/git-credentials.sops")
DEFAULT_HOST = "git.sjtu.edu.cn"
DEFAULT_EXPIRES_IN_DAYS = 90
MIN_EXPIRES_IN_DAYS = 1
MAX_EXPIRES_IN_DAYS = 365
ROTATABLE_SCOPES = frozenset({"api", "self_rotate"})


@dataclass(frozen=True)
class CredentialEntry:
    """Single parsed git credential line from a git-credentials file."""

    line_index: int
    parsed: SplitResult
    username: str
    token: str


class RotationError(RuntimeError):
    """Raised when credential parsing, API rotation, or SOPS re-encryption fails."""


def _find_credential_entry(lines: list[str], target_host: str) -> CredentialEntry:
    matches: list[CredentialEntry] = []
    for idx, line in enumerate(lines):
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        parsed = urlsplit(stripped)
        if parsed.scheme not in {"http", "https"} or parsed.hostname != target_host:
            continue
        if not parsed.username or parsed.password is None or parsed.password == "":
            raise RotationError(
                f"Credential line {idx + 1} for host {target_host!r} is missing username or token."
            )
        matches.append(
            CredentialEntry(
                line_index=idx,
                parsed=parsed,
                username=unquote(parsed.username),
                token=unquote(parsed.password),
            )
        )

    if not matches:
        raise RotationError(f"No credential entry found for host {target_host!r}.")
    if len(matches) > 1:
        raise RotationError(
            f"Found {len(matches)} credential entries for host {target_host!r}; expected exactly 1."
        )
    return matches[0]


def rewrite_credentials_text(
    text: str, target_host: str, new_token: str
) -> tuple[str, CredentialEntry]:
    """Return updated git-credentials content with the matching host's token replaced."""
    if not new_token or any(ch in new_token for ch in ("\r", "\n")):
        raise RotationError("Rotated token is empty or contains newline characters.")

    lines = text.splitlines(keepends=True)
    entry = _find_credential_entry(lines, target_host)

    original_line = lines[entry.line_index]
    line_ending = ""
    if original_line.endswith("\r\n"):
        line_ending = "\r\n"
    elif original_line.endswith("\n"):
        line_ending = "\n"

    parsed = entry.parsed
    host_port = parsed.hostname or ""
    if ":" in host_port and not host_port.startswith("["):
        host_port = f"[{host_port}]"
    if parsed.port is not None:
        host_port = f"{host_port}:{parsed.port}"

    encoded_user = quote(entry.username, safe="")
    encoded_token = quote(new_token, safe="")
    netloc = f"{encoded_user}:{encoded_token}@{host_port}"
    rebuilt = urlunsplit(parsed._replace(netloc=netloc))
    lines[entry.line_index] = f"{rebuilt}{line_ending}"
    return "".join(lines), entry


def resolve_expires_at(
    expires_at: str | None, expires_in_days: int | None, today: date | None = None
) -> str:
    """Resolve and validate target ISO expiration date."""
    ref_today = today or date.today()
    if expires_at is not None:
        try:
            target = date.fromisoformat(expires_at)
        except ValueError as exc:
            raise RotationError(
                f"Invalid --expires-at date {expires_at!r}: expected YYYY-MM-DD."
            ) from exc
        if target <= ref_today:
            raise RotationError(
                f"--expires-at {target.isoformat()} must be in the future (after {ref_today.isoformat()})."
            )
        delta_days = (target - ref_today).days
        if delta_days > MAX_EXPIRES_IN_DAYS:
            raise RotationError(
                f"--expires-at {target.isoformat()} exceeds {MAX_EXPIRES_IN_DAYS} days from today ({delta_days} days)."
            )
        return target.isoformat()

    days = DEFAULT_EXPIRES_IN_DAYS if expires_in_days is None else expires_in_days
    if not (MIN_EXPIRES_IN_DAYS <= days <= MAX_EXPIRES_IN_DAYS):
        raise RotationError(
            f"--expires-in-days must be between {MIN_EXPIRES_IN_DAYS} and {MAX_EXPIRES_IN_DAYS} (got {days})."
        )
    return (ref_today + timedelta(days=days)).isoformat()


def _resolve_sops_bin(sops_bin: str) -> str:
    if os.sep in sops_bin or (os.altsep and os.altsep in sops_bin):
        return sops_bin
    resolved = shutil.which(sops_bin)
    if not resolved:
        raise RotationError(f"Unable to locate sops binary {sops_bin!r} on PATH.")
    return resolved


def _sops_decrypt(sops_bin: str, sops_file: Path) -> bytes:
    proc = subprocess.run(
        [
            sops_bin,
            "decrypt",
            "--input-type",
            "binary",
            "--output-type",
            "binary",
            str(sops_file),
        ],
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RotationError(f"sops decrypt failed ({proc.returncode}): {err}")
    return proc.stdout


def _sops_encrypt(sops_bin: str, sops_file: Path, plaintext: bytes) -> bytes:
    proc = subprocess.run(
        [
            sops_bin,
            "encrypt",
            "--input-type",
            "binary",
            "--output-type",
            "binary",
            "--filename-override",
            str(sops_file),
        ],
        input=plaintext,
        capture_output=True,
        check=False,
    )
    if proc.returncode != 0:
        err = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RotationError(f"sops encrypt failed ({proc.returncode}): {err}")
    return proc.stdout


def _atomic_write(target: Path, data: bytes) -> None:
    mode = 0o644
    if target.exists():
        mode = target.stat().st_mode & 0o777
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{target.name}.tmp-", dir=str(target.parent)
    )
    tmp_path = Path(tmp_name)
    try:
        with os.fdopen(fd, "wb") as fp:
            fp.write(data)
            fp.flush()
            os.fsync(fp.fileno())
        os.chmod(tmp_path, mode)
        os.replace(tmp_path, target)
    except Exception:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
        raise


def _write_recovery_file(plaintext: bytes) -> Path:
    fd, path_str = tempfile.mkstemp(prefix="git-credentials-recovery-", suffix=".txt")
    recovery_path = Path(path_str)
    with os.fdopen(fd, "wb") as fp:
        fp.write(plaintext)
        fp.flush()
        os.fsync(fp.fileno())
    os.chmod(recovery_path, 0o600)
    return recovery_path


def _gitlab_api_request(
    *,
    method: str,
    url: str,
    token: str,
    timeout: float,
    payload: dict[str, object] | None = None,
) -> dict[str, object]:
    body = json.dumps(payload).encode("utf-8") if payload is not None else None
    headers = {
        "Accept": "application/json",
        "PRIVATE-TOKEN": token,
    }
    if body is not None:
        headers["Content-Type"] = "application/json"

    req = Request(url, data=body, headers=headers, method=method)
    try:
        with urlopen(req, timeout=timeout) as resp:
            raw = resp.read().decode("utf-8")
    except HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="replace")
        raise RotationError(
            f"GitLab API {method} {url} failed with HTTP {exc.code}: {err_body[:300]}"
        ) from exc
    except URLError as exc:
        raise RotationError(
            f"GitLab API {method} {url} network error: {exc.reason}"
        ) from exc

    try:
        data = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise RotationError(
            f"GitLab API {method} {url} returned invalid JSON."
        ) from exc
    if not isinstance(data, dict):
        raise RotationError(f"GitLab API {method} {url} returned non-object JSON.")
    return data


def _validate_self_token(meta: dict[str, object]) -> None:
    if meta.get("revoked") is True:
        raise RotationError("Current GitLab token is already revoked.")
    if meta.get("active") is False:
        raise RotationError("Current GitLab token is inactive.")
    raw_scopes = meta.get("scopes")
    if not isinstance(raw_scopes, list):
        raise RotationError(
            "GitLab /personal_access_tokens/self response missing scopes list."
        )
    scopes = {str(s) for s in raw_scopes}
    if not (scopes & ROTATABLE_SCOPES):
        raise RotationError(
            f"Token scopes {sorted(scopes)} lack 'self_rotate' or 'api'; refusing to rotate."
        )


def _format_metadata(meta: dict[str, object]) -> str:
    return (
        f"id={meta.get('id')} name={meta.get('name')!r} active={meta.get('active')} "
        f"revoked={meta.get('revoked')} expires_at={meta.get('expires_at')} scopes={meta.get('scopes')}"
    )


def rotate_gitlab_credentials(
    *,
    sops_file: Path,
    host: str,
    expires_at: str | None,
    expires_in_days: int | None,
    dry_run: bool,
    timeout: float,
    sops_bin: str = "sops",
    urlopen_fn=None,
) -> int:
    """Inspect and optionally self-rotate the GitLab token stored in sops_file."""
    del urlopen_fn  # reserved only if needed; API calls go through _gitlab_api_request
    if not sops_file.is_file():
        raise RotationError(f"SOPS file does not exist: {sops_file}")

    target_expiry = resolve_expires_at(expires_at, expires_in_days)
    resolved_sops = _resolve_sops_bin(sops_bin)
    plaintext_bytes = _sops_decrypt(resolved_sops, sops_file)
    plaintext = plaintext_bytes.decode("utf-8")

    lines = plaintext.splitlines(keepends=True)
    entry = _find_credential_entry(lines, host)

    base_api = f"https://{host}/api/v4/personal_access_tokens/self"
    self_meta = _gitlab_api_request(
        method="GET",
        url=base_api,
        token=entry.token,
        timeout=timeout,
    )
    _validate_self_token(self_meta)

    if dry_run:
        print(
            f"[dry-run] {sops_file} ({host}): {_format_metadata(self_meta)}; "
            f"planned expires_at={target_expiry}"
        )
        return 0

    rotated = _gitlab_api_request(
        method="POST",
        url=f"{base_api}/rotate",
        token=entry.token,
        timeout=timeout,
        payload={"expires_at": target_expiry},
    )
    new_token = rotated.get("token")
    if not isinstance(new_token, str) or not new_token:
        raise RotationError("GitLab /rotate response did not contain a new token.")
    if new_token == entry.token:
        raise RotationError(
            "GitLab /rotate returned the same token; aborting file update."
        )

    updated_text, _ = rewrite_credentials_text(plaintext, host, new_token)
    updated_bytes = updated_text.encode("utf-8")

    try:
        encrypted = _sops_encrypt(resolved_sops, sops_file, updated_bytes)
        _atomic_write(sops_file, encrypted)
    except Exception as exc:
        recovery_path = _write_recovery_file(updated_bytes)
        raise RotationError(
            f"GitLab rotated the token on {host}, so the previous token is now revoked, "
            f"but updating {sops_file} failed ({exc}).\n"
            f"Plaintext credentials saved with mode 0600 at: {recovery_path}\n"
            f"Recover manually with:\n"
            f"  sops encrypt --input-type binary --output-type binary "
            f"--filename-override {sops_file} {recovery_path} > {sops_file} && rm -f {recovery_path}"
        ) from exc

    print(f"Rotated {sops_file} ({host}): {_format_metadata(rotated)}")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Self-rotate the SJTU GitLab Personal Access Token in secrets/mirrors/git-credentials.sops."
    )
    parser.add_argument(
        "--sops-file",
        type=Path,
        default=DEFAULT_SOPS_FILE,
        help=f"Path to SOPS binary git-credentials file (default: {DEFAULT_SOPS_FILE}).",
    )
    parser.add_argument(
        "--host",
        default=DEFAULT_HOST,
        help=f"GitLab hostname to match inside git-credentials (default: {DEFAULT_HOST}).",
    )
    expiry_group = parser.add_mutually_exclusive_group()
    expiry_group.add_argument(
        "--expires-in-days",
        type=int,
        default=None,
        help=f"Lifetime in days from today for rotated token (1..{MAX_EXPIRES_IN_DAYS}, default: {DEFAULT_EXPIRES_IN_DAYS}).",
    )
    expiry_group.add_argument(
        "--expires-at",
        default=None,
        help="Explicit ISO expiration date (YYYY-MM-DD) for rotated token.",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Decrypt in memory and inspect current token metadata without rotating or modifying files.",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=30.0,
        help="HTTP timeout in seconds (default: 30.0).",
    )
    parser.add_argument(
        "--sops-bin",
        default="sops",
        help="Path or command name for the sops binary (default: sops).",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return rotate_gitlab_credentials(
            sops_file=args.sops_file,
            host=args.host,
            expires_at=args.expires_at,
            expires_in_days=args.expires_in_days,
            dry_run=args.dry_run,
            timeout=args.timeout,
            sops_bin=args.sops_bin,
        )
    except RotationError as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
