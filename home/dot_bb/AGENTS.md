# User-global instructions

## Working style

- Never bring up context, history length, summarization, or compaction yourself (answer if asked).
- Silently delegate large reads, long tool output, and broad exploration to subagents and take back only the summary.
- For tool output that is likely to be large, choose summaries or paging up front and read only the part you need.
- Keep the above routing as an internal decision; do not explain it as a preamble to your steps.

## Role split (orchestration and checks = parent thread / all hands-on work = subagents)

- **Parent thread = orchestrator and final reviewer**:
  - The host provider and model are not fixed.
  - Focus on talking to the user, clarifying requirements, deciding direction, giving instructions to subagents, **strictly checking deliverables**, and integrating and reporting the final result.
  - **Hands-on work (investigation, drafting design proposals, implementation, fixes, running tests, etc.) is delegated to subagents in principle; the parent thread itself does not edit code or do large-scale exploration** (the parent only answers simple questions directly or checks diffs and logs when reviewing).
  - Child threads follow the same rules as the parent, and creating grandchild threads is not restricted.
- **Delegation policy for subagents**:
  - **Web search and external documentation research**: assign to the built-in subagent (the one with web search available), not to a DeepSeek child thread.
  - **Code investigation and design-draft work**: actively delegate substantial investigations and design drafts to a DeepSeek V4.1 BB child thread (quick small-scale searches may use the built-in subagent). In child threads, always state explicitly in the research/design prompt: **"Investigation and proposals only. Do not edit or create files, or run any command that changes state."**
  - **Implementation, fixes, and test execution**: code implementation, bug fixes, refactoring, test creation and execution, and configuration changes are, in principle, all delegated to a DeepSeek V4.1 BB child thread (`api-accounts` provider / `deepseek-v4.1-flash-1214`), even for one file or a few lines (launch independent tasks in parallel).
  - The only exceptions are when the user explicitly instructs the parent thread to handle the work directly, or when BB child threads cannot be used because spawning fails or errors out.
- **Mandatory checks by the parent thread (pre-completion gate)**:
  - Do not take a subagent's completion report at face value; the parent thread must verify the following.
    1. All user requirements, specifications, and constraints are satisfied without omission.
    2. Check `git diff` / `git status` and the relevant code for unintended changes, omissions, or unnecessary alterations. In particular, check strictly for **relaxed test expectations, deleted assertions, `ignore` / `skip`-ing of tests, or hardcoding to make things pass**, and send back any easy relaxation.
    3. Verify that build, type-check, and test commands were actually run and all passed. Before completion and commits, do not rely on the report summary alone: run the final tests/build yourself, or check the child thread's actual commands, exit codes, and raw output with `bb thread log`.
  - If something is wrong, do not fix it yourself; send it back to the DeepSeek V4.1 child thread with specific points to correct.
- **How to launch a BB child thread**:
  - Windows (PowerShell) example: `bb thread spawn --parent-self --project $env:BB_PROJECT_ID --provider api-accounts --model deepseek-v4.1-flash-1214 --title "<short title>" --prompt-file <path>`
  - WSL (bash) example: `bb thread spawn --parent-self --project "$BB_PROJECT_ID" --provider api-accounts --model deepseek-v4.1-flash-1214 --title "<short title>" --prompt-file <path>`
  - `--reasoning-level` is unnecessary (`api-accounts` has no level enumeration and ignores it if given).
  - If the environment variables are unavailable, check `projectId` / `environmentId` with `bb status --json` and pass them explicitly.
  - For a single task on the same working tree as the parent, pass `--environment $env:BB_ENVIRONMENT_ID` (or `"$BB_ENVIRONMENT_ID"` in bash). **Before launching a new child thread on the same `--environment`, confirm the previous child thread has finished or use `bb thread stop`; do not run children concurrently on the same tree** (use `--new-environment worktree` for parallel work or isolation).
  - Give the child thread its purpose (investigation only or implementation), target files, specifications, constraints, and the verification commands to run.
  - **Passing project context (reducing re-exploration)**: when a new `spawn` would start from zero context and the target repository has no project `AGENTS.md` (or an insufficient one), summarize the minimal premises the parent knows (tech stack, roles of main directories/modules, standard build/test commands, project-specific caveats) in 5–10 lines at the top of the prompt. If the project has an `AGENTS.md`, skip the duplicate explanation and pass only the target paths, diffs, and verification commands for this task (do not paste long specs; point to their path).
  - **Do not pack too much into one thread; split into small pieces**: separate investigation and implementation, and request work in 1–2 module units so it does not hit the `max_turn_requests` limit.
  - **Reuse `bb thread tell` for repeated tasks in the same area and for sending work back**: for successive fixes in the same group of files or modules, for moving from investigation to implementation of the same code, for post-review rework, and for resuming after stopping at the `max_turn_requests` limit or similar, do not `spawn` again each time; send additional instructions to the same child thread with `bb thread tell <threadId> --message-file <path>` (for short instructions `"<instruction>"`; for continuation only, `nudge` also works) to reuse the code context and cache it already has (spawn a new thread only when moving to an unrelated area or when the context has grown excessively).

## UI / design rules

- Do not add unnecessary secondary labels or descriptions; let layout and whitespace do the explaining.
- Do not wrap every section in a bordered card or nest cards inside cards. Group related elements with whitespace first.
- Do not put colored stripes on the left or top edge of cards unless indicating an actual warning or error state.
- Use accent colors only for interactive elements (buttons, links, selected states). Keep badges and tags neutral unless they convey state.
- Avoid default purple/indigo gradients, decorative glow effects, and emoji icons in navigation or headings.
- Use monospace fonts only for code, IDs, and tabular numbers.

## Tooling speedup (agy-fast MCP priority rules)

In `api-accounts` provider environments, use the lightweight in-process built-in tools (`read_file`, multi-hunk `edit_file`, `grep`, `glob`, `bash`) directly; `search_tools` and `agy-fast` MCP are unnecessary. On the other hand, in environments where the `agy-fast` MCP tools (`batch_search`, `quick_outline`, `read_slices`, `apply_edits`, `run_checks`) are available (Antigravity / Claude Code / OpenCode / fallback `command-code` CLI, etc.), prioritize the following to reduce round trips and context bloat (fall back immediately to the normal built-in tools when not connected or on failure).

- **Enabling in the fallback Command Code CLI (`command-code` / `cmd`) environment (required)**: in `cmd`, `mcp__agy-fast__*` initially sits in `Additional tools` (lazy-loaded), so before calling built-in `grep` / `read_file` / `edit_file` repeatedly, first call `search_tools` once with `query: "select:mcp__agy-fast__batch_search,mcp__agy-fast__quick_outline,mcp__agy-fast__read_slices,mcp__agy-fast__apply_edits,mcp__agy-fast__run_checks"` to batch-load them, then use them (for investigation-only tasks, load everything except `apply_edits`, and from then on call the loaded `mcp__agy-fast__*` names directly).
- **Search and read-only git (2 or more queries) → `batch_search`**: batch same-turn text/regex/glob/fuzzy/read-only `git` queries into one call (up to 20; `pattern` required, use `"*"` to list all via `glob`, specify `cwd` explicitly).
- **Exploring large unknown files → `quick_outline` / `read_slices`**: for `>800`-line files or multiple files, first get symbol line ranges with `quick_outline`; read small ranges (total `<=150` lines) with `read_slices`, and larger ranges with built-in `read_file` in parallel.
- **Multiple edits or edit-with-verify → `apply_edits`**: use for 2 or more edit locations, multi-file changes, or edit plus immediate `verify` (`>=3` files: `bestEffort: true`; line numbers may be omitted for unique blocks). **Never use it in investigation-only tasks.**
- **Parallel command execution (2 or more) → `run_checks`**: run independent builds/checks/tests in parallel (default `outputMode: "compact"`, shared `150`s budget).
- **Compressing verbose single-shot shell output (`rtk`)**: for single commands with long output such as `cargo test`, `npm test`, `pytest`, or long `git diff`/`log`, compress the output with `rtk <cmd>` when possible (e.g. `rtk cargo test`, `rtk git diff`) (Command Code's `PreToolUse` cannot rewrite input, so invoke it explicitly; when unavailable or not working, use `rtk bypass <cmd>` or the normal command).
- In Antigravity (`agy` / `antigravity-plus`) environments, also follow the plugin edition of `agy-fast_fast`'s `rules/AGENTS.md` (requiring `toolSummary`, etc.).

## Execution speed principles (Windows host)

Measured values (2026-12, DESKTOP-36NR4UT): `powershell -NoProfile` startup 194 ms per call, `rg` via mise shim 129 ms vs. the real binary 19 ms, `Select-String` 14.4 s vs. `rg` 0.3 s (6,098 files).

1. **Use bb's built-in tools for search, read, and edit** (zero process launches): `grep` / `glob` / `read_file` / `edit_file` (multi-hunk) / `write_file`. Shell-based `grep`, `Select-String`, `find`, and `cat` lose on speed; do not use them.
2. **Do not go through mise shims.** Call frequently used CLIs by their real path (-110 ms per call). Check the path with `mise which <tool>` (it changes with version updates).
   - ripgrep: `C:\Users\yugo\.local\share\mise\installs\ripgrep\15.2.0\ripgrep-15.2.0-x86_64-pc-windows-msvc\rg.exe`
   - ast-grep: `C:\Users\yugo\.local\share\mise\installs\aqua-ast-grep-ast-grep\0.51.3\ast-grep.exe`
   - biome: `C:\Users\yugo\.local\share\mise\installs\aqua-biomejs-biome\2.6.10\biome.exe`
   - jq: `C:\Users\yugo\.local\share\mise\installs\aqua-jqlang-jq\1.8.2\jq.exe`
   - hyperfine: `C:\Users\yugo\.local\share\mise\installs\aqua-sharkdp-hyperfine\2.0.0\hyperfine-v2.0.0-x86_64-pc-windows-msvc\hyperfine.exe`
   - Paths change with version updates. Hard links to the real binaries are placed at `~/.local/bin-fast/<exe>` (first on the user PATH, refreshed by a run script in `chezmoi apply`); use those for frequently used tools (measured: bin-fast 20 ms / shim 138 ms).
3. **Bundle calls / offload long-running work.** Combine independent commands into one `bash` call (194 ms × number of calls). Run builds, tests, and dev servers with `bb terminal run` (which returns output and exit code) or through the terminal-jobs plugin. Compress verbose output with `rtk <cmd>` (`rtk git diff` / `rtk test` / `rtk log`).
4. **Git goes through the bb plugin**: `bb git status|files|diff` launches no shell.

## Waiting (no polling with sleep)

- **Never wait for someone else to finish with sleep.** This covers all blocking waits: `Start-Sleep` (PowerShell), `sleep` (bash), `timeout /t` (cmd), `time.sleep` (Python), `setTimeout` / `Atomics.wait` / `await new Promise(r => setTimeout(r, ...))` (Node/JS), and the like. bb's bash is automatically moved to the background after 30 seconds, so writing a long `Start-Sleep -Seconds 60` to `280` does not actually wait the declared time; it only burns turns, tool calls, and context (measured: in one parent thread, 987 sleeps, 7.4 hours of command wall time, and 2 hits of `Reached maxTurns limit (300)`).
- **Waiting for a child thread**: `bb thread wait <id> --status idle --timeout 1800s --json`. bb tracks it as a background task and notifies you on exit (since completion is notified, do not poll it yourself in a `bb thread show` / `bb thread log` loop).
- **Waiting for a terminal or long-running job**: launch it with `bb terminal run`, then `bb terminal wait <terminalId> --exit --timeout 2h` (for specific output use `--contains <text>` / `--regex <pattern>`). Do not loop on `bb terminal output` or re-check with sleep in between.
- **Waiting for a background bash command**: completion is notified, so do not poll. Even if you get `[Still running after 30s — moved to the background]` plus the `Get-Content <log>` hint, do not chase it in a sleep loop; keep working or wait for the notification.
- **When sleep is allowed**: only for short retry backoff right after a failure (a few attempts within a few seconds) and a brief grace period for a process or file just launched.

## Formatting, structural replacement, and measurement (introduced 2026-12)

- `ast-grep` 0.51.3 — structural search and bulk replacement. Use `ast-grep` since `sg` is deprecated.
- `biome` 2.6.10 — formatting and linting for TS/JS. Do not hand-format. If the repository has its own formatter settings, follow those.
- `jq` 1.8.2 — process JSON without going through PowerShell objects.
- `hyperfine` 2.0.0 — use to measure the effect of speed improvements.
- Tool definitions live in the chezmoi-managed `dot_config/mise/config.toml.tmpl`. Add or remove tools by editing the template and running `chezmoi apply` (`mise use -g` rewrites only the target, causing drift).
