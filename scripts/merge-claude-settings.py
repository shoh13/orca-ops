#!/usr/bin/env python3
"""Safely merge owner-managed keys into ~/.claude/settings.json without clobbering Orca or local keys."""

from __future__ import annotations

import argparse
import copy
from datetime import datetime, timezone
import difflib
import json
import os
from pathlib import Path
import re
import stat
import sys
from typing import Any
import urllib.parse

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_SOURCE = REPO_ROOT / "config/claude-settings.json"
DEFAULT_TARGET = Path.home() / ".claude/settings.json"
DEFAULT_BACKUP_DIR = Path.home() / ".local/state/orca-ops/settings-backups"

FORBIDDEN_EXACT_KEYS = frozenset(
    {
        "env",
        "headers",
        "mcpservers",
        "authorization",
        "apikey",
        "api_key",
        "secret",
        "secrets",
        "token",
        "tokens",
        "password",
        "passwd",
        "credential",
        "credentials",
        "privatekey",
        "private_key",
    }
)
FORBIDDEN_KEY_SUBSTRINGS = (
    "secret",
    "token",
    "password",
    "passwd",
    "apikey",
    "api_key",
    "credential",
    "authorization",
)
URL_RE = re.compile(r"(?:https?|wss?|ssh)://[^\s\"'<>]+")
SECRET_VALUE_RE = re.compile(
    r"ghp_|github_pat_|sk-[A-Za-z0-9_-]{20,}|AKIA[0-9A-Z]{16}|BEGIN [A-Z ]*PRIVATE KEY"  # check-repo:secret-pattern
)


def canonical_key(value: Any) -> str:
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def validate_overlay(data: Any, path: str = "") -> list[str]:
    """Reject secrets, env vars, MCP headers, and URLs with query/userinfo in overlay config."""
    violations: list[str] = []
    if path == "" and not isinstance(data, dict):
        return ["overlay root must be a JSON object"]

    if isinstance(data, dict):
        for key, value in data.items():
            key_str = str(key)
            key_path = f"{path}.{key_str}" if path else key_str
            key_lc = key_str.lower()
            if key_lc in FORBIDDEN_EXACT_KEYS or any(
                sub in key_lc for sub in FORBIDDEN_KEY_SUBSTRINGS
            ):
                violations.append(f"forbidden key in overlay: {key_path}")
            violations.extend(validate_overlay(value, key_path))
    elif isinstance(data, list):
        for idx, item in enumerate(data):
            violations.extend(validate_overlay(item, f"{path}[{idx}]"))
    elif isinstance(data, str):
        if SECRET_VALUE_RE.search(data):
            violations.append(f"secret-like value in overlay at {path}")
        for match in URL_RE.finditer(data):
            parsed = urllib.parse.urlsplit(match.group(0))
            if parsed.username or parsed.password:
                violations.append(f"URL userinfo forbidden in overlay at {path}")
            if parsed.query:
                violations.append(f"URL query forbidden in overlay at {path}")
    return violations


def merge_values(existing: Any, overlay: Any) -> Any:
    """Deep-merge overlay into existing, preserving existing keys and taking set union for arrays."""
    if isinstance(existing, dict) and isinstance(overlay, dict):
        merged = copy.deepcopy(existing)
        for key, overlay_val in overlay.items():
            if key in merged:
                merged[key] = merge_values(merged[key], overlay_val)
            else:
                merged[key] = copy.deepcopy(overlay_val)
        return merged

    if isinstance(existing, list) and isinstance(overlay, list):
        merged_list = copy.deepcopy(existing)
        seen = {canonical_key(item) for item in merged_list}
        for item in overlay:
            item_key = canonical_key(item)
            if item_key not in seen:
                merged_list.append(copy.deepcopy(item))
                seen.add(item_key)
        return merged_list

    return copy.deepcopy(overlay)


def create_backup(target: Path, backup_dir: Path) -> Path:
    backup_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(backup_dir, 0o700)
    stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    candidate = backup_dir / f"{target.stem}.{stamp}{target.suffix}"
    counter = 1
    while candidate.exists():
        candidate = backup_dir / f"{target.stem}.{stamp}-{counter}{target.suffix}"
        counter += 1

    raw = target.read_bytes()
    fd = os.open(candidate, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    try:
        os.write(fd, raw)
    finally:
        os.close(fd)
    return candidate


def write_json_atomic(target: Path, data: dict[str, Any]) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    existing_mode: int | None = None
    if target.exists():
        existing_mode = stat.S_IMODE(target.stat().st_mode)

    rendered = json.dumps(data, ensure_ascii=False, indent=2) + "\n"
    tmp_path = target.parent / f".{target.name}.{os.getpid()}.tmp"
    try:
        fd = os.open(
            tmp_path,
            os.O_WRONLY | os.O_CREAT | os.O_TRUNC,
            existing_mode if existing_mode is not None else 0o600,
        )
        try:
            os.write(fd, rendered.encode("utf-8"))
        finally:
            os.close(fd)
        if existing_mode is not None:
            os.chmod(tmp_path, existing_mode)
        os.replace(tmp_path, target)
    except BaseException:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
        raise


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--source",
        type=Path,
        default=DEFAULT_SOURCE,
        help="Path to owner-managed overlay JSON (default: config/claude-settings.json)",
    )
    parser.add_argument(
        "--target",
        type=Path,
        default=DEFAULT_TARGET,
        help="Path to target settings.json (default: ~/.claude/settings.json)",
    )
    parser.add_argument(
        "--backup-dir",
        type=Path,
        default=DEFAULT_BACKUP_DIR,
        help="Directory to store pre-write backups",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Show unified diff without modifying target or writing a backup",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Exit 0 if target already matches overlay, exit 1 if changes would be applied",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)

    if not args.source.is_file():
        print(f"ERROR: source file not found: {args.source}", file=sys.stderr)
        return 2

    try:
        overlay = json.loads(args.source.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        print(f"ERROR: failed to read source JSON {args.source}: {exc}", file=sys.stderr)
        return 2

    violations = validate_overlay(overlay)
    if violations:
        for violation in violations:
            print(f"ERROR: {violation}", file=sys.stderr)
        return 2

    if args.target.is_symlink():
        print(
            f"ERROR: refusing to manage symlink target (settings.json must be a regular file): {args.target}",
            file=sys.stderr,
        )
        return 2

    target_existed = args.target.exists()
    if target_existed:
        if not args.target.is_file():
            print(f"ERROR: target is not a regular file: {args.target}", file=sys.stderr)
            return 2
        try:
            existing = json.loads(args.target.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
            print(f"ERROR: failed to read target JSON {args.target}: {exc}", file=sys.stderr)
            return 2
        if not isinstance(existing, dict):
            print(f"ERROR: target JSON root must be an object: {args.target}", file=sys.stderr)
            return 2
    else:
        existing = {}

    merged = merge_values(existing, overlay)
    changed = merged != existing

    if args.check:
        if changed:
            print(f"CHANGES_NEEDED: {args.target}")
            return 1
        print(f"NO_CHANGE: {args.target}")
        return 0

    if not changed:
        print(f"NO_CHANGE: {args.target}")
        return 0

    if args.dry_run:
        before_lines = (json.dumps(existing, ensure_ascii=False, indent=2) + "\n").splitlines(
            keepends=True
        )
        after_lines = (json.dumps(merged, ensure_ascii=False, indent=2) + "\n").splitlines(
            keepends=True
        )
        diff = difflib.unified_diff(
            before_lines,
            after_lines,
            fromfile=f"{args.target} (current)",
            tofile=f"{args.target} (merged)",
        )
        sys.stdout.writelines(diff)
        return 0

    backup_path: Path | None = None
    if target_existed:
        backup_path = create_backup(args.target, args.backup_dir)

    write_json_atomic(args.target, merged)
    if backup_path is not None:
        print(f"UPDATED: {args.target} (backup: {backup_path})")
    else:
        print(f"CREATED: {args.target}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
