---
trigger: model_decision
description: "Read whenever running any pstack skill (/poteto-mode, /setup-pstack, /reframe, /swarm, /arena, /interrogate, /unslop, etc.) or poteto-agent in Antigravity. Maps Cursor/Claude Code tool names, subagent fields, model tiers, and paths in upstream pstack to Antigravity."
---

# pstack in Antigravity

Upstream pstack lives unmodified at `<HOME>/.claude/plugins/marketplaces/cursor-plugins/pstack` (`<pstack>`). pstack skills use Cursor names and mention `docs/harness/claude-code.md`. In Antigravity, map every Cursor or Claude Code reference with the tables below instead. If a Cursor field has no row, drop it and say so. Never pass a field or model slug that Antigravity's tool schema rejects.

## Tools

| Cursor / Claude Code | Antigravity |
| --- | --- |
| `Task` / `Agent` | `invoke_subagent` |
| `AskQuestion` / `AskUserQuestion` | `ask_question`. In `-p` (print) mode, ask in plain text. |
| Open a todolist / `TodoWrite` | `update_steps` |
| Run another pstack skill (`/name` or "the **name** skill") | `read_file` `<pstack>/skills/<name>/SKILL.md` and follow it. When telling the user to invoke a pstack skill, write `/pstack:<name>`. |
| `Grep`, `Glob` | `run_command` with `rg` / `fd`. |
| `Read`, `Write`, `Edit`, `Bash` | `read_file`, `write_file`, `edit_file`, `run_command`. |

## Subagent fields

| Cursor / Claude Code | Antigravity |
| --- | --- |
| `subagent_type: generalPurpose` | `TypeName: "self"` |
| `poteto-agent` | `TypeName: "poteto-agent"` (loaded from `~/.gemini/config/agents/poteto-agent.md`, since upstream's `model: claude-opus-5-5-xhigh-fast` is skipped by Antigravity) |
| `comment-sicko` | `TypeName: "comment-sicko"` (loaded directly from upstream pstack) |
| `readonly: true` | `TypeName: "research"` (built-in read-only sandbox subagent with no network) |
| `readonly: false` | `TypeName: "self"` or `"poteto-agent"` |
| `environment: "cloud"` | `Workspace: "branch"` (isolated clone) or `"share"` (git worktree equivalent). Name the branch or commit in `Prompt`. |
| `environment: "local"` | `Workspace: "inherit"` (default) |
| `cloud_base_branch: <b>` | Tell the subagent to check out `<b>` first. |
| `run_in_background: true` | Omit (`invoke_subagent` runs asynchronously in the background by default and wakes you on completion). |
| `resume` | `send_message(Recipient="<conversationId>", Message="...")` |
| `file_attachments` | List absolute paths in `Prompt`. |

## Models

`invoke_subagent`'s `Model` accepts only four tiers: `inherit`, `flash_lite`, `flash`, `pro`. Never pass raw Cursor slugs (such as `claude-opus-5-5-xhigh-fast`, `claude-fable-5-2-high`, or `gemini-4-neon-xhigh`) to `invoke_subagent`.

| Cursor | Antigravity (`invoke_subagent`) |
| --- | --- |
| `claude-opus-5-5-xhigh-fast`, `gemini-4-neon-xhigh`, or primary coding/design roles | `Model: "pro"` (or `"inherit"` when the session is already on a top-tier model) |
| `claude-opus-5-5-high-fast`, `swarm workers`, verification | `Model: "inherit"` or `"flash"` |
| Trivial high-volume tasks | `Model: "flash_lite"` |
| `auto`, `inherit-parent` | `Model: "inherit"` (or omit) |
| `~/.cursor/rules/pstack-models.mdc` | `~/.gemini/config/rules/pstack-models.md` with required YAML frontmatter `trigger: always_on` (files without valid `trigger` frontmatter are silently discarded by Antigravity). |

For diverse cross-vendor panels (`arena`, `interrogate`): `invoke_subagent` cannot pick concrete vendor slugs. Note this limitation, or use `swarm(action="add", model="<id>")` with concrete IDs from `agy models` only when the user explicitly wants a multi-model swarm session.

## Paths

| Cursor | Antigravity |
| --- | --- |
| `.cursor/skills/`, `~/.cursor/skills/` | `.agents/skills/`, `~/.gemini/config/skills/` |
| `~/.cursor/plugins/`, `.cursor-plugin/plugin.json` | `~/.gemini/config/plugins/` (and upstream pstack at `<HOME>/.claude/plugins/marketplaces/cursor-plugins/pstack`) |
| `.cursor/rules/*.mdc` | `AGENTS.md`, `GEMINI.md`, or `.agents/rules/*.md` (must include `trigger:` frontmatter) |
| `https://github.com/cursor/plugins/blob/main/pstack/<path>` | Read local `<pstack>/<path>` when present instead of fetching. |
| `~/.cursor/projects/<slug>/agent-transcripts/` | `~/.gemini/antigravity-cli/brain/<conversation-id>/.system_generated/logs/transcript.jsonl` (CLI) or `~/.gemini/antigravity/brain/<conversation-id>/...` (App). |

## Cursor-only and `cursor-team-kit` features

When a step requires a Cursor-only feature, write one line `Skipped in Antigravity: <step>. <reason>.` and continue to the next step without stopping.

- **Cursor Automations** (`automations/benny/`, `update_state`, `api2.cursor.sh/automations`, `SendToUser` secret requests): skip with the line.
- **Bugbot**: triage existing PR comments via `gh`; skip starting, waiting for, or configuring Bugbot when absent.
- **`cursor-team-kit`** (`/deslop`, `control-ui`, `control-cli`): if not installed, perform the equivalent check directly (`control-ui` can use Antigravity's browser tools or `/browser`; `control-cli` via `run_command`).
- **Built-in PR tool**: use `gh` CLI directly (not a skip).
