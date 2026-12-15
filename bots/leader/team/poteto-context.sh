#!/bin/sh
# Team rule, one source of truth: every turn of every team bot runs under poteto-mode.
# Each bot's .claude/settings.json calls this as a UserPromptSubmit hook; stdout becomes context.
root=$(/usr/bin/env jq -r '.plugins["pstack@cursor-plugins"][0].installPath // empty' "$HOME/.claude/plugins/installed_plugins.json" 2>/dev/null)
if [ -z "$root" ] || [ ! -f "$root/skills/poteto-mode/SKILL.md" ]; then
  echo "チーム規則: poteto-mode が見つかりません。作業を始める前にオーナーへ pstack プラグインの再インストールを頼んでください。"
  exit 0
fi
cat <<EOF
チーム規則(省略不可): このターンの作業を始める前に $root/skills/poteto-mode/SKILL.md を全部読み、その規則に従う。同じセッションですでに読んでいれば読み直さなくてよい。
workerや他のエージェントを起動するときは、kickoffの1行目を次の1文そのままにする。
Read $root/skills/poteto-mode/worker.md before anything else.
EOF
