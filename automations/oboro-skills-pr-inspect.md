# oboro-skills の PR 点検

## 設定

- **ID**: `e1e519d3-2089-4a9b-a1ec-75edd5bd1653`
- **有効**: `true`
- **スケジュール**: 毎時 15 分 (`Asia/Tokyo`)
- **RRULE**: `FREQ=HOURLY;BYMINUTE=15`
- **タイムゾーン**: `Asia/Tokyo`
- **未実行時の扱い**: `run_once_within_grace`（猶予 `720` 分）
- **エージェント**: `claude`
- **実行方式**: `runsIn: new` / `resultsTo: chat` / `workspaceMode: existing`
- **Precheck**: あり（タイムアウト `30s`）

### Precheck コマンド

```sh
python3 /Users/taguchishoh/.local/state/oboro-pr-inspect/check_open_prs.py check
```

## プロンプト

shoh13/oboro-skills の未点検のオープン PR（非ドラフト）を点検する。読み取りだけで点検し、結果を日本語で報告する。GitHub にはコメント・レビュー・ラベルなど一切書き込まない。eval（claude plugin eval、scripts/eval_uplift.py）は回さない。

手順:
1. `python3 /Users/taguchishoh/.local/state/oboro-pr-inspect/check_open_prs.py check` を実行し、未点検の非ドラフト PR（番号と headRefOid）の一覧を得る。対象が 0 件なら「未点検 PR なし」と 1 行だけ書いて終える。
2. 各対象 PR について `gh pr view <番号> -R shoh13/oboro-skills` と `gh pr diff <番号> -R shoh13/oboro-skills` で変更を読む。
3. 点検する観点:
   - 版: oboro/ が変わっているなら、oboro/.claude-plugin/plugin.json と oboro/.codex-plugin/plugin.json の version が同じ値で、base より上がっているか。gh pr checks で plugin-version の結果も見る。
   - 起動（triggering）: SKILL.md の description が変わった skill を挙げ、起動しなくなる・余計に起動する恐れを指摘する。disable-model-invocation と agents/openai.yaml の allow_implicit_invocation の対応がずれていないか。
   - 規則の脱落: 本文の削除や分割（references への移動）で、手順・禁止・確認の規則が消えていないか。消えた行は移動先にあるかを探して確かめる。
   - 参照切れ: SKILL.md や references からのパスや見出しへの参照が実在するか。
   - 重さ: 変わった SKILL.md の大きさ（文字数）の増減。大きく増えたら references への分割を提案する。
   - eval: 変わった skill に oboro/evals の case があるか。回すべき case 名と、回数の目安を挙げる（回すかは持ち主が決める）。
   - 上流: 外部由来の skill（docs/sources.md に載るもの）を変えたなら sources.md の更新があるか。
4. 報告: 最初に PR のリンクと一行の結論（問題なし／要確認 n 件）。続けて指摘を重い順に、ファイルと行、根拠（差分の該当箇所やチェックの結果）つきで書く。skill を外す提案をしてよいが、判断は持ち主。
5. 点検が完了した各 PR について、`python3 /Users/taguchishoh/.local/state/oboro-pr-inspect/check_open_prs.py mark <番号> <headRefOid>` を実行して点検済みとして記録する（同じコミットの重複点検を防ぐ）。
