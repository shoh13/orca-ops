#!/usr/bin/env python3
"""Precheck and reported-state tracker for daily skill/plugin update checks."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from datetime import datetime, timezone
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
from typing import Any
import urllib.parse

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_STATE_FILE = Path.home() / ".local/state/agent-inventory/reported.json"
DEFAULT_CLAUDE_PLUGINS = Path.home() / ".claude/plugins/installed_plugins.json"
DEFAULT_CLAUDE_SETTINGS = Path.home() / ".claude/settings.json"
DEFAULT_CLAUDE_MARKETPLACES = Path.home() / ".claude/plugins/known_marketplaces.json"
DEFAULT_SKILL_LOCK = Path.home() / ".agents/.skill-lock.json"
DEFAULT_SKILLS_DIR = Path.home() / ".agents/skills"

GH_TIMEOUT_SECONDS = 20
ORCA_TIMEOUT_SECONDS = 20
ORCA_COMMUNITY_MIRROR = "stablyai/orca-community-mirror"


@dataclass(frozen=True)
class Target:
    key: str
    kind: str
    name: str
    repo: str
    installed: str
    path: str | None = None
    ref: str | None = None
    installed_version: str | None = None
    # Set for Orca community-mirror plugins: compare mirror tags "<prefix>/<version>".
    tag_prefix: str | None = None


def parse_version(raw: Any) -> tuple[int, int, int] | None:
    # shortcut: only plain X.Y.Z; pre-release tags are skipped, extend if the mirror publishes them.
    if not isinstance(raw, str):
        return None
    parts = raw.strip().split(".")
    if len(parts) != 3 or not all(p.isdigit() for p in parts):
        return None
    return (int(parts[0]), int(parts[1]), int(parts[2]))


def latest_version(versions: list[Any]) -> str | None:
    parsed = [(key, v) for v in versions if (key := parse_version(v)) is not None]
    return max(parsed)[1] if parsed else None


def is_newer_version(latest: str, installed: str) -> bool:
    latest_key = parse_version(latest)
    installed_key = parse_version(installed)
    if latest_key is None or installed_key is None:
        return latest != installed
    return latest_key > installed_key


def utc_now_iso() -> str:
    return datetime.now(timezone.utc).replace(microsecond=0).isoformat().replace("+00:00", "Z")


def is_full_sha(value: str | None) -> bool:
    if not value or len(value) != 40:
        return False
    return all(ch in "0123456789abcdefABCDEF" for ch in value)


def normalize_rel_path(raw: str | None) -> str | None:
    if not raw:
        return None
    cleaned = raw.strip().lstrip("./").strip("/")
    if not cleaned or cleaned == ".":
        return None
    return cleaned


def parse_github_repo(raw: str | None) -> str | None:
    if not raw or not isinstance(raw, str):
        return None
    text = raw.strip()
    if not text:
        return None

    if text.startswith("git@github.com:"):
        repo = text[len("git@github.com:") :]
    elif text.startswith(("https://", "http://", "ssh://")):
        parsed = urllib.parse.urlparse(text)
        if parsed.hostname not in ("github.com", "www.github.com"):
            return None
        repo = parsed.path.lstrip("/")
    else:
        repo = text

    if repo.endswith(".git"):
        repo = repo[:-4]
    parts = [p for p in repo.strip("/").split("/") if p]
    if len(parts) < 2:
        return None
    return f"{parts[0]}/{parts[1]}"


def load_json_file(path: Path, *, required: bool) -> Any:
    if not path.exists():
        if required:
            raise FileNotFoundError(f"Required file not found: {path}")
        return None
    raw = path.read_text(encoding="utf-8")
    return json.loads(raw)


def load_state(path: Path) -> dict[str, Any]:
    empty: dict[str, Any] = {"reported": {}, "lastError": None, "knownSkills": None}
    if not path.exists():
        return empty
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError):
        return empty
    if not isinstance(data, dict):
        return empty

    reported_raw = data.get("reported")
    reported: dict[str, dict[str, str]] = {}
    if isinstance(reported_raw, dict):
        for key, entry in reported_raw.items():
            if not isinstance(entry, dict):
                continue
            latest = entry.get("latest")
            reported_at = entry.get("reportedAt")
            if isinstance(latest, str) and latest:
                reported[str(key)] = {
                    "latest": latest,
                    "reportedAt": reported_at if isinstance(reported_at, str) else "",
                }

    last_error = data.get("lastError")
    if not isinstance(last_error, dict):
        last_error = None

    known_raw = data.get("knownSkills")
    known_skills: list[str] | None = None
    if isinstance(known_raw, list):
        known_skills = sorted(
            {str(item) for item in known_raw if isinstance(item, str) and item}
        )

    return {"reported": reported, "lastError": last_error, "knownSkills": known_skills}


def save_state(path: Path, state: dict[str, Any]) -> None:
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


def _extract_marketplace_source(
    source_obj: Any,
) -> tuple[str | None, str | None]:
    if not isinstance(source_obj, dict):
        return None, None
    repo = parse_github_repo(source_obj.get("repo")) or parse_github_repo(
        source_obj.get("url")
    )
    path = normalize_rel_path(source_obj.get("path"))
    return repo, path


def _load_marketplace_manifests(
    known_marketplaces: dict[str, Any] | None,
) -> dict[str, dict[str, dict[str, Any]]]:
    manifests: dict[str, dict[str, dict[str, Any]]] = {}
    if not isinstance(known_marketplaces, dict):
        return manifests
    for mkt_name, info in known_marketplaces.items():
        if not isinstance(info, dict):
            continue
        install_loc = info.get("installLocation")
        if not isinstance(install_loc, str) or not install_loc:
            continue
        manifest_path = Path(install_loc) / ".claude-plugin" / "marketplace.json"
        if not manifest_path.is_file():
            continue
        try:
            data = json.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            continue
        plugins_list = data.get("plugins") if isinstance(data, dict) else None
        if not isinstance(plugins_list, list):
            continue
        by_name: dict[str, dict[str, Any]] = {}
        for item in plugins_list:
            if isinstance(item, dict) and isinstance(item.get("name"), str):
                by_name[item["name"]] = item
        manifests[str(mkt_name)] = by_name
    return manifests


def collect_claude_plugins(
    plugins_path: Path,
    settings_path: Path,
    marketplaces_path: Path,
    *,
    plugins_required: bool,
    settings_required: bool,
    marketplaces_required: bool,
) -> list[Target]:
    plugins_data = load_json_file(plugins_path, required=plugins_required)
    if plugins_data is None:
        return []
    if not isinstance(plugins_data, dict):
        raise ValueError(f"Expected JSON object in {plugins_path}")

    settings_data = load_json_file(settings_path, required=settings_required)
    if settings_data is not None and not isinstance(settings_data, dict):
        raise ValueError(f"Expected JSON object in {settings_path}")

    marketplaces_data = load_json_file(
        marketplaces_path, required=marketplaces_required
    )
    if marketplaces_data is not None and not isinstance(marketplaces_data, dict):
        raise ValueError(f"Expected JSON object in {marketplaces_path}")

    marketplace_repos: dict[str, str] = {}
    if isinstance(marketplaces_data, dict):
        for name, info in marketplaces_data.items():
            if isinstance(info, dict):
                repo, _ = _extract_marketplace_source(info.get("source"))
                if repo:
                    marketplace_repos[str(name)] = repo

    extra_mkts = (
        settings_data.get("extraKnownMarketplaces")
        if isinstance(settings_data, dict)
        else None
    )
    if isinstance(extra_mkts, dict):
        for name, info in extra_mkts.items():
            if isinstance(info, dict):
                repo, _ = _extract_marketplace_source(info.get("source"))
                if repo:
                    marketplace_repos[str(name)] = repo

    manifests = _load_marketplace_manifests(marketplaces_data)

    plugins_map = plugins_data.get("plugins")
    if not isinstance(plugins_map, dict):
        return []

    targets: list[Target] = []
    for plugin_id, entries in sorted(plugins_map.items()):
        if not isinstance(entries, list) or not entries:
            continue
        dict_entries = [e for e in entries if isinstance(e, dict)]
        if not dict_entries:
            continue
        entry = next(
            (e for e in dict_entries if e.get("scope") == "user"), dict_entries[0]
        )

        installed = entry.get("gitCommitSha") or entry.get("version")
        if not isinstance(installed, str) or not installed:
            continue
        installed_version = (
            entry.get("version") if isinstance(entry.get("version"), str) else None
        )

        if "@" not in plugin_id:
            continue
        plugin_name, marketplace_name = plugin_id.rsplit("@", 1)

        repo: str | None = None
        path: str | None = None

        manifest_entry = manifests.get(marketplace_name, {}).get(plugin_name)
        manifest_source = (
            manifest_entry.get("source") if isinstance(manifest_entry, dict) else None
        )
        if isinstance(manifest_source, dict):
            ext_repo, ext_path = _extract_marketplace_source(manifest_source)
            if ext_repo:
                repo = ext_repo
                path = ext_path

        if repo is None:
            repo = marketplace_repos.get(marketplace_name)
            entry_decl = entry.get("entryDeclarations")
            rel_source = (
                entry_decl.get("relativeSource")
                if isinstance(entry_decl, dict)
                else None
            )
            if isinstance(rel_source, str):
                path = normalize_rel_path(rel_source)
            elif isinstance(manifest_source, str):
                path = normalize_rel_path(manifest_source)

        if not repo:
            continue

        targets.append(
            Target(
                key=f"claude-plugin:{plugin_id}",
                kind="claude-plugin",
                name=plugin_id,
                repo=repo,
                installed=installed,
                path=path,
                ref=None,
                installed_version=installed_version,
            )
        )
    return targets


def collect_global_skills(
    lock_path: Path,
    skills_dir: Path,
    *,
    lock_required: bool,
) -> list[Target]:
    lock_data = load_json_file(lock_path, required=lock_required)
    if lock_data is None:
        return []
    if not isinstance(lock_data, dict):
        raise ValueError(f"Expected JSON object in {lock_path}")

    skills_map = lock_data.get("skills")
    if not isinstance(skills_map, dict):
        return []

    targets: list[Target] = []
    for name, info in sorted(skills_map.items()):
        if not isinstance(info, dict):
            continue
        if not (skills_dir / name).exists():
            continue

        source_type = info.get("sourceType")
        repo: str | None = None
        if source_type in (None, "github"):
            repo = parse_github_repo(info.get("source")) or parse_github_repo(
                info.get("sourceUrl")
            )
        if not repo:
            continue

        ref_raw = info.get("ref")
        ref = ref_raw.strip() if isinstance(ref_raw, str) and ref_raw.strip() else None

        commit_raw = info.get("commit")
        commit = (
            commit_raw.strip()
            if isinstance(commit_raw, str) and commit_raw.strip()
            else None
        )
        installed = commit or (ref if is_full_sha(ref) else None)
        if not installed:
            continue

        skill_path = info.get("skillPath")
        path: str | None = None
        if isinstance(skill_path, str) and skill_path.strip():
            parent = str(PurePosixPath(skill_path.strip()).parent)
            path = normalize_rel_path(parent)

        targets.append(
            Target(
                key=f"skill:{name}",
                kind="skill",
                name=name,
                repo=repo,
                installed=installed,
                path=path,
                ref=ref,
            )
        )
    return targets


def collect_orca_plugins(orca_plugins_json: Path | None) -> list[Target]:
    if orca_plugins_json is not None:
        data = load_json_file(orca_plugins_json, required=True)
    else:
        try:
            proc = subprocess.run(
                ["orca", "plugin", "list", "--json"],
                capture_output=True,
                text=True,
                check=False,
                timeout=ORCA_TIMEOUT_SECONDS,
            )
        except FileNotFoundError as exc:
            raise RuntimeError("orca CLI not found in PATH") from exc
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError("orca plugin list --json timed out") from exc
        if proc.returncode != 0:
            msg = (
                proc.stderr.strip()
                or proc.stdout.strip()
                or f"orca plugin list --json exited with status {proc.returncode}"
            )
            raise RuntimeError(msg)
        data = json.loads(proc.stdout)

    if isinstance(data, list):
        plugins = data
    elif isinstance(data, dict):
        if data.get("ok") is False:
            raise RuntimeError(
                f"orca plugin list --json returned error: {data.get('error', data)}"
            )
        result = data.get("result")
        if isinstance(result, dict) and isinstance(result.get("plugins"), list):
            plugins = result["plugins"]
        elif isinstance(data.get("plugins"), list):
            plugins = data["plugins"]
        else:
            raise ValueError("Unexpected JSON structure from orca plugin list --json")
    else:
        raise ValueError("Unexpected JSON structure from orca plugin list --json")

    targets: list[Target] = []
    for plugin in plugins:
        if not isinstance(plugin, dict):
            continue
        if plugin.get("bundled"):
            continue
        source = plugin.get("source")
        if not isinstance(source, dict):
            continue
        if source.get("kind") == "bundled":
            continue
        repo = parse_github_repo(source.get("url"))
        resolved_commit = source.get("resolvedCommit")
        plugin_key = plugin.get("pluginKey")
        version = plugin.get("version") if isinstance(plugin.get("version"), str) else None

        # Community-mirror plugins live only as tags "<author>/<repo>/<version>" (no branches).
        # Plugins served straight from the author repo also carry authorRepository; they keep commit comparison.
        author_repo = parse_github_repo(source.get("authorRepository"))
        if (
            source.get("kind") == "marketplace"
            and author_repo
            and repo
            and repo.lower() == ORCA_COMMUNITY_MIRROR
        ):
            if version and isinstance(plugin_key, str) and plugin_key:
                targets.append(
                    Target(
                        key=f"orca-plugin:{plugin_key}",
                        kind="orca-plugin",
                        name=plugin_key,
                        repo=repo,
                        installed=version,
                        installed_version=version,
                        # Mirror tags are all lowercase; matching-refs is case-sensitive.
                        tag_prefix=author_repo.lower(),
                    )
                )
            continue

        if (
            not repo
            or not isinstance(resolved_commit, str)
            or not resolved_commit
            or not isinstance(plugin_key, str)
            or not plugin_key
        ):
            continue

        path = normalize_rel_path(source.get("path"))
        ref_raw = source.get("ref")
        ref = ref_raw.strip() if isinstance(ref_raw, str) and ref_raw.strip() else None

        targets.append(
            Target(
                key=f"orca-plugin:{plugin_key}",
                kind="orca-plugin",
                name=plugin_key,
                repo=repo,
                installed=resolved_commit,
                path=path,
                ref=ref,
                installed_version=version,
            )
        )
    targets.sort(key=lambda item: item.key)
    return targets


class UpstreamResolver:
    def __init__(self, fixture_data: dict[str, Any] | None = None) -> None:
        self._fixture = fixture_data
        self._commit_cache: dict[tuple[str, str | None, str | None], str] = {}
        self._compare_cache: dict[tuple[str, str, str], str | None] = {}

    def _lookup_fixture(self, target: Target) -> Any:
        assert self._fixture is not None
        candidates = [target.key]
        if target.ref and target.path:
            candidates.append(f"{target.repo}@{target.ref}:{target.path}")
        if target.path:
            candidates.append(f"{target.repo}:{target.path}")
        if target.ref:
            candidates.append(f"{target.repo}@{target.ref}")
        candidates.append(target.repo)

        for candidate in candidates:
            if candidate in self._fixture:
                return self._fixture[candidate]
        raise RuntimeError(f"No upstream fixture entry for {target.key} ({target.repo})")

    def fetch_latest(self, target: Target) -> tuple[str, str | None]:
        """Return (latest_sha, optional_compare_status)."""
        if self._fixture is not None:
            entry = self._lookup_fixture(target)
            if target.tag_prefix and isinstance(entry, list):
                latest = latest_version(entry)
                if latest is None:
                    raise RuntimeError(f"No version tags in fixture for {target.key}")
                return latest, None
            if isinstance(entry, str):
                return entry, None
            if isinstance(entry, dict):
                if "error" in entry:
                    raise RuntimeError(str(entry["error"]))
                sha = entry.get("sha") or entry.get("latest")
                if not isinstance(sha, str) or not sha:
                    raise RuntimeError(f"Invalid fixture entry for {target.key}: {entry}")
                status = entry.get("compareStatus")
                return sha, status if isinstance(status, str) else None
            raise RuntimeError(f"Invalid fixture entry for {target.key}: {entry!r}")

        if target.tag_prefix:
            return self._fetch_latest_tag(target), None

        cache_key = (target.repo, target.ref, target.path)
        if cache_key in self._commit_cache:
            return self._commit_cache[cache_key], None

        params: dict[str, str] = {"per_page": "1"}
        if target.ref:
            params["sha"] = target.ref
        if target.path:
            params["path"] = target.path
        endpoint = f"repos/{target.repo}/commits?{urllib.parse.urlencode(params)}"

        try:
            proc = subprocess.run(
                ["gh", "api", endpoint],
                capture_output=True,
                text=True,
                check=False,
                timeout=GH_TIMEOUT_SECONDS,
            )
        except FileNotFoundError as exc:
            raise RuntimeError("gh CLI not found in PATH") from exc
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError(f"gh api timed out for {endpoint}") from exc

        if proc.returncode != 0:
            msg = proc.stderr.strip() or proc.stdout.strip() or f"gh api exited {proc.returncode}"
            raise RuntimeError(f"gh api failed for {target.key} ({endpoint}): {msg}")

        payload = json.loads(proc.stdout)
        if not isinstance(payload, list) or not payload:
            raise RuntimeError(f"No commits returned for {target.key} ({endpoint})")
        sha = payload[0].get("sha") if isinstance(payload[0], dict) else None
        if not isinstance(sha, str) or not sha:
            raise RuntimeError(f"Missing commit sha for {target.key} ({endpoint})")

        self._commit_cache[cache_key] = sha
        return sha, None

    def _fetch_latest_tag(self, target: Target) -> str:
        prefix = f"{target.tag_prefix}/"
        # Trailing slash keeps "<repo>-other/" tags out of the match.
        endpoint = f"repos/{target.repo}/git/matching-refs/tags/{prefix}"
        try:
            proc = subprocess.run(
                ["gh", "api", "--paginate", endpoint, "--jq", ".[].ref"],
                capture_output=True,
                text=True,
                check=False,
                timeout=GH_TIMEOUT_SECONDS,
            )
        except FileNotFoundError as exc:
            raise RuntimeError("gh CLI not found in PATH") from exc
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError(f"gh api timed out for {endpoint}") from exc

        if proc.returncode != 0:
            msg = proc.stderr.strip() or proc.stdout.strip() or f"gh api exited {proc.returncode}"
            raise RuntimeError(f"gh api failed for {target.key} ({endpoint}): {msg}")

        ref_prefix = f"refs/tags/{prefix}"
        versions = [
            line.strip()[len(ref_prefix) :]
            for line in proc.stdout.splitlines()
            if line.strip().startswith(ref_prefix)
        ]
        latest = latest_version(versions)
        if latest is None:
            raise RuntimeError(f"No version tags returned for {target.key} ({endpoint})")
        return latest

    def compare_status(self, repo: str, base: str, head: str) -> str | None:
        if self._fixture is not None:
            return None
        cache_key = (repo, base, head)
        if cache_key in self._compare_cache:
            return self._compare_cache[cache_key]

        endpoint = f"repos/{repo}/compare/{base}...{head}"
        try:
            proc = subprocess.run(
                ["gh", "api", endpoint],
                capture_output=True,
                text=True,
                check=False,
                timeout=GH_TIMEOUT_SECONDS,
            )
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError(f"gh api timed out for {endpoint}") from exc

        if proc.returncode != 0:
            stderr = proc.stderr.strip()
            if "HTTP 404" in stderr or '"status":"404"' in proc.stdout:
                self._compare_cache[cache_key] = None
                return None
            msg = stderr or proc.stdout.strip() or f"gh api exited {proc.returncode}"
            raise RuntimeError(f"gh api failed for {endpoint}: {msg}")

        payload = json.loads(proc.stdout)
        status = payload.get("status") if isinstance(payload, dict) else None
        result = status if isinstance(status, str) else None
        self._compare_cache[cache_key] = result
        return result


def evaluate_targets(
    targets: list[Target],
    reported: dict[str, dict[str, str]],
    resolver: UpstreamResolver,
) -> tuple[list[dict[str, Any]], list[str]]:
    updates: list[dict[str, Any]] = []
    errors: list[str] = []

    for target in targets:
        try:
            latest, fixture_status = resolver.fetch_latest(target)
        except Exception as exc:
            errors.append(f"{target.key}: {exc}")
            continue

        if target.tag_prefix:
            if not is_newer_version(latest, target.installed):
                continue
        elif latest == target.installed:
            continue

        # Path-scoped commits can precede a newer repo-wide installed commit SHA.
        if target.path and is_full_sha(target.installed) and is_full_sha(latest):
            try:
                status = fixture_status or resolver.compare_status(
                    target.repo, target.installed, latest
                )
            except Exception as exc:
                errors.append(f"{target.key}: {exc}")
                continue
            if status in ("behind", "identical"):
                continue

        prev = reported.get(target.key)
        if isinstance(prev, dict) and prev.get("latest") == latest:
            continue

        updates.append(
            {
                "key": target.key,
                "kind": target.kind,
                "name": target.name,
                "repo": target.repo,
                "path": target.path,
                "ref": target.ref,
                "installed": target.installed,
                "installedVersion": target.installed_version,
                "latest": latest,
                "url": (
                    f"https://github.com/{target.tag_prefix}"
                    if target.tag_prefix
                    else f"https://github.com/{target.repo}/commit/{latest}"
                ),
            }
        )

    return updates, errors


def collect_installed_skill_names(
    claude_plugins_path: Path | None,
    scan_dirs: list[Path],
) -> set[str]:
    """Snapshot installed skill names by scanning actual SKILL.md directories.

    Does not inspect .skill-lock.json so it remains orthogonal to config-ledger/drift.py.
    """
    roots: list[Path] = []
    if claude_plugins_path is not None and claude_plugins_path.is_file():
        try:
            data = json.loads(claude_plugins_path.read_text(encoding="utf-8"))
        except (OSError, UnicodeDecodeError, json.JSONDecodeError):
            data = None
        plugins_map = data.get("plugins") if isinstance(data, dict) else None
        if isinstance(plugins_map, dict):
            for entries in plugins_map.values():
                if not isinstance(entries, list):
                    continue
                for entry in entries:
                    if not isinstance(entry, dict):
                        continue
                    install_path = entry.get("installPath")
                    if isinstance(install_path, str) and install_path:
                        p = Path(install_path)
                        if p.is_dir():
                            roots.append(p)

    for directory in scan_dirs:
        if directory.is_dir():
            roots.append(directory)

    skills: set[str] = set()
    for root_dir in roots:
        visited_real_dirs: set[str] = set()
        for dirpath, dirnames, filenames in os.walk(root_dir, followlinks=True):
            real_dir = os.path.realpath(dirpath)
            if real_dir in visited_real_dirs:
                dirnames[:] = []
                continue
            visited_real_dirs.add(real_dir)
            if "SKILL.md" in filenames:
                name = os.path.basename(dirpath)
                if name:
                    skills.add(name)
    return skills


def collect_reference_files(
    orca_ops_dir: Path,
    home_dir: Path,
    extra_ref_paths: list[Path] | None = None,
) -> list[Path]:
    candidates: list[Path] = []
    if (orca_ops_dir / "bots").is_dir():
        candidates.extend(sorted((orca_ops_dir / "bots").glob("*/SOUL.md")))
        candidates.extend(sorted((orca_ops_dir / "bots").glob("*/team/*")))
    if (home_dir / ".orca/bots").is_dir():
        candidates.extend(sorted((home_dir / ".orca/bots").glob("*/SOUL.md")))
        candidates.extend(sorted((home_dir / ".orca/bots").glob("*/team/*")))
    candidates.append(home_dir / ".agents/AGENTS.md")
    if (orca_ops_dir / "automations").is_dir():
        candidates.extend(sorted((orca_ops_dir / "automations").glob("*.md")))
    if (home_dir / ".claude/hooks").is_dir():
        candidates.extend(sorted((home_dir / ".claude/hooks").glob("*")))
    if extra_ref_paths:
        for extra in extra_ref_paths:
            if extra.is_dir():
                candidates.extend(sorted(p for p in extra.rglob("*") if p.is_file()))
            else:
                candidates.append(extra)

    targets: list[Path] = []
    seen_realpaths: set[str] = set()
    for path in candidates:
        if not path.is_file():
            continue
        real_path = os.path.realpath(path)
        if real_path in seen_realpaths:
            continue
        seen_realpaths.add(real_path)
        targets.append(path)
    return targets


def find_vanished_skill_references(
    vanished_names: list[str],
    reference_files: list[Path],
) -> list[dict[str, Any]]:
    results: list[dict[str, Any]] = []
    for skill in vanished_names:
        pattern = re.compile(
            r"(?<![A-Za-z0-9_-])" + re.escape(skill) + r"(?![A-Za-z0-9_-])"
        )
        refs: list[dict[str, Any]] = []
        for path in reference_files:
            try:
                text = path.read_text(encoding="utf-8", errors="replace")
            except OSError:
                continue
            for lineno, line in enumerate(text.splitlines(), start=1):
                if pattern.search(line):
                    refs.append(
                        {
                            "file": str(path),
                            "line": lineno,
                            "text": line.rstrip(),
                        }
                    )
        results.append({"skill": skill, "references": refs})
    return results


def _emit_error(
    state_path: Path,
    state: dict[str, Any],
    updates: list[dict[str, Any]],
    errors: list[str],
    vanished_skills: list[dict[str, Any]] | None = None,
) -> int:
    recorded_errors = list(errors)
    state["lastError"] = {"at": utc_now_iso(), "errors": recorded_errors}
    try:
        save_state(state_path, state)
    except Exception as exc:
        recorded_errors.append(f"failed to persist state: {exc}")

    print(
        json.dumps(
            {
                "status": "ERROR",
                "updates": updates,
                "vanishedSkills": vanished_skills or [],
                "errors": recorded_errors,
            },
            ensure_ascii=False,
            indent=2,
        )
    )
    return 0


def cmd_check(args: argparse.Namespace) -> int:
    state = load_state(args.state_file)
    try:
        fixture_data: dict[str, Any] | None = None
        if args.upstream_fixture is not None:
            raw_fixture = load_json_file(args.upstream_fixture, required=True)
            if not isinstance(raw_fixture, dict):
                raise ValueError(
                    f"Expected JSON object in upstream fixture: {args.upstream_fixture}"
                )
            fixture_data = raw_fixture

        home_dir = args.home_dir or Path.home()
        orca_ops_dir = args.orca_ops_dir or REPO_ROOT
        explicit_fixture_mode = (
            args.home_dir is None
            and (args.skills_dir is not None or args.claude_plugins is not None)
        )

        claude_plugins_path = args.claude_plugins or (
            home_dir / ".claude/plugins/installed_plugins.json"
            if args.home_dir is not None
            else DEFAULT_CLAUDE_PLUGINS
        )
        claude_settings_path = args.claude_settings or (
            home_dir / ".claude/settings.json"
            if args.home_dir is not None
            else DEFAULT_CLAUDE_SETTINGS
        )
        claude_marketplaces_path = args.claude_marketplaces or (
            home_dir / ".claude/plugins/known_marketplaces.json"
            if args.home_dir is not None
            else DEFAULT_CLAUDE_MARKETPLACES
        )
        skill_lock_path = args.skill_lock or (
            home_dir / ".agents/.skill-lock.json"
            if args.home_dir is not None
            else DEFAULT_SKILL_LOCK
        )
        skills_dir = args.skills_dir or (
            home_dir / ".agents/skills"
            if args.home_dir is not None
            else DEFAULT_SKILLS_DIR
        )

        scan_dirs: list[Path] = [skills_dir]
        if args.claude_skills_dir is not None:
            scan_dirs.append(args.claude_skills_dir)
        elif not explicit_fixture_mode:
            scan_dirs.append(home_dir / ".claude/skills")
        if args.agy_plugins_dir is not None:
            scan_dirs.append(args.agy_plugins_dir)
        elif not explicit_fixture_mode:
            scan_dirs.append(home_dir / ".gemini/config/plugins")
        if args.agy_skills_dir is not None:
            scan_dirs.append(args.agy_skills_dir)
        elif not explicit_fixture_mode:
            scan_dirs.append(home_dir / ".gemini/config/skills")

        targets: list[Target] = []
        errors: list[str] = []

        for label, collector in (
            (
                "claude-plugins",
                lambda: collect_claude_plugins(
                    claude_plugins_path,
                    claude_settings_path,
                    claude_marketplaces_path,
                    plugins_required=args.claude_plugins is not None,
                    settings_required=args.claude_settings is not None,
                    marketplaces_required=args.claude_marketplaces is not None,
                ),
            ),
            (
                "global-skills",
                lambda: collect_global_skills(
                    skill_lock_path,
                    skills_dir,
                    lock_required=args.skill_lock is not None,
                ),
            ),
            (
                "orca-plugins",
                lambda: collect_orca_plugins(args.orca_plugins_json),
            ),
        ):
            try:
                targets.extend(collector())
            except Exception as exc:
                errors.append(f"{label}: {exc}")

        state_dirty = False
        vanished_skills: list[dict[str, Any]] = []
        try:
            current_skills = collect_installed_skill_names(claude_plugins_path, scan_dirs)
            prev_known = state.get("knownSkills")
            if prev_known is None:
                state["knownSkills"] = sorted(current_skills)
                state_dirty = True
            else:
                prev_set = set(prev_known)
                vanished_names = sorted(prev_set - current_skills)
                if current_skills - prev_set:
                    state["knownSkills"] = sorted(prev_set | current_skills)
                    state_dirty = True
                if vanished_names:
                    ref_files = collect_reference_files(
                        orca_ops_dir, home_dir, args.ref_path
                    )
                    vanished_skills = find_vanished_skill_references(
                        vanished_names, ref_files
                    )
        except Exception as exc:
            errors.append(f"vanished-skills: {exc}")

        resolver = UpstreamResolver(fixture_data=fixture_data)
        updates, fetch_errors = evaluate_targets(targets, state["reported"], resolver)
        errors.extend(fetch_errors)

        if errors:
            return _emit_error(args.state_file, state, updates, errors, vanished_skills)

        if state.get("lastError") is not None:
            state["lastError"] = None
            state_dirty = True

        if state_dirty:
            save_state(args.state_file, state)

        if updates or vanished_skills:
            print(
                json.dumps(
                    {
                        "status": "UPDATES",
                        "updates": updates,
                        "vanishedSkills": vanished_skills,
                        "errors": [],
                    },
                    ensure_ascii=False,
                    indent=2,
                )
            )
            return 0

        if args.verbose:
            print(
                json.dumps(
                    {
                        "status": "NO_UPDATES",
                        "updates": [],
                        "vanishedSkills": [],
                        "errors": [],
                    },
                    ensure_ascii=False,
                    indent=2,
                )
            )
        return 1
    except Exception as exc:
        return _emit_error(
            args.state_file,
            state,
            [],
            [f"{type(exc).__name__}: {exc}"],
            [],
        )


def parse_mark_payload(raw_text: str) -> tuple[list[tuple[str, str]], list[str]]:
    data = json.loads(raw_text)
    vanished_ack: list[str] = []
    if isinstance(data, dict) and isinstance(data.get("vanishedSkills"), list):
        for entry in data["vanishedSkills"]:
            if isinstance(entry, dict) and isinstance(entry.get("skill"), str) and entry["skill"]:
                vanished_ack.append(entry["skill"])
            elif isinstance(entry, str) and entry:
                vanished_ack.append(entry)

    items: list[Any]
    if isinstance(data, dict) and isinstance(data.get("updates"), list):
        items = data["updates"]
    elif isinstance(data, list):
        items = data
    elif isinstance(data, dict):
        pairs: list[tuple[str, str]] = []
        for k, v in data.items():
            if k in ("status", "errors", "vanishedSkills"):
                continue
            if not isinstance(v, str) or not v:
                raise ValueError(f"Expected string latest value for key {k!r}")
            pairs.append((str(k), v))
        return pairs, vanished_ack
    else:
        raise ValueError("Unsupported JSON payload for mark --from-json")

    pairs = []
    for item in items:
        if not isinstance(item, dict):
            raise ValueError(f"Expected object in updates list, got {type(item).__name__}")
        key = item.get("key")
        latest = item.get("latest")
        if not isinstance(key, str) or not key or not isinstance(latest, str) or not latest:
            raise ValueError(f"Missing 'key' or 'latest' in update item: {item!r}")
        pairs.append((key, latest))
    return pairs, vanished_ack


def parse_mark_json(raw_text: str) -> list[tuple[str, str]]:
    pairs, _ = parse_mark_payload(raw_text)
    return pairs


def parse_pair_arg(raw: str) -> tuple[str, str]:
    if "=" not in raw:
        raise ValueError(f"Expected <key>=<latest> pair, got: {raw!r}")
    key, latest = raw.split("=", 1)
    if not key or not latest:
        raise ValueError(f"Both key and latest must be non-empty in: {raw!r}")
    return key, latest


def cmd_mark(args: argparse.Namespace) -> int:
    if args.from_json is None and not args.pairs and not args.ack_vanished:
        print(
            "error: provide --from-json, --ack-vanished, or at least one <key>=<latest> pair",
            file=sys.stderr,
        )
        return 2

    pairs: list[tuple[str, str]] = []
    vanished_ack: list[str] = list(args.ack_vanished)
    if args.from_json is not None:
        if args.from_json == "-":
            raw_text = sys.stdin.read()
        else:
            raw_text = Path(args.from_json).read_text(encoding="utf-8")
        json_pairs, json_vanished = parse_mark_payload(raw_text)
        pairs.extend(json_pairs)
        vanished_ack.extend(json_vanished)

    for raw_pair in args.pairs:
        pairs.append(parse_pair_arg(raw_pair))

    state = load_state(args.state_file)
    now = utc_now_iso()
    for key, latest in pairs:
        state["reported"][key] = {"latest": latest, "reportedAt": now}
    if vanished_ack and isinstance(state.get("knownSkills"), list):
        ack_set = set(vanished_ack)
        state["knownSkills"] = [s for s in state["knownSkills"] if s not in ack_set]
    save_state(args.state_file, state)
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    subparsers = parser.add_subparsers(dest="command", required=True)

    check_parser = subparsers.add_parser(
        "check", help="Check installed skills/plugins for unreported upstream updates"
    )
    check_parser.add_argument("--state-file", type=Path, default=DEFAULT_STATE_FILE)
    check_parser.add_argument("--home-dir", type=Path, default=None)
    check_parser.add_argument("--orca-ops-dir", type=Path, default=None)
    check_parser.add_argument("--claude-plugins", type=Path, default=None)
    check_parser.add_argument("--claude-settings", type=Path, default=None)
    check_parser.add_argument("--claude-marketplaces", type=Path, default=None)
    check_parser.add_argument("--skill-lock", type=Path, default=None)
    check_parser.add_argument("--skills-dir", type=Path, default=None)
    check_parser.add_argument("--claude-skills-dir", type=Path, default=None)
    check_parser.add_argument("--agy-plugins-dir", type=Path, default=None)
    check_parser.add_argument("--agy-skills-dir", type=Path, default=None)
    check_parser.add_argument("--ref-path", type=Path, action="append", default=None)
    check_parser.add_argument("--orca-plugins-json", type=Path, default=None)
    check_parser.add_argument("--upstream-fixture", type=Path, default=None)
    check_parser.add_argument("--verbose", action="store_true")
    check_parser.set_defaults(func=cmd_check)

    mark_parser = subparsers.add_parser(
        "mark", help="Record reported latest versions and acknowledged vanished skills"
    )
    mark_parser.add_argument("--state-file", type=Path, default=DEFAULT_STATE_FILE)
    mark_parser.add_argument(
        "--from-json",
        default=None,
        help="Path to JSON output from check (or '-' for stdin)",
    )
    mark_parser.add_argument(
        "--ack-vanished",
        action="append",
        default=[],
        metavar="SKILL",
        help="Acknowledge a disappeared skill name so it is removed from knownSkills",
    )
    mark_parser.add_argument(
        "pairs",
        nargs="*",
        metavar="KEY=LATEST",
        help="One or more <item_key>=<latest> pairs to mark as reported",
    )
    mark_parser.set_defaults(func=cmd_mark)

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
