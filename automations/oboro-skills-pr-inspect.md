# oboro-skills の PR 点検

## 設定

- ID: `e1e519d3-2089-4a9b-a1ec-75edd5bd1653`
- 有効: `true`
- スケジュール: 毎時 15 分（`Asia/Tokyo` / `FREQ=HOURLY;BYMINUTE=15`）。PR への追加の push を拾うために残している
- GitHub イベント（`shoh13/oboro-skills`、`github:184767989:1463115896`）:
  - `github.pr_opened`（`from=me`）: 自分が PR を開いたとき
  - `github.pr_ready`: draft の PR が ready for review になったとき
- 未実行時: `run_once_within_grace`（猶予 `720` 分）
- エージェント: `claude`
- 実行方式: `runsIn: new` / `resultsTo: chat` / `workspaceMode: existing`
- Precheck: タイムアウト `30s`、`python3 ~/repo/01_dev/orca-ops/scripts/check_open_prs.py check`

## プロンプト

`shoh13/oboro-skills` の未点検のオープン PR（非ドラフト）を読み取りだけで点検し、日本語で報告する。GitHub にはコメント・レビュー・ラベルなど一切書き込まない。eval（`claude plugin eval`、`scripts/eval_uplift.py`）は実行しない。

1. `python3 ~/repo/01_dev/orca-ops/scripts/check_open_prs.py check` を実行し、未点検の非ドラフト PR（番号と `headRefOid`）を得る。
   - 終了コードが `1`（未点検 PR もエラーもなし）のとき: 「未点検 PR なし」と 1 行だけ書いて終える。
   - 終了コードが `0` で `status` が `"ERROR"` のとき: `errors` の内容（PR 一覧の取得に失敗した旨とエラー詳細）を簡潔に報告して終える。`mark` は実行しない。
   - 終了コードが `0` で `status` が `"PENDING"` のとき: `prs` の各項目について次の手順へ進む。
2. 各 PR について `gh pr view <番号> -R shoh13/oboro-skills` と `gh pr diff <番号> -R shoh13/oboro-skills` で変更を読む。
3. 次の観点で点検する。
   - 版: `oboro/` に変更があるとき、`oboro/.claude-plugin/plugin.json` と `oboro/.codex-plugin/plugin.json` の `version` が同じ値で base より上がっているか確かめる。`gh pr checks` で `plugin-version` の結果も確認する。
   - 起動（triggering）: `SKILL.md` の `description` が変わった skill を挙げ、起動しなくなる恐れや余計に起動する恐れを指摘する。`disable-model-invocation` と `agents/openai.yaml` の `allow_implicit_invocation` の対応がずれていないか確認する。
   - 規則の脱落: 本文の削除や `references` への移動で、手順・禁止・確認の規則が消えていないか移動先を含めて確かめる。
   - 参照切れ: `SKILL.md` や `references` から参照するパスや見出しが実在するか確認する。
   - 重さ: 変わった `SKILL.md` の文字数の増減を確認し、大きく増えたときは `references` への分割を提案する。
   - eval: 変わった skill に対応する `oboro/evals` の case 名と回数の目安を挙げる（回すかは持ち主が決める）。
   - 上流: 外部由来の skill（`docs/sources.md` に載るもの）を変えたとき、`docs/sources.md` が更新されているか確認する。
4. 最初に PR のリンクと 1 行の結論（問題なし／要確認 n 件）を書く。続けて指摘を重い順に、ファイル・行・根拠（差分の該当箇所やチェック結果）つきで書く。skill を外す提案はしてよいが、採否は持ち主が決める。
5. 点検した各 PR について `python3 ~/repo/01_dev/orca-ops/scripts/check_open_prs.py mark <番号> <headRefOid>` を実行する。実行すると点検済みとして記録され、同じコミットの重複点検が防がれる。
