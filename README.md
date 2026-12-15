# orca-ops

個人の Orca 運用設定・オートメーション定義・bot 定義・チーム用スクリプトを管理するプライベートリポジトリです。

## 目的

- 定期実行している Orca オートメーションのプロンプトと設定を版管理する
- チーム運用に使う bot の指示書（`SOUL.md`）や補助スクリプト、運用メモを一元管理する
- 端末移行や復旧時に運用設定を参照・再現できる状態を保つ

## ディレクトリ構成

```text
.
├── automations/          # 定期実行オートメーションの定義と一覧
│   ├── README.md
│   ├── antigravity-pstack-sync.md
│   ├── oboro-skills-pr-inspect.md
│   ├── plugin-daily-update.md
│   └── skills-and-plugins-inventory.md
├── bots/
│   └── leader/           # Leader bot の定義とチームスクリプト
│       ├── SOUL.md
│       └── team/
│           ├── merge-gate.sh
│           └── poteto-context.sh
├── config/               # Orca 設定ファイル
│   └── keybindings.json
└── docs/                 # 運用・チーム構成ドキュメント
    └── team.md
```

## 含めないもの

セキュリティおよびノイズ防止のため、以下はこのリポジトリに含めません。

- シークレット・認証情報（`~/.orca/bot-tool-credentials/`、API キー、トークン、`.env` 等）
- bot の個人記憶・日次ログ（`MEMORY.md`、`memory/journal/`、`journal/`）
- bot のランタイム定義・状態（`bot.json`）
- Orca が自動生成するファイルやキャッシュ、セッション履歴、単発の一時タスク
