#!/usr/bin/env python3
"""Precheck script to detect configuration drift between this repository and the live machine.

Exit 0 and print JSON when drift or an error is detected.
Exit 1 (silent by default, or JSON with --verbose) when everything matches.
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from typing import Any

REPO_ROOT = Path(__file__).resolve().parent.parent
ORCA_TIMEOUT_SECONDS = 20


def resolve_orca_cli(home_dir: Path) -> str:
    """Resolve the orca CLI executable even under minimal PATH environments."""
    env_cmd = os.environ.get("ORCA_CLI_COMMAND", "").strip()
    if env_cmd:
        if os.path.sep in env_cmd:
            if os.path.isfile(env_cmd) and os.access(env_cmd, os.X_OK):
                return env_cmd
        else:
            found = shutil.which(env_cmd)
            if found:
                return found

    found_in_path = shutil.which("orca")
    if found_in_path:
        return found_in_path

    candidates = (
        Path("/Applications/Orca.app/Contents/Resources/bin/orca"),
        home_dir / "Applications/Orca.app/Contents/Resources/bin/orca",
        home_dir / "Applications/Home Manager Apps/Orca.app/Contents/Resources/bin/orca",
        Path("/opt/homebrew/bin/orca"),
        Path("/usr/local/bin/orca"),
        home_dir / ".local/bin/orca",
    )
    for candidate in candidates:
        if candidate.is_file() and os.access(candidate, os.X_OK):
            return str(candidate)

    raise RuntimeError(
        "orca CLI not found (checked ORCA_CLI_COMMAND, PATH, and default install locations)"
    )


def canonical_key(value: Any) -> str:
    return json.dumps(value, sort_keys=True, ensure_ascii=False, separators=(",", ":"))


def expand_home(raw: str, home_dir: Path) -> str:
    home_str = str(home_dir)
    if raw == "~":
        return home_str
    if raw.startswith("~/"):
        return home_str + raw[1:]
    # Expand ~/ inside shell commands such as "python3 ~/repo/..."
    return re.sub(r"(^|[\s'\"=])~(?=/|$)", lambda m: m.group(1) + home_str, raw)


def find_overlay_drift(actual: Any, expected: Any, prefix: str = "") -> list[dict[str, Any]]:
    """Compare only keys/items declared in expected; extra keys and list items in actual are allowed."""
    drifts: list[dict[str, Any]] = []
    if isinstance(expected, dict):
        if not isinstance(actual, dict):
            drifts.append(
                {
                    "field": prefix or "<root>",
                    "reason": "type_mismatch",
                    "expected": "object",
                    "actual": type(actual).__name__,
                }
            )
            return drifts
        for key, exp_val in expected.items():
            key_path = f"{prefix}.{key}" if prefix else str(key)
            if key not in actual:
                drifts.append(
                    {
                        "field": key_path,
                        "reason": "missing_key",
                        "expected": exp_val,
                    }
                )
            else:
                drifts.extend(find_overlay_drift(actual[key], exp_val, key_path))
        return drifts

    if isinstance(expected, list):
        if not isinstance(actual, list):
            drifts.append(
                {
                    "field": prefix or "<root>",
                    "reason": "type_mismatch",
                    "expected": "array",
                    "actual": type(actual).__name__,
                }
            )
            return drifts
        actual_keys = {canonical_key(item) for item in actual}
        for item in expected:
            if canonical_key(item) not in actual_keys:
                drifts.append(
                    {
                        "field": prefix or "<root>",
                        "reason": "missing_list_item",
                        "expected": item,
                    }
                )
        return drifts

    if actual != expected:
        drifts.append(
            {
                "field": prefix or "<root>",
                "reason": "value_mismatch",
                "expected": expected,
                "actual": actual,
            }
        )
    return drifts


def check_claude_orca_md(
    repo_root: Path, live_path: Path
) -> tuple[list[dict[str, Any]], list[str]]:
    expected_path = repo_root / "config/claude-orca.md"
    if not expected_path.is_file():
        return [], [f"claude-orca-md: missing repo file {expected_path}"]
    if not live_path.exists():
        return (
            [
                {
                    "kind": "claude-orca-md",
                    "target": str(live_path),
                    "reason": "missing",
                    "detail": f"expected content from {expected_path}",
                }
            ],
            [],
        )
    try:
        expected = expected_path.read_bytes()
        actual = live_path.read_bytes()
    except OSError as exc:
        return [], [f"claude-orca-md: {exc}"]

    if actual != expected:
        return (
            [
                {
                    "kind": "claude-orca-md",
                    "target": str(live_path),
                    "reason": "modified",
                    "detail": f"differs from {expected_path}",
                }
            ],
            [],
        )
    return [], []


def check_claude_settings(
    repo_root: Path, live_path: Path
) -> tuple[list[dict[str, Any]], list[str]]:
    expected_path = repo_root / "config/claude-settings.json"
    if not expected_path.is_file():
        return [], [f"claude-settings: missing repo file {expected_path}"]
    try:
        expected = json.loads(expected_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return [], [f"claude-settings: failed to read {expected_path}: {exc}"]

    drifts: list[dict[str, Any]] = []
    if live_path.is_symlink():
        drifts.append(
            {
                "kind": "claude-settings",
                "target": str(live_path),
                "reason": "symlink",
                "detail": "settings.json must be a regular file, not a symlink",
            }
        )
    if not live_path.exists():
        drifts.append(
            {
                "kind": "claude-settings",
                "target": str(live_path),
                "reason": "missing",
                "detail": "file does not exist",
            }
        )
        return drifts, []

    try:
        actual = json.loads(live_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return drifts, [f"claude-settings: failed to read {live_path}: {exc}"]

    for item in find_overlay_drift(actual, expected):
        drifts.append(
            {
                "kind": "claude-settings",
                "target": str(live_path),
                **item,
            }
        )
    return drifts, []


def detect_leader_dir(bots_dir: Path, explicit: Path | None) -> Path:
    if explicit is not None:
        return explicit
    if bots_dir.is_dir():
        for bot_json in sorted(bots_dir.glob("*/bot.json")):
            try:
                data = json.loads(bot_json.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError, json.JSONDecodeError):
                continue
            if isinstance(data, dict) and data.get("name") == "Leader":
                return bot_json.parent
    return bots_dir / "new-bot"


def check_bot_claude_settings(
    repo_root: Path,
    orca_ops_live_dir: Path,
    bots_dir: Path,
    leader_dir: Path,
) -> tuple[list[dict[str, Any]], list[str]]:
    template_path = repo_root / "config/bot-claude-settings.json.example"
    if not template_path.is_file():
        return [], [f"bot-claude-settings: missing template {template_path}"]

    try:
        rendered = template_path.read_text(encoding="utf-8").replace(
            "<ORCA_OPS_DIR>", str(orca_ops_live_dir)
        )
        expected = json.loads(rendered)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        return [], [f"bot-claude-settings: failed to parse template {template_path}: {exc}"]

    expected_cmd = str(orca_ops_live_dir / "bots/leader/team/poteto-context.sh")
    drifts: list[dict[str, Any]] = []
    errors: list[str] = []

    checked_paths: list[Path] = []
    if bots_dir.is_dir():
        checked_paths.extend(sorted(bots_dir.glob("*/.claude/settings.json")))

    leader_settings = leader_dir / ".claude/settings.json"
    if leader_dir.is_dir() and not leader_settings.exists():
        drifts.append(
            {
                "kind": "bot-claude-settings",
                "target": str(leader_settings),
                "reason": "missing",
                "detail": "Leader .claude/settings.json is missing",
            }
        )
    elif leader_settings.exists() and leader_settings not in checked_paths:
        checked_paths.append(leader_settings)

    for settings_path in checked_paths:
        try:
            actual = json.loads(settings_path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
            errors.append(f"bot-claude-settings: failed to read {settings_path}: {exc}")
            continue

        for item in find_overlay_drift(actual, expected):
            drifts.append(
                {
                    "kind": "bot-claude-settings",
                    "target": str(settings_path),
                    **item,
                }
            )

        # Also flag stale poteto-context.sh references pointing elsewhere.
        hooks = actual.get("hooks") if isinstance(actual, dict) else None
        ups = hooks.get("UserPromptSubmit") if isinstance(hooks, dict) else None
        if isinstance(ups, list):
            for entry in ups:
                if not isinstance(entry, dict):
                    continue
                for hook in entry.get("hooks", []) or []:
                    if not isinstance(hook, dict):
                        continue
                    cmd = hook.get("command")
                    if (
                        isinstance(cmd, str)
                        and "poteto-context.sh" in cmd
                        and cmd != expected_cmd
                    ):
                        drifts.append(
                            {
                                "kind": "bot-claude-settings",
                                "target": str(settings_path),
                                "field": "hooks.UserPromptSubmit",
                                "reason": "stale_hook_path",
                                "expected": expected_cmd,
                                "actual": cmd,
                            }
                        )

    return drifts, errors


def _collect_tree_files(root: Path, *, suffix: str | None = None) -> dict[str, Path]:
    result: dict[str, Path] = {}
    if not root.is_dir():
        return result
    for path in sorted(root.rglob("*")):
        if not path.is_file():
            continue
        if path.name == ".DS_Store":
            continue
        if suffix is not None and not path.name.endswith(suffix):
            continue
        rel = str(path.relative_to(root))
        result[rel] = path
    return result


def check_leader_files(
    repo_root: Path, leader_dir: Path
) -> tuple[list[dict[str, Any]], list[str]]:
    repo_leader = repo_root / "bots/leader"
    if not repo_leader.is_dir():
        return [], [f"leader: missing repo directory {repo_leader}"]
    if not leader_dir.is_dir():
        return (
            [
                {
                    "kind": "leader-dir",
                    "target": str(leader_dir),
                    "reason": "missing",
                    "detail": "Leader bot directory does not exist",
                }
            ],
            [],
        )

    drifts: list[dict[str, Any]] = []
    errors: list[str] = []

    # 1. SOUL.md
    repo_soul = repo_leader / "SOUL.md"
    live_soul = leader_dir / "SOUL.md"
    if not repo_soul.is_file():
        errors.append(f"leader-soul: missing repo file {repo_soul}")
    elif not live_soul.is_file():
        drifts.append(
            {
                "kind": "leader-soul",
                "target": str(live_soul),
                "reason": "missing",
                "detail": f"missing live SOUL.md (repo has {repo_soul})",
            }
        )
    else:
        try:
            if repo_soul.read_bytes() != live_soul.read_bytes():
                drifts.append(
                    {
                        "kind": "leader-soul",
                        "target": str(live_soul),
                        "reason": "modified",
                        "detail": f"differs from {repo_soul}",
                    }
                )
        except OSError as exc:
            errors.append(f"leader-soul: {exc}")

    # 2. team/ scripts (*.sh)
    repo_team = _collect_tree_files(repo_leader / "team", suffix=".sh")
    live_team = _collect_tree_files(leader_dir / "team", suffix=".sh")
    for rel in sorted(repo_team.keys() | live_team.keys()):
        if rel not in live_team:
            drifts.append(
                {
                    "kind": "leader-team-script",
                    "target": str(leader_dir / "team" / rel),
                    "reason": "missing_in_live",
                    "detail": f"present in repo ({repo_team[rel]}) but missing in live",
                }
            )
        elif rel not in repo_team:
            drifts.append(
                {
                    "kind": "leader-team-script",
                    "target": str(live_team[rel]),
                    "reason": "extra_in_live",
                    "detail": "present in live team/ but not tracked in bots/leader/team/",
                }
            )
        else:
            try:
                if repo_team[rel].read_bytes() != live_team[rel].read_bytes():
                    drifts.append(
                        {
                            "kind": "leader-team-script",
                            "target": str(live_team[rel]),
                            "reason": "modified",
                            "detail": f"differs from {repo_team[rel]}",
                        }
                    )
            except OSError as exc:
                errors.append(f"leader-team-script ({rel}): {exc}")

    # 3. skills/
    repo_skills = _collect_tree_files(repo_leader / "skills")
    live_skills = _collect_tree_files(leader_dir / "skills")
    for rel in sorted(repo_skills.keys() | live_skills.keys()):
        if rel not in live_skills:
            drifts.append(
                {
                    "kind": "leader-skill",
                    "target": str(leader_dir / "skills" / rel),
                    "reason": "missing_in_live",
                    "detail": f"present in repo ({repo_skills[rel]}) but missing in live",
                }
            )
        elif rel not in repo_skills:
            drifts.append(
                {
                    "kind": "leader-skill",
                    "target": str(live_skills[rel]),
                    "reason": "extra_in_live",
                    "detail": "present in live skills/ but not tracked in bots/leader/skills/",
                }
            )
        else:
            try:
                if repo_skills[rel].read_bytes() != live_skills[rel].read_bytes():
                    drifts.append(
                        {
                            "kind": "leader-skill",
                            "target": str(live_skills[rel]),
                            "reason": "modified",
                            "detail": f"differs from {repo_skills[rel]}",
                        }
                    )
            except OSError as exc:
                errors.append(f"leader-skill ({rel}): {exc}")

    return drifts, errors


def parse_automation_doc(path: Path, home_dir: Path) -> dict[str, Any]:
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines()

    title: str | None = None
    for line in lines:
        m = re.match(r"^#\s+(.+?)\s*$", line)
        if m:
            title = m.group(1)
            break

    in_settings = False
    settings_lines: list[str] = []
    for line in lines:
        if re.match(r"^##\s+設定\s*$", line):
            in_settings = True
            continue
        if in_settings and re.match(r"^##\s+", line):
            break
        if in_settings:
            settings_lines.append(line)

    if not settings_lines:
        raise ValueError(f"missing '## 設定' section in {path}")

    spec: dict[str, Any] = {
        "file": path.name,
        "name": title,
        "id": None,
        "unregistered": False,
        "enabled": None,
        "timezone": None,
        "rrule": None,
        "missedRunPolicy": None,
        "missedRunGraceMinutes": None,
        "agentId": None,
        "model": None,
        "runsIn": None,
        "resultsTo": None,
        "workspaceMode": None,
        "precheck": None,
        "precheckSpecified": False,
        "on": [],
    }

    in_github_events = False
    for line in settings_lines:
        stripped = line.strip()
        if not stripped:
            continue

        if in_github_events:
            if line.startswith("  ") and stripped.startswith("- "):
                ev_m = re.search(r"`([a-z0-9_]+)\.([a-z0-9_]+)`", stripped)
                if ev_m:
                    source, event = ev_m.group(1), ev_m.group(2)
                    from_owner = "`from=me`" in stripped
                    spec["on"].append(
                        {"source": source, "event": event, "fromOwner": from_owner}
                    )
                continue
            in_github_events = False

        if stripped.startswith("- ID:"):
            m = re.search(r"`([^`]+)`", stripped)
            if m:
                raw_id = m.group(1).strip()
                if raw_id.startswith("未登録"):
                    spec["unregistered"] = True
                else:
                    spec["id"] = raw_id
        elif stripped.startswith("- 有効:"):
            m = re.search(r"`(true|false)`", stripped)
            if m:
                spec["enabled"] = m.group(1) == "true"
        elif stripped.startswith("- スケジュール:"):
            codes = re.findall(r"`([^`]+)`", stripped)
            if len(codes) >= 2:
                spec["timezone"] = codes[0]
                spec["rrule"] = codes[1]
        elif stripped.startswith("- GitHub イベント"):
            in_github_events = True
        elif stripped.startswith("- 未実行時:"):
            codes = re.findall(r"`([^`]+)`", stripped)
            if codes:
                spec["missedRunPolicy"] = codes[0]
            if len(codes) >= 2 and codes[1].isdigit():
                spec["missedRunGraceMinutes"] = int(codes[1])
        elif stripped.startswith("- エージェント:"):
            codes = re.findall(r"`([^`]+)`", stripped)
            if codes:
                spec["agentId"] = codes[0]
            if len(codes) >= 2:
                spec["model"] = codes[1]
        elif stripped.startswith("- 実行方式:"):
            for key in ("runsIn", "resultsTo", "workspaceMode"):
                m = re.search(rf"`{key}:\s*([^`]+)`", stripped)
                if m:
                    spec[key] = m.group(1).strip()
        elif stripped.startswith("- Precheck:"):
            spec["precheckSpecified"] = True
            if "なし" in stripped and "`" not in stripped:
                spec["precheck"] = None
            else:
                codes = re.findall(r"`([^`]+)`", stripped)
                timeout_sec: int | None = None
                cmd: str | None = None
                for code in codes:
                    tm = re.fullmatch(r"(\d+)s", code.strip())
                    if tm and timeout_sec is None:
                        timeout_sec = int(tm.group(1))
                    elif cmd is None:
                        cmd = expand_home(code.strip(), home_dir)
                spec["precheck"] = {"timeoutSeconds": timeout_sec, "command": cmd}

    return spec


def load_live_automations(
    automations_json: Path | None, home_dir: Path
) -> list[dict[str, Any]]:
    if automations_json is not None:
        raw = json.loads(automations_json.read_text(encoding="utf-8"))
    else:
        orca_cli = resolve_orca_cli(home_dir)
        try:
            proc = subprocess.run(
                [orca_cli, "automations", "list", "--json"],
                capture_output=True,
                text=True,
                check=False,
                timeout=ORCA_TIMEOUT_SECONDS,
            )
        except FileNotFoundError as exc:
            raise RuntimeError(f"orca CLI not found: {orca_cli}") from exc
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError("orca automations list --json timed out") from exc
        if proc.returncode != 0:
            msg = (
                proc.stderr.strip()
                or proc.stdout.strip()
                or f"orca automations list --json exited {proc.returncode}"
            )
            raise RuntimeError(msg)
        raw = json.loads(proc.stdout)

    if isinstance(raw, list):
        items = raw
    elif isinstance(raw, dict):
        if raw.get("ok") is False:
            raise RuntimeError(f"orca automations list --json error: {raw.get('error', raw)}")
        result = raw.get("result")
        if isinstance(result, dict) and isinstance(result.get("automations"), list):
            items = result["automations"]
        elif isinstance(raw.get("automations"), list):
            items = raw["automations"]
        else:
            raise ValueError("Unexpected JSON structure from orca automations list --json")
    else:
        raise ValueError("Unexpected JSON structure from orca automations list --json")

    return [item for item in items if isinstance(item, dict)]


def _normalize_live_triggers(live: dict[str, Any]) -> list[tuple[str, str, bool]]:
    triggers = live.get("on")
    if not isinstance(triggers, list):
        return []
    normalized: list[tuple[str, str, bool]] = []
    for item in triggers:
        if not isinstance(item, dict):
            continue
        source = str(item.get("source") or "")
        event = str(item.get("event") or "")
        from_owner = bool(item.get("fromOwner", False))
        if source and event:
            normalized.append((source, event, from_owner))
    return sorted(normalized)


def _normalize_doc_triggers(doc: dict[str, Any]) -> list[tuple[str, str, bool]]:
    return sorted(
        (str(t["source"]), str(t["event"]), bool(t.get("fromOwner", False)))
        for t in doc.get("on", [])
    )


def _normalize_precheck(raw: Any, home_dir: Path) -> dict[str, Any] | None:
    if raw is None:
        return None
    if not isinstance(raw, dict):
        return None
    cmd = raw.get("command")
    timeout = raw.get("timeoutSeconds")
    return {
        "command": expand_home(cmd.strip(), home_dir) if isinstance(cmd, str) else cmd,
        "timeoutSeconds": timeout,
    }


def check_automations(
    repo_root: Path, home_dir: Path, automations_json: Path | None
) -> tuple[list[dict[str, Any]], list[str]]:
    auto_dir = repo_root / "automations"
    if not auto_dir.is_dir():
        return [], [f"automations: missing directory {auto_dir}"]

    drifts: list[dict[str, Any]] = []
    errors: list[str] = []

    docs: list[dict[str, Any]] = []
    for md_path in sorted(auto_dir.glob("*.md")):
        if md_path.name == "README.md":
            continue
        try:
            docs.append(parse_automation_doc(md_path, home_dir))
        except Exception as exc:
            errors.append(f"automations/{md_path.name}: {exc}")

    try:
        all_live = load_live_automations(automations_json, home_dir)
    except Exception as exc:
        errors.append(f"automations: {exc}")
        return drifts, errors

    # Exclude one-shot reminders (they have "once" and neither "rrule" nor "on").
    live_recurring = [
        item
        for item in all_live
        if not (item.get("once") is not None and not item.get("rrule") and not item.get("on"))
    ]

    live_by_id = {
        str(item["id"]): item for item in live_recurring if isinstance(item.get("id"), str)
    }
    live_by_name = {
        str(item["name"]): item for item in live_recurring if isinstance(item.get("name"), str)
    }
    matched_live_ids: set[str] = set()

    for doc in docs:
        target = f"automations/{doc['file']}"
        live: dict[str, Any] | None = None
        if doc["id"] and doc["id"] in live_by_id:
            live = live_by_id[doc["id"]]
        elif doc["name"] and doc["name"] in live_by_name:
            live = live_by_name[doc["name"]]

        if live is None:
            reason = "unregistered_in_live" if doc["unregistered"] else "missing_in_live"
            drifts.append(
                {
                    "kind": "automation",
                    "target": target,
                    "reason": reason,
                    "detail": f"automation not found in live Orca: {doc['name'] or doc['file']}",
                }
            )
            continue

        live_id = str(live.get("id", ""))
        matched_live_ids.add(live_id)

        if doc["unregistered"]:
            drifts.append(
                {
                    "kind": "automation",
                    "target": target,
                    "field": "id",
                    "reason": "id_missing_in_doc",
                    "expected": "未登録",
                    "actual": live_id,
                }
            )
        elif doc["id"] and doc["id"] != live_id:
            drifts.append(
                {
                    "kind": "automation",
                    "target": target,
                    "field": "id",
                    "reason": "field_mismatch",
                    "expected": doc["id"],
                    "actual": live_id,
                }
            )

        bot = live.get("bot") if isinstance(live.get("bot"), dict) else {}
        agent_setup = bot.get("agentSetup") if isinstance(bot.get("agentSetup"), dict) else {}
        launch = agent_setup.get("launch") if isinstance(agent_setup.get("launch"), dict) else {}
        live_model = launch.get("model")

        comparisons = [
            ("name", doc["name"], live.get("name")),
            ("enabled", doc["enabled"], live.get("enabled")),
            ("timezone", doc["timezone"], live.get("timezone")),
            ("rrule", doc["rrule"], live.get("rrule")),
            ("missedRunPolicy", doc["missedRunPolicy"], live.get("missedRunPolicy")),
            (
                "missedRunGraceMinutes",
                doc["missedRunGraceMinutes"],
                live.get("missedRunGraceMinutes"),
            ),
            ("agentId", doc["agentId"], live.get("agentId")),
            ("model", doc["model"], live_model),
            ("runsIn", doc["runsIn"], bot.get("runsIn")),
            ("resultsTo", doc["resultsTo"], bot.get("resultsTo")),
            ("workspaceMode", doc["workspaceMode"], live.get("workspaceMode")),
        ]
        for field, expected_val, actual_val in comparisons:
            if expected_val is None and field not in ("model", "rrule"):
                continue
            if expected_val != actual_val:
                drifts.append(
                    {
                        "kind": "automation",
                        "target": target,
                        "field": field,
                        "reason": "field_mismatch",
                        "expected": expected_val,
                        "actual": actual_val,
                    }
                )

        if doc["precheckSpecified"]:
            exp_pre = _normalize_precheck(doc["precheck"], home_dir)
            act_pre = _normalize_precheck(live.get("precheck"), home_dir)
            if exp_pre != act_pre:
                drifts.append(
                    {
                        "kind": "automation",
                        "target": target,
                        "field": "precheck",
                        "reason": "field_mismatch",
                        "expected": exp_pre,
                        "actual": act_pre,
                    }
                )

        exp_on = _normalize_doc_triggers(doc)
        act_on = _normalize_live_triggers(live)
        if exp_on != act_on:
            drifts.append(
                {
                    "kind": "automation",
                    "target": target,
                    "field": "on",
                    "reason": "field_mismatch",
                    "expected": [
                        {"source": s, "event": e, "fromOwner": fo} for s, e, fo in exp_on
                    ],
                    "actual": [
                        {"source": s, "event": e, "fromOwner": fo} for s, e, fo in act_on
                    ],
                }
            )

    for live in live_recurring:
        live_id = str(live.get("id", ""))
        if live_id not in matched_live_ids:
            drifts.append(
                {
                    "kind": "automation",
                    "target": live_id or str(live.get("name", "<unknown>")),
                    "reason": "missing_in_repo",
                    "detail": f"live recurring automation not documented in automations/: {live.get('name')}",
                }
            )

    return drifts, errors


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo-root", type=Path, default=REPO_ROOT)
    parser.add_argument("--orca-ops-live-dir", type=Path, default=None)
    parser.add_argument("--home-dir", type=Path, default=None)
    parser.add_argument("--claude-orca-md", type=Path, default=None)
    parser.add_argument("--claude-settings", type=Path, default=None)
    parser.add_argument("--bots-dir", type=Path, default=None)
    parser.add_argument("--leader-dir", type=Path, default=None)
    parser.add_argument("--automations-json", type=Path, default=None)
    parser.add_argument("--verbose", action="store_true")
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    home_dir = args.home_dir or Path.home()
    repo_root = args.repo_root.resolve()

    if args.orca_ops_live_dir is not None:
        orca_ops_live_dir = args.orca_ops_live_dir
    else:
        default_live = home_dir / "repo/01_dev/orca-ops"
        orca_ops_live_dir = default_live if default_live.is_dir() else repo_root

    claude_orca_md = args.claude_orca_md or (home_dir / ".claude/orca.md")
    claude_settings = args.claude_settings or (home_dir / ".claude/settings.json")
    bots_dir = args.bots_dir or (home_dir / ".orca/bots")
    leader_dir = detect_leader_dir(bots_dir, args.leader_dir)

    drifts: list[dict[str, Any]] = []
    errors: list[str] = []

    checks = (
        lambda: check_claude_orca_md(repo_root, claude_orca_md),
        lambda: check_claude_settings(repo_root, claude_settings),
        lambda: check_bot_claude_settings(repo_root, orca_ops_live_dir, bots_dir, leader_dir),
        lambda: check_leader_files(repo_root, leader_dir),
        lambda: check_automations(repo_root, home_dir, args.automations_json),
    )

    for fn in checks:
        try:
            d, e = fn()
            drifts.extend(d)
            errors.extend(e)
        except Exception as exc:
            errors.append(f"{type(exc).__name__}: {exc}")

    if errors:
        print(
            json.dumps(
                {"status": "ERROR", "drifts": drifts, "errors": errors},
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    if drifts:
        print(
            json.dumps(
                {"status": "DRIFT", "drifts": drifts, "errors": []},
                ensure_ascii=False,
                indent=2,
            )
        )
        return 0

    if args.verbose:
        print(
            json.dumps(
                {"status": "NO_DRIFT", "drifts": [], "errors": []},
                ensure_ascii=False,
                indent=2,
            )
        )
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
