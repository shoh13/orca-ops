# 環境復旧ガイド

新しい端末で Orca の運用環境をこのリポジトリから再現する手順をまとめます。このリポジトリのクローン先を `<ORCA_OPS_DIR>` と表記します。

## 1. Orca プラグインの導入

`orca plugin list` で管理している公開プラグインは次の 5 本です。

| プラグイン ID | 種別 | ソース URL | 導入方法 |
| --- | --- | --- | --- |
| `stablyai.orca-github-vscode-theme` | 同梱（official） | Orca 同梱 | 追加インストール不要（有効化のみ） |
| `stablyai.orca-vscode-default-themes` | 同梱（official） | Orca 同梱 | 追加インストール不要（有効化のみ） |
| `stablyai.orca-nix` | 公式カタログ（official） | `https://github.com/stablyai/orca-plugins.git`（`plugins/nix`） | `orca plugin install stablyai.orca-nix` |
| `andoshin11.milestone` | 外部カタログ（trusted-worker） | カタログ `https://github.com/andoshin11/orca-plugins` / 本体 `https://github.com/andoshin11/orca-milestone` | 下のコマンドでカタログ追加後に導入 |
| `shoh13.ponytail-board` | Git 直接（trusted-worker） | `https://github.com/shoh13/orca-plugin-ponytail-board` | `orca plugin install https://github.com/shoh13/orca-plugin-ponytail-board` |

外部カタログと各プラグインの導入コマンドは次のとおりです。コードを実行するプラグインや外部カタログ追加では初回に `approval_required` とフィンガープリントが表示されるため、内容を確認したうえで `--approve <fingerprint>` を付けて再実行します。

```sh
orca plugin install stablyai.orca-nix
orca plugin catalog add https://github.com/andoshin11/orca-plugins
orca plugin install andoshin11.milestone
orca plugin install https://github.com/shoh13/orca-plugin-ponytail-board
```

## 2. `~/.agents/AGENTS.md` の配置とシンボリックリンク

`~/.agents/AGENTS.md` には個人の Notion ページ URL を含むため、この公開リポジトリにはコミットしていません。

1. 非公開バックアップから `~/.agents/AGENTS.md` を復元する。
2. Claude Code と Codex が同じファイルを共有できるよう、次のシンボリックリンクを作成する。

```sh
mkdir -p "$HOME/.agents" "$HOME/.claude" "$HOME/.codex"
ln -sfn "$HOME/.agents/AGENTS.md" "$HOME/.claude/CLAUDE.md"
ln -sfn "$HOME/.agents/AGENTS.md" "$HOME/.codex/AGENTS.md"
```

## 3. 補助スクリプトの配置

オートメーションが呼び出す 2 本のスクリプトを所定の場所へコピーし、実行権限を付けます。

### `check_open_prs.py`（`automations/oboro-skills-pr-inspect.md` 用）

```sh
mkdir -p "$HOME/.local/state/oboro-pr-inspect"
cp "<ORCA_OPS_DIR>/scripts/check_open_prs.py" "$HOME/.local/state/oboro-pr-inspect/check_open_prs.py"
chmod +x "$HOME/.local/state/oboro-pr-inspect/check_open_prs.py"
```

### `pstack-sync-check.sh`（`automations/antigravity-pstack-sync.md` 用）

```sh
mkdir -p "$HOME/.gemini/config/scripts"
cp "<ORCA_OPS_DIR>/scripts/pstack-sync-check.sh" "$HOME/.gemini/config/scripts/pstack-sync-check.sh"
chmod +x "$HOME/.gemini/config/scripts/pstack-sync-check.sh"
```

## 4. Antigravity 用 pstack アダプタの配置

事前に Claude Code のマーケットプレイスから `pstack@cursor-plugins` をインストールし、`~/.claude/plugins/marketplaces/cursor-plugins/pstack` が存在する状態にします。

次の 3 ファイルは配置時に `<HOME>` を実環境の絶対ホームパス（`"$HOME"`）へ展開して配置します。`plugins.json` などは絶対パスで読み込まれるため、`~` のままにはしません。

```sh
mkdir -p "$HOME/.gemini/config/rules" "$HOME/.gemini/config/agents"

sed "s|<HOME>|$HOME|g" "<ORCA_OPS_DIR>/config/antigravity/rules/pstack-antigravity.md" \
  > "$HOME/.gemini/config/rules/pstack-antigravity.md"

sed "s|<HOME>|$HOME|g" "<ORCA_OPS_DIR>/config/antigravity/agents/poteto-agent.md" \
  > "$HOME/.gemini/config/agents/poteto-agent.md"

sed "s|<HOME>|$HOME|g" "<ORCA_OPS_DIR>/config/antigravity/plugins.json.example" \
  > "$HOME/.gemini/config/plugins.json"
```

配置後、次のコマンドで `SMOKE=PASS` と `STATE_SAVED` を確認します。

```sh
"$HOME/.gemini/config/scripts/pstack-sync-check.sh" --no-update --smoke --mark-synced
```

## 5. Bot の `.claude/settings.json` フック設定

チーム bot の各ターンで `poteto-mode` の規則を読み込むため、`config/bot-claude-settings.json.example` の `<ORCA_OPS_DIR>` をこのリポジトリの絶対パスへ置換し、各 bot ディレクトリ配下の `.claude/settings.json` へ配置します。参照先はリポジトリ内の単一のファイル `bots/leader/team/poteto-context.sh` に統一します。

```sh
ORCA_OPS_DIR="<ORCA_OPS_DIR>"
BOT_DIR="$HOME/.orca/bots/<bot-name>"

mkdir -p "$BOT_DIR/.claude"
sed "s|<ORCA_OPS_DIR>|$ORCA_OPS_DIR|g" "$ORCA_OPS_DIR/config/bot-claude-settings.json.example" \
  > "$BOT_DIR/.claude/settings.json"
```

## 6. `~/.claude/orca.md` と `~/.claude/settings.json` の安全マージ

Orca 上の Claude Code セッションだけで追加指示を読み込むため、`config/claude-orca.md` を `~/.claude/orca.md` へ配置します。

```sh
mkdir -p "$HOME/.claude"
cp "<ORCA_OPS_DIR>/config/claude-orca.md" "$HOME/.claude/orca.md"
```

オーナーが管理する `~/.claude/settings.json` のキー定義（`SessionStart` フック・`PreToolUse` フック・権限・モデル・プラグイン設定など）は `config/claude-settings.json` に置いています。`~/.claude/settings.json` はシンボリックリンクにせず、次のスクリプトで安全に足し合わせます。Orca が書いた `hooks` や既存の `env`・`statusLine` などは残し、配列は和集合にしたうえで、書き換える前に `~/.local/state/orca-ops/settings-backups/` へバックアップを保存します。

```sh
python3 "<ORCA_OPS_DIR>/scripts/merge-claude-settings.py" --dry-run
python3 "<ORCA_OPS_DIR>/scripts/merge-claude-settings.py"
```

`hooks.SessionStart` に追加されるフック定義は次のとおりです。Orca の環境変数が設定されているセッションでのみ `~/.claude/orca.md` を出力します。

```json
{
  "hooks": [
    {
      "type": "command",
      "command": "if [ -n \"${ORCA_PANE_KEY-}${ORCA_AGENT_PANE-}${ORCA_AGENT_SESSION_ID-}${ORCA_APP_VERSION-}\" ]; then cat \"$HOME/.claude/orca.md\"; fi",
      "timeout": 10
    }
  ]
}
```

## 7. コミットしない実行時状態ファイル

次の状態ファイルとスナップショットは実行時に自動生成されるため、このリポジトリには含めません。

- `~/.local/state/oboro-pr-inspect/seen.json`（`check_open_prs.py mark` 実行時に生成）
- `~/.local/state/orca-ops/settings-backups/`（`merge-claude-settings.py` 実行時に生成）
- `~/.gemini/config/scripts/.pstack-sync-state.json`（`pstack-sync-check.sh` 実行時に生成）
- `~/.gemini/config/scripts/.pstack-last-synced/`（`pstack-sync-check.sh` 実行時に生成）
