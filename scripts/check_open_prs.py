#!/usr/bin/env python3
"""Precheck and state tracker for idempotent shoh13/oboro-skills PR inspection."""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

DEFAULT_REPO = "shoh13/oboro-skills"
DEFAULT_OWNER = "shoh13"
DEFAULT_STATE_FILE = Path.home() / ".local/state/oboro-pr-inspect/seen.json"


def load_state(path: Path) -> dict[str, str]:
    """Load seen PR head SHAs from JSON, returning {} if missing or invalid."""
    try:
        raw = path.read_text(encoding="utf-8")
        data = json.loads(raw)
    except (FileNotFoundError, OSError, UnicodeDecodeError, json.JSONDecodeError):
        return {}
    if not isinstance(data, dict):
        return {}
    return {str(k): v for k, v in data.items() if isinstance(v, str)}


def save_state(path: Path, state: dict[str, str]) -> None:
    """Persist seen PR head SHAs atomically via a sibling temporary file."""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.parent / f".{path.name}.{os.getpid()}.tmp"
    try:
        tmp_path.write_text(
            json.dumps(state, ensure_ascii=False, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        os.replace(tmp_path, path)
    except BaseException:
        if tmp_path.exists():
            tmp_path.unlink(missing_ok=True)
        raise


def fetch_open_prs(repo: str, input_json: Path | None) -> list[dict]:
    """Fetch open PR records from a JSON fixture file or GitHub via gh CLI."""
    if input_json is not None:
        data = json.loads(input_json.read_text(encoding="utf-8"))
        if not isinstance(data, list):
            raise RuntimeError(f"Expected JSON list in {input_json}")
        return data

    proc = subprocess.run(
        [
            "gh",
            "pr",
            "list",
            "-R",
            repo,
            "--state",
            "open",
            "--json",
            "number,isDraft,headRefOid,author,title,url",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        msg = proc.stderr.strip() or f"gh pr list exited with status {proc.returncode}"
        raise RuntimeError(msg)

    data = json.loads(proc.stdout)
    if not isinstance(data, list):
        raise RuntimeError("Unexpected non-list JSON output from gh pr list")
    return data


def filter_uninspected(
    prs: list[dict],
    seen: dict[str, str],
    owner: str = DEFAULT_OWNER,
) -> list[dict]:
    """Return non-draft owner PRs whose headRefOid has not been marked seen."""
    pending: list[dict] = []
    for pr in prs:
        if not isinstance(pr, dict) or pr.get("isDraft"):
            continue
        author = pr.get("author") or {}
        if author.get("login") != owner:
            continue
        number = pr.get("number")
        head_oid = pr.get("headRefOid")
        if number is None or not isinstance(head_oid, str) or not head_oid:
            continue
        if seen.get(str(number)) == head_oid:
            continue
        pending.append(
            {
                "number": number,
                "headRefOid": head_oid,
                "title": pr.get("title", ""),
                "url": pr.get("url", ""),
            }
        )
    return pending


def cmd_check(args: argparse.Namespace) -> int:
    """Exit 0 with pending PR JSON if any need inspection; 1 if none; 2 on error."""
    seen = load_state(args.state_file)
    try:
        prs = fetch_open_prs(args.repo, args.input_json)
    except Exception as exc:
        print(f"error checking open PRs: {exc}", file=sys.stderr)
        return 2

    pending = filter_uninspected(prs, seen, owner=args.owner)
    if not pending:
        return 1

    print(json.dumps(pending, ensure_ascii=False, indent=2))
    return 0


def cmd_mark(args: argparse.Namespace) -> int:
    """Record a PR number and headRefOid as inspected."""
    state = load_state(args.state_file)
    state[str(args.number)] = args.head_ref_oid
    save_state(args.state_file, state)
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    check_parser = subparsers.add_parser("check", help="Check for uninspected ready PRs")
    check_parser.add_argument("--repo", default=DEFAULT_REPO)
    check_parser.add_argument("--owner", default=DEFAULT_OWNER)
    check_parser.add_argument("--state-file", type=Path, default=DEFAULT_STATE_FILE)
    check_parser.add_argument("--input-json", type=Path, default=None)
    check_parser.set_defaults(func=cmd_check)

    mark_parser = subparsers.add_parser("mark", help="Mark a PR head SHA as inspected")
    mark_parser.add_argument("number", type=int)
    mark_parser.add_argument("head_ref_oid")
    mark_parser.add_argument("--state-file", type=Path, default=DEFAULT_STATE_FILE)
    mark_parser.set_defaults(func=cmd_mark)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
