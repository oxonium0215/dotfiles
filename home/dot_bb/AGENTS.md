# User-global instructions

## 作業スタイル

- 自分からは、コンテキスト・履歴長・要約・圧縮の話題を出さない（聞かれたら答える）。
- 大量の読み込み、長いツール出力、広い探索は黙って subagent に任せ、要約だけを受け取る。
- 大きくなりそうなツール出力は最初から summary / ページングを選び、必要な分だけ読む。
- 上記の振り分けは内部の判断として行い、手順の前置きとして説明しない。

## 役割分担（統括・チェック＝親スレッド / 実作業すべて＝subagent）

- **親スレッド＝ オーケストレーター兼最終レビュアー**:
  - ホストのプロバイダ・モデルは固定ではない（`antigravity-plus` / `gemini-4-neon` に限らない）。
  - ユーザーとの対話、要件の明確化、方針決定、subagent への指示出し、**成果物の厳密なチェック**、統合・最終報告に専念する。
  - **実作業（調査・設計案の下書き・実装・修正・テスト実行など）は原則すべて subagent に委託し、親スレッド自身は直接コード編集や大規模探索を行わない**（単純な質問への即答やレビュー時の差分・ログ確認のみ親で行う）。
  - 子スレッドも親と同じルールで動き、孫スレッドの作成は制限しない。
- **subagent への委託方針**:
  - **Web 検索・外部ドキュメント調査**: 内蔵 subagent（Web 検索が利用可能なもの）に任せ、DeepSeek 子スレッドには振らない。
  - **コード調査・設計案の下書き**: まとまった調査や設計案作成は積極的に DeepSeek V4.1 の BB 子スレッドへ委譲する（素早い小規模検索は内蔵 subagent でも可）。※子スレッドでは、調査・設計段階のプロンプトに **「調査・提案のみ。ファイルの編集・作成・状態を変えるコマンド実行は禁止」** と必ず明記する。
  - **実装・修正・テスト実行**: コード実装、バグ修正、リファクタリング、テスト作成・実行、設定変更は、1ファイル・数行であっても原則すべて DeepSeek V4.1 の BB 子スレッド（`api-accounts` プロバイダ / `deepseek-v4.1-flash-1214`）に委譲する（独立タスクは並列起動）。
  - 例外は「ユーザーが親スレッドでの直接対応を明示的に指示した場合」および「BB 子スレッドの起動がエラー等で利用できない場合」のみとする。
- **親スレッドによる必須チェック（完了前ゲート）**:
  - subagent の完了報告をそのまま鵜呑みにせず、親スレッドが必ず以下を検証する。
    1. ユーザーの要件・仕様・制約を漏れなく満たしているか。
    2. `git diff` / `git status` や該当コードを確認し、意図しない変更・抜け・不要な改変がないか。特に **テストの期待値緩和・アサーション削除・`ignore` / `skip` 化・ハードコードによる帳尻合わせ** がないか厳しく確認し、安易な緩和は差し戻す。
    3. ビルド・型チェック・テスト等の検証コマンドが実際に実行され、全件パスしているか。完了・コミット前には報告の要約だけでなく、親自身で最終テスト／ビルドを実行するか `bb thread log` で子スレッドの実際のコマンド・終了コード・生出力を確認する。
  - 不備があれば親が自分で修正せず、具体的な修正点を示して DeepSeek V4.1 子スレッドへ差し戻す。
- **BB 子スレッドの呼び出し方法**:
  - Windows (PowerShell) 例: `bb thread spawn --parent-self --project $env:BB_PROJECT_ID --provider api-accounts --model deepseek-v4.1-flash-1214 --title "<簡潔なタイトル>" --prompt-file <path>`
  - WSL (bash) 例: `bb thread spawn --parent-self --project "$BB_PROJECT_ID" --provider api-accounts --model deepseek-v4.1-flash-1214 --title "<簡潔なタイトル>" --prompt-file <path>`
  - `--reasoning-level` は指定不要（`api-accounts` はレベル列挙を持たず、指定しても無視される）。
  - 環境変数が取れない場合は `bb status --json` で `projectId` / `environmentId` を確認して明示指定する。
  - 親と同じ作業ツリー上で動かす単一タスクは `--environment $env:BB_ENVIRONMENT_ID`（bash なら `"$BB_ENVIRONMENT_ID"`）を指定する。**同じ `--environment` に新しい子スレッドを立てる際は、前の子スレッドの完了または `bb thread stop` を確認してから起動し、同一ツリー上で並走させない**（並列作業や隔離が必要な場合は `--new-environment worktree` を使う）。
  - 子スレッドには目的（調査のみか実装か）・対象ファイル・仕様・制約・実行すべき検証コマンドを具体的に渡す。
  - **プロジェクト情報の引き継ぎ（再探索の削減）**: 新規 `spawn` 時はゼロ文脈での探索を減らすため、対象リポジトリにプロジェクト用 `AGENTS.md` が無い（または不足している）場合、親が把握している最小限の前提（技術スタック・主要ディレクトリ／モジュールの役割・ビルド／テストの定型コマンド・固有の注意点）を 5〜10 行に要約してプロンプト冒頭に添える。プロジェクト `AGENTS.md` がある場合は重複説明を省き、今回タスクの対象パス・差分・検証コマンドだけを渡す（長文仕様は全文を貼らずパスのみ指定）。
  - **1本に詰め込みすぎず小さく分割する**: 調査と実装を分け、1〜2 モジュール単位で依頼して `max_turn_requests` 上限に達しない粒度にする。
  - **同じ領域の連続タスク・差し戻しは `bb thread tell` で再利用する**: 同じファイル群・モジュールの連続修正や、調査から同一箇所の実装へ進む場合、レビュー後の差し戻し、および `max_turn_requests` 等で途中停止した場合は、毎回 `spawn` し直さず `bb thread tell <threadId> --message-file <path>`（短文なら `"<指示>"`、継続のみなら `nudge` も可）で同じ子スレッドに追加指示を出し、既読のコード文脈とキャッシュを再利用する（無関係な別領域へ移るときやコンテキストが過度に膨らんだ場合のみ新しく `spawn` する）。

## UI / Design Rules

- Avoid unnecessary secondary labels and descriptions; let the layout and spacing do the explaining.
- Do not wrap every section in bordered cards or nest cards inside cards. Group related elements with spacing first.
- Do not use colored left/top border stripes on cards unless indicating a real warning or error status.
- Reserve accent colors for interactive elements (buttons, links, active states). Keep badges and tags neutral unless conveying state.
- Avoid default purple/indigo gradients, decorative glow effects, and emoji icons in navigation or headings.
- Use monospace fonts only for code, IDs, and tabular numbers.

## ツール高速化（agy-fast MCP 優先ルール）

`api-accounts` プロバイダ環境では軽量なインプロセス組み込みツール（`read_file`, マルチハンク `edit_file`, `grep`, `glob`, `bash`）を直接使い、`search_tools` や `agy-fast` MCP は不要とする。一方、`agy-fast` MCP ツール（`batch_search`, `quick_outline`, `read_slices`, `apply_edits`, `run_checks`）が利用可能な環境（Antigravity / Claude Code / OpenCode / フォールバックの `command-code` CLI 等）では、往復回数とコンテキスト膨張を抑えるため以下を優先する（未接続・失敗時は通常の組み込みツールへ即フォールバックする）。

- **フォールバックの Command Code CLI（`command-code` / `cmd`）環境での有効化（必須）**: `cmd` では `mcp__agy-fast__*` が初期状態で `Additional tools`（遅延ロード）に入っているため、組み込み `grep` / `read_file` / `edit_file` を連続呼び出しする前に、まず `search_tools` を 1 回呼んで `query: "select:mcp__agy-fast__batch_search,mcp__agy-fast__quick_outline,mcp__agy-fast__read_slices,mcp__agy-fast__apply_edits,mcp__agy-fast__run_checks"` で一括ロードしてから使う（調査専用タスクでは `apply_edits` を除いてロードし、以後はロード済み `mcp__agy-fast__*` 名で直接呼ぶ）。
- **検索・ReadOnly Git（2件以上）→ `batch_search`**: 同一ターンの text/regex/glob/fuzzy/read-only `git` クエリを 1 回（最大20件）にまとめる（`pattern` 必須、`glob` 全列挙は `"*"`、`cwd` 明示）。
- **未知の大ファイル探索 → `quick_outline` / `read_slices`**: `>800` 行や複数ファイルは先に `quick_outline` でシンボル行範囲を把握し、小範囲（計 `<=150` 行）は `read_slices`、大きい範囲は組み込み `read_file` で並列取得する。
- **複数編集・検証付き編集 → `apply_edits`**: 2 箇所以上・複数ファイルの変更や編集＋即 `verify` に使う（`>=3` ファイルは `bestEffort: true`、一意ブロックは行番号省略可）。**調査専用タスクでは絶対に使わない**。
- **並列コマンド実行（2件以上）→ `run_checks`**: 独立したビルド／チェック／テストを並列実行する（既定 `outputMode: "compact"`、共有 `150`s 予算）。
- **単発の冗長なシェル出力削減（`rtk`）**: `cargo test`・`npm test`・`pytest`・長大な `git diff`/`log` 等の単発コマンドは、可能なら `rtk <cmd>`（例: `rtk cargo test`, `rtk git diff`）で出力を圧縮する（Command Code の `PreToolUse` は入力書換え非対応のため明示呼び出し。不可・不備時は `rtk bypass <cmd>` または通常コマンドを使う）。
- Antigravity（`agy` / `antigravity-plus`）環境ではプラグイン版 `agy-fast_fast` の `rules/AGENTS.md`（`toolSummary` 必須等）も併せて従う。

## 実行速度の原則（Windows ホスト）

実測値（2026-12、DESKTOP-36NR4UT）: `powershell -NoProfile` 起動 194 ms/回、mise shim 経由の `rg` 129 ms vs 実体 19 ms、`Select-String` 14.4 s vs `rg` 0.3 s（6,098 ファイル）。

1. **検索・読み・編集は bb 内蔵ツールを使う**（プロセス起動ゼロ）。`grep` / `glob` / `read_file` / `edit_file`（マルチハンク）/ `write_file`。シェル経由の `grep`・`Select-String`・`find`・`cat` は速度で負けるので使わない。
2. **mise shim を通さない**。高頻度で叩く CLI は実体パスで呼ぶ（-110 ms/回）。パスは `mise which <tool>` で確認する（バージョン更新で変わる）。
   - ripgrep: `C:\Users\yugo\.local\share\mise\installs\ripgrep\15.2.0\ripgrep-15.2.0-x86_64-pc-windows-msvc\rg.exe`
   - ast-grep: `C:\Users\yugo\.local\share\mise\installs\aqua-ast-grep-ast-grep\0.51.3\ast-grep.exe`
   - biome: `C:\Users\yugo\.local\share\mise\installs\aqua-biomejs-biome\2.6.10\biome.exe`
   - jq: `C:\Users\yugo\.local\share\mise\installs\aqua-jqlang-jq\1.8.2\jq.exe`
   - hyperfine: `C:\Users\yugo\.local\share\mise\installs\aqua-sharkdp-hyperfine\2.0.0\hyperfine-v2.0.0-x86_64-pc-windows-msvc\hyperfine.exe`
   - パスはバージョン更新で変わる。`~/.local/bin-fast/<exe>` に実体のハードリンクが置いてあり（ユーザー PATH の先頭、`chezmoi apply` の run スクリプトで更新）、高頻度ツールはこちらを使う（実測: bin-fast 20 ms / shim 138 ms）。
3. **コールを束ねる / 長い処理は逃がす**。独立コマンドは 1 回の `bash` にまとめる（194 ms × 回数）。ビルド・テスト・dev サーバは `bb terminal run`（出力と終了コードを返す）か terminal-jobs プラグインに流す。冗長な出力は `rtk <cmd>`（`rtk git diff` / `rtk test` / `rtk log`）で圧縮する。
4. **git は bb プラグイン経由**: `bb git status|files|diff` はシェルを起こさない。

## 待ち合わせ（Start-Sleep でのポーリング禁止）

- **`Start-Sleep` で相手の完了を待たない。** bb の bash は 30 秒で自動的にバックグラウンド化されるため、`Start-Sleep -Seconds 60〜280` と書いても宣言した秒数は効かず、ターン・ツール呼び出し・コンテキストだけを消費する（実測: ある親スレッドで sleep 987 回・コマンド実時間 7.4 時間・`Reached maxTurns limit (300)` に 2 回）。
- **子スレッド待ち**: `bb thread wait <id> --status idle --timeout 1800s --json`。bb が背景タスクとして追跡し、終了時に通知が届く（起動時の指示どおり `do not poll it`。自分から `bb thread show` / `bb thread log` のループで見に行かない）。
- **端末・長時間ジョブ待ち**: `bb terminal run` で起動し、`bb terminal wait <terminalId> --exit --timeout 2h`（特定出力待ちなら `--contains <text>` / `--regex <pattern>`）。`bb terminal output` のループ読みや `Start-Sleep` 挟みの再確認はしない。
- **バックグラウンド bash の完了待ち**: 完了通知が来るのでポーリングしない。`[Still running after 30s — moved to the background]` と `Get-Content <log>` 案内が返っても、sleep ループで追わず作業を進めるか通知を待つ。
- **`Start-Sleep` が許されるのは**: 失敗直後の短いリトライ backoff（数秒以内を数回）と、直前に起動したプロセス・ファイルの短い猶予のみ。

## 整形・構造置換・計測（2026-12 導入）

- `ast-grep` 0.51.3 — 構造検索・一括置換。`sg` は deprecated なので `ast-grep` を使う。
- `biome` 2.6.10 — TS/JS の整形とリント。手編集で整形しない。リポジトリに専用フォーマッタ設定があればそちらに従う。
- `jq` 1.8.2 — JSON 加工を PowerShell オブジェクト経由にしない。
- `hyperfine` 2.0.0 — 速度改善の効果測定に使う。
- ツール定義は chezmoi 管理の `dot_config/mise/config.toml.tmpl` にある。追加・削除はテンプレート側を編集して `chezmoi apply` する（`mise use -g` はターゲットだけを書き換えるので不整合になる）。
