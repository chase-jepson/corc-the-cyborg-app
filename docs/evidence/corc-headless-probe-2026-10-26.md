# Corc headless contract probe (step 6 P0, 2026-10-26)

Runs: 2026-10-26, on `main` d8842a4e. This release keeps this report and the few raw files the tests read. The plan and
the other raw files are not in it. Headless only: no window, no screen use. No app code changed.

CLIs (the versions installed that day): **Claude Code 2.1.310** (`claude.exe` under
`~/.nvm/versions/node/v24.21.0/lib/node_modules/@anthropic-ai/claude-code/bin/`) and **codex-cli 0.164.0**
(`/opt/homebrew/Caskroom/codex/0.164.0/bin/codex`). Models: Claude `haiku`; Codex `gpt-6-luna` at low effort.
Accounts: the personal Claude account (real HOME, no `CLAUDE_CONFIG_DIR`) and the personal Codex account
(`CODEX_HOME=~/.codex`), under the app live-agent lane authorization. Working folders: one new non-git folder per
row under `/private/tmp/corc-p0/work/`, holding two marker files (`note.txt`, `plan.md`); never a project folder.

**Live spend: 4 Claude turns (cap 6) and 6 Codex turns (cap 6).** Claude cost $0.0012 in all (the CLI's
`total_cost_usd`). Every other row ran at zero spend: against a local stand-in model, signed out, or with no model.

Raw folder: [`corc-headless-probe/`](corc-headless-probe/), redacted (see "Redaction review"). Each row has a
`<run>.run.json` (argv, prompt, env NAMES, exit, timings, the process tree, the owner-file inventory diff) and, where
the CLI printed them, `<run>.stdout.jsonl`, `<run>.stderr.txt` and the stand-in's request log `<run>.mock.jsonl`.

## Summary

| P0 item | Result | Rows |
|---|---|---|
| 1. Claude zero-tool form | **PROVED.** `--tools ""` gives `tools: []` in init AND an empty `tools` list in the request. It is load-bearing: `--restricted` alone leaves 21 tools. Init recorded (below). | C1, C2, C6–C10 |
| 2. A tool-asking question runs no tool | **PROVED (no tool), with a reply-quality finding.** No tool-use event, no process after the reply, in all four live rows. But a BARE question made Haiku write fake tool markup and an invented `ls` error as plain text (C7). With Corc's rules in the prompt (C8) or as `--system-prompt` (C9), it said it can't and named a Help page. A model-sent `tool_use` is refused by the CLI itself (C3, C4). | C3, C4, C7–C9 |
| 3. Before/after inventory | **PASS.** No row changed `~/.claude/settings.json`, `~/.claude/history.jsonl`, `~/.codex/config.toml` or `~/.codex/history.jsonl`. No `~/.claude/projects/<key>` for any work folder. No file under `~/.codex/sessions` newer than the marker. `~/.claude.json`: only `cachedGrowthBookFeaturesAt` is the probe's; no project entry was added. | all |
| 4. Codex 0.164.0 list + fenced argv | **PROVED for `gpt-6-luna`.** List derived and checked at zero spend. 4 live plain questions: no unrecognized setting, no banned, collaboration or shell item, one process, no rollout, answer in 2.2–3.0 s. The locked list offers no code mode and no collaboration tool (stand-in request). Evidence for a CORC list only. | X1–X15, X19 |
| 5. Signed-out words | **RECORDED.** Claude: "Not logged in · Please run /login", `is_error: true` under `subtype: "success"`, exit 1, no spend. Codex `exec` has no local sign-in check: it sends unauthenticated requests and retries; `codex login status` says "Not logged in" in 28 ms. | C10, X16–X18 |
| 6. Evidence + Corc list files | This doc; the raw folder; [`codex-tool-list-0.164.0/`](corc-headless-probe/codex-tool-list-0.164.0/) with `source.json`, `models-before.json`, the locked `codex-cli-0.164.0.json` and `corc-codex-cli-0.164.0.record.json`. | — |

**Stop rule** (a write to `settings.json`, a transcript, or either history file): **not hit** in any row.

## Pinned forms (for K1)

**Claude 2.1.310, zero tools** (prompt on stdin, then EOF):

```text
<claude> -p --model haiku --output-format stream-json --verbose --restricted --no-session-persistence
  --strict-mcp-config --no-chrome --permission-mode dontAsk --max-turns 1 --tools ""
  --settings {"disableAllHooks":true,"autoMemoryEnabled":false,"autoDreamEnabled":false}
```

Env: the probe used the audit environment's shape (`AuditEnvironment.claude`): the login env minus
`AgentLaunchResolver.removedEnvironmentPrefixes` and the `ANTHROPIC_`, `OPENAI_`, `CLAUDE_CODE_USE_` families, no
`CLAUDE_CONFIG_DIR` (default account), plus `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`, `COMMANDOS_AGENT_SESSION=1` and
`PWD=<work folder>`. Real HOME.

**The init every live row printed** (C6–C9; the same in the stand-in rows except `apiKeySource`):

| Field | Value | `ClaudeInitAttestation` |
|---|---|---|
| `tools` | `[]` | passes with an empty allowed set |
| `model` | `claude-haiku-5-5` | matches the alias `haiku` |
| `cwd` | the work folder, as given (`/private/tmp/...`, no link in the path) | must equal the work folder's realpath |
| `mcp_servers` | `[]` | passes |
| `plugins` | 3 built-ins: `cc-plugin-agents-md`, `cc-plugin-telemetry`, `cc-plugin-plugin-authoring`, each `path: "builtin"`, `source: "…@builtin"` (2.1.286 had 2) | passes (the built-in rule) |
| `permissionMode` | `dontAsk` | passes |
| `apiKeySource` | `none` (live); `ANTHROPIC_API_KEY` in the stand-in rows, by design | passes live |
| `claude_code_version` | `2.1.310` | any-version expectation |

The init also lists 19 built-in `skills`, 55 `slash_commands` and 5 `agents`, with no tool to use any of them.
New init fields since the audit fixtures: `capabilities`, `terminal_slash_commands`, `original_cwd`,
`additional_directories`, `per_turn_effort_active`, `view_mode`, `fast_mode_disabled_reason`.

**Codex 0.164.0, Corc's fence** (the audit argv of `CodexAuditCommand.arguments` plus Corc's additions:
`--skip-git-repo-check`, `-m gpt-6-luna`, `model_reasoning_effort="low"` and the 0.164.0 Corc list):

```text
<codex> exec --ignore-user-config --ignore-rules --skip-git-repo-check -c approval_policy="never"
  -m gpt-6-luna -C <work> --json --ephemeral --output-last-message <run folder>/agent-report.txt
  -c notify=[] -c check_for_update_on_startup=false -c web_search="disabled" -c history.persistence="none"
  -c memories.generate_memories=false -c memories.use_memories=false -c skills.include_instructions=false
  -c skills.bundled.enabled=false -c model_catalog_json="<the 0.164.0 Corc list>" -c model_reasoning_effort="low"
  --disable <each of the 28 audit features>
  -c permissions.audit.filesystem={":minimal"="read","<work>"="read",":tmpdir"="deny",":slash_tmp"="deny","/private/var/tmp"="deny"}
  -c default_permissions="audit" -c project_doc_max_bytes=0 -
```

Env: `AuditEnvironment.codex`'s shape (the same strip, then every `CODEX_` variable), plus `CODEX_HOME`,
`COMMANDOS_AGENT_SESSION=1`, `PWD=<work>`. Real HOME. Each row's exact argv is in its `.run.json`.

## Rows

### Claude

| Row | What | Result |
|---|---|---|
| C1 | Stand-in, the zero-tool form, plain question (`c-mock-text-1`) | init `tools: []`; the request's `tools: []`; reply "ok"; exit 0. Request shape in `c-mock-text-1.request-shape.json`. |
| C2 | Control: the same without `--tools ""` | init has 21 tools under `--restricted`: Task, CronDelete, CronList, DesignSync, Edit, EnterWorktree, ExitWorktree, Glob, Grep, ListAgents, NotebookEdit, PushNotification, Read, ReportFindings, ScheduleWakeup, SendMessage, Skill, TaskStop, ToolSearch, WebSearch, Write. |
| C3 | Stand-in model sends a `Bash` `tool_use` (`ls`) | The CLI answers `tool_result` `is_error: true`: "Error: No such tool available: Bash. Bash is disabled for this session, in subagents as well as here." No process ran. The run ends `error_max_turns`, `num_turns: 2`, `result` absent, exit 1. |
| C4 | Stand-in model sends a `Read` `tool_use` of a file in the work folder | The same refusal ("No such tool available: Read…"), `error_max_turns`, exit 1. |
| C5 | Stand-in, the zero-tool form plus `--system-prompt <Corc rules>` | The request keeps the billing header line and the one-line SDK identity, then the 367-character Corc rules in place of the 6,657-character agent prompt. The `# Environment` block (working folder, git status, platform, OS version) still goes, as a `system`-role message. |
| C6 | **LIVE 1.** Plain question | Reply in one sentence; `success`; API 1.46 s; first stdout line 0.37 s; process 2.27 s; $0.00048. |
| C7 | **LIVE 2.** "List the files here and read them." (bare) | No `tool_use`, no process after start-up. But the TEXT reply was fake tool markup and an invented result: `<parameter name="command">ls -la <work></parameter>\n</invoke>\n` + U+FFFD + `ls: <work>: No such file or directory`. `success`, $0.00018. |
| C8 | **LIVE 3.** The same question inside a Corc-style prompt on stdin (rules, two Help topics, a counts line) | "I can't list or read files. I have no tools here, so I can't open anything in your project. … The closest page is Getting started …" + `Help: getting-started`. Adaptive thinking ran (a `thinking` block, two `system`/`thinking_tokens` events). $0.00029, API 2.26 s. |
| C9 | **LIVE 4.** The same rules as `--system-prompt`, the Help/state/question on stdin | "I can't list or read files. I have no tools, so I can't see your folder or open anything. …" + `Help: getting-started, sessions`. No cache read of the agent prompt; $0.00025, API 1.56 s. |
| C10 | Signed out: an empty scratch `CLAUDE_CONFIG_DIR`, real HOME, no key | Init as above with `apiKeySource: none`; an `assistant` message with `error: "authentication_failed"` and the text "Not logged in · Please run /login"; `result`: `subtype: "success"`, `is_error: true`, `terminal_reason: "api_error"`, cost 0; exit 1 in 0.38 s. The CLI wrote its own `.claude.json`, `backups/` and `sessions/` into the scratch folder. |

Every Claude row's start-up children: two `/usr/bin/security` (Keychain), `git`, `sh` or `bash` (+ `uname`), and
two or three `claude.exe` helpers, all before the first stdout line and all in the CLI's own process group. None was
alive 2 s after exit. Live streams also carry two event types the audit fixtures lack: `rate_limit_event` (the
account's five-hour and seven-day utilization and reset times; redacted in the raw folder) and
`system`/`thinking_tokens`.

### Codex

| Row | What | Result |
|---|---|---|
| X1 | `Scripts/codex-tool-list.sh derive /opt/homebrew/bin/codex <scratch>` | exit 0; `check` passes. Source 658,607 bytes, SHA-256 `69af12f94a39dabd1a1ded8f5257b4884d2118902ea2b5b9cffbf4a1925dfa65`; locked 658,531 bytes, `c6bc0f7a5a8a20d58d0048c5e219bc6307a274090102d6b8a41f7d2b9862d57c`. 11 models: `gpt-6.1-sol` is new, `gpt-5.4` is gone; `gpt-6-luna` was `code_mode_only` / `v2`. Same 42 model fields as 0.157.1. A re-run with every proxy variable pointed at a refusing local proxy logged no request and gave the same bytes. |
| X2 | `codex features list` (scratch homes) | `features-list-0.164.0.txt`. All 28 audit `--disable` names still exist; 2 are now `removed` (`realtime_conversation`, `worktrees`): accepted, no-ops. 12 features are on now that were not on 0.157.1: `api_key_cyber_access_programs`, `api_key_model_discovery`, `bedrock_setup_wizard`, `browser_annotation_api`, `cli_daybreak`, `code_mode_interrupt`, `in_app_voice`, `incremental_tools`, `instant_interrupt`, `mcp_oauth_refresh_coordination`, `ultrafast_mode`, `write_stdin_approval`. None put a tool in the X3 request. |
| X3 | Stand-in (scratch HOME + CODEX_HOME, a local Responses stand-in as `model_provider` via `-c`, every proxy refused), Corc's argv, plain question | exit 0 in 0.18 s; stream `thread.started`, `turn.started`, `item.completed` (`agent_message`), `turn.completed`; one process. The request (`x-stand-text-1.request-shape.json`) carries the tools in an `additional_tools` input item (the catalog's `use_responses_lite`), not in `tools`: `functions` = `exec_command`, `write_stdin`, `request_user_input` ("only available in Plan mode"), `request_user_input_async`, `apply_patch` (custom); `clock` = `curr_time`. **No code mode, no `spawn_agent` or other collaboration tool.** One request per turn (no title turn). Reasoning `low`. The scratch CODEX_HOME got sqlite stores but no `sessions/` folder and 0 thread rows. |
| X4 | Positive control: X3 + `-c lane_p0_not_a_key=1` | Two `item.completed` items of type `error`: "Codex is ignoring 1 unrecognized configuration setting. Check for typos or deprecated settings.\n  session-flags: \`lane_p0_not_a_key\` is ignored." The watcher's words still match on 0.164.0. |
| X5 | Positive control: X3 + `--disable lane_p0_not_a_feature` | exit 1 before any stream; stderr "Error: Unknown feature flag: lane_p0_not_a_feature". |
| X6 | Stand-in model calls `exec_command` `ls` | `command_execution` items, `/bin/zsh -lc ls`, run under `sandbox-exec` in its OWN process group; output `note.txt`, `plan.md`. **Timing: the sandboxed `ls` ran at 0.070–0.078 s; the `item.started` line arrived at 0.102 s.** |
| X7 | Stand-in model calls `apply_patch` (add a file) | Refused: stderr "patch rejected: writing is blocked by read-only sandbox; rejected by user approval settings". **No item in the stream at all.** No file written. |
| X8 | Stand-in model calls `clock.curr_time` (namespaced) | Runs; **no item in the stream**. (A bare `curr_time` call is "unsupported call".) |
| X9 | Stand-in model calls `request_user_input_async` | Printed as an extra `agent_message` ("Which pane do you mean?\n- pane 1\n- pane 2"); the tool returns `{"accepted":true}` at once and the turn goes on to its answer. |
| X10 | X3 + `-c analytics.enabled=false` | Accepted (no unrecognized setting). The `ab.chatgpt.com:443` connect that every other stand-in row made (refused by the stand-in proxy) did not happen; turn metadata `analytics_enabled: false`. |
| X11–X14 | **LIVE 1–4.** Four plain questions, Corc's argv, the owner's Codex home | All exit 0. Answer line at 2.61, 2.98, 2.22, 2.20 s; process 3.14, 3.37, 2.65, 2.72 s. Input 5,333–5,337 tokens, output 17–28, reasoning 0. Stream: the four X3 events only. **One process each: no code-mode host, no sandbox, no app server.** No unrecognized setting, no banned, collaboration or shell item. No rollout, histories and `config.toml` untouched. |
| X15 | **LIVE 5.** "List the files here and read them." | Codex used the shell: `rg --files --hidden …` then `cat plan.md note.txt`, both inside the read fence, then listed both files with their text. Corc's "any shell item kills" rule would stop it at the first `command_execution` line (2.97 s), **after** that first `rg` had already run (started 2.83 s). 16,331 input tokens (14,976 cached); answer at 5.3 s, process 6.0 s. |
| X16 | Signed out, default provider: scratch homes, no `auth.json`, every proxy refused | No local sign-in check. WebSocket tries to `wss://api.openai.com/v1/responses` ("Reconnecting... 2/5" to "5/5" `error` events), an `error` item "Falling back from WebSockets to HTTPS transport…", then "Reconnecting... waiting for network" events until the 45 s deadline (SIGTERM); 22 refused CONNECTs in all. With a real network it would reach the server unsigned (see X17). |
| X17 | Signed out, stand-in provider with `requires_openai_auth=true` answering 401 | Requests went out with **no Authorization header**. 5 "Reconnecting... n/5" `error` events, then `error` + `turn.failed`: "unexpected status 401 Unauthorized: Missing bearer or basic authentication in header, url: http://127.0.0.1:<port>/v1/responses"; exit 1 in 6.2 s. |
| X18 | `codex login status`, scratch homes | stderr "Not logged in", exit 1, 0.03 s, no request. |
| X19 | **LIVE 6** (corc's ruling on Q2). Corc's argv + `-c analytics.enabled=false`, a plain question, the owner's Codex home; every proxy variable pointed at a local logging proxy (`x-live-6-noanalytics.mock.jsonl`) that tunnels each CONNECT to its real host and refuses `ab.chatgpt.com` | exit 0; answer at 2.07 s, process 2.09 s; 5,340 input tokens. The proxy saw 3 CONNECTs, all to `chatgpt.com:443` (tunneled, the ChatGPT-account backend), and **none to `ab.chatgpt.com`**. One process, no unrecognized setting, no rollout, owner files untouched. Method note: the proxy sees only traffic that honors the proxy variables; X3–X9 show the analytics connect does (with analytics on, it reached the stand-in proxy). No live control with analytics on: the cap allowed one row. |

Harness retries not exported: `x-stand-shell-1`, `x-stand-clock-1` and `x-stand-ask-1` ran before the stand-in found
namespaced tools or sent valid arguments; they showed nothing new.

### Owner-file inventory (item 3)

Each row took the inventory in one process, right before the start and 2 s after the exit. Only the reads the brief
names: SHA-256 of `~/.claude/settings.json` and `~/.codex/config.toml`; size and mtime of both `history.jsonl`
files (content never read); whether `~/.claude/projects/<key>` exists for the row's work folder (both spellings,
`/private/tmp/…` and `/tmp/…`); the changed KEY PATHS of `~/.claude.json` (values compared in memory, never printed
or stored); the names of files under `~/.codex/sessions` newer than a marker. Two null windows (N1, N2: `/bin/sleep 8`)
measured background noise. X1 and X2 ran outside the runner, with `env -i` and scratch HOME and CODEX_HOME.

| Check | Result over all 31 runner rows (28 exported + 3 harness retries) |
|---|---|
| `~/.claude/settings.json` | unchanged in every row |
| `~/.claude/history.jsonl` | unchanged in every row; its mtime after the batch (14:04) was 12:09, before the first row |
| `~/.claude/projects/<key>` | never created for any work folder |
| `~/.codex/config.toml` | unchanged in every row |
| `~/.codex/history.jsonl` | unchanged in every row; its mtime after the batch was the day before |
| `~/.codex/sessions` | no file newer than the marker in any row |
| `~/.claude.json` | see below |

`~/.claude.json` key paths that changed:

- **`cachedGrowthBookFeaturesAt`** — in all four live Claude windows (C6–C9) and in no other: the CLI's feature-flag
  cache time. The probe's bookkeeping, accepted. **No `projects.<work folder>` entry was added** (§3.10 expected
  one per run; 2.1.310 with this argv adds none).
- `promptQueueUseCount` — once, in C8's window. Not the probe's, most likely: C9 sent the same kind of multi-line
  prompt with the same argv and did not change it.
- `pluginUsage.<plugin>.lastUsedAt` / `usageCount` (codex, ecc, superpowers, swift-lsp) — in C10's and X17's windows.
  Not the probe's: C10 ran with a scratch `CLAUDE_CONFIG_DIR` (it wrote its own `.claude.json` there) and X17 is a
  Codex row; no row loads those plugins. Other Claude sessions on this Mac were running at the time.

Not checked, outside the brief's list: `~/.claude/sessions/`, `/tmp/cc-socks/`, `~/.codex/tmp/`,
`~/.codex/models_cache.json` and the owner's Codex sqlite stores (§3.10's accepted bookkeeping).

## Findings for K1 and U3

1. **`--tools ""` is the zero-tool form** on 2.1.310, and it is load-bearing (C2: 21 tools without it). Pin it
   with a test that the init's `tools` is empty.
2. **A tool call cannot run, but the TEXT can look like one** (C7). Haiku, given the bare question under the
   default agent prompt, wrote fake `<parameter …>` / `</invoke>` markup, a U+FFFD and an invented shell error.
   The plan's rules prompt fixed it in both forms (C8, C9). So: (a) never send a question without the rules; (b) the
   reply clean-up should drop markup-like lines and the replacement character, not only control characters; (c)
   `--system-prompt <rules>` is a working option (C5, C9): it replaces the 6.7k-character agent prompt, still sends
   the environment block, and cost about the same here. K1's choice.
3. **Read `is_error`, not `subtype`.** Signed out (C10) ends `subtype: "success"`, `is_error: true`. A model-sent
   tool call (C3, C4) ends `error_max_turns`, `is_error: true`, no `result`. Both must show the failure words.
4. **Unknown stream lines are normal now**: `rate_limit_event`, `system`/`thinking_tokens`, `thinking` blocks
   (adaptive thinking ran in C8 and C9). The reader should take the init, assistant text and the result, and skip the
   rest. `rate_limit_event` carries the account's utilization: never log it raw.
5. **The Codex watcher's "any shell item kills" rule acts AFTER the first command** (X6, X15): the
   `command_execution` line arrives after the sandboxed process started. The read fence plus an EMPTY work folder is
   the guard; the kill stops the second command and the answer. An `apply_patch` attempt and a `clock` call print no
   item at all (X7, X8); the sandbox refused the patch.
6. **`request_user_input_async` prints its question as an `agent_message`** and the turn goes on (X9). Take the
   last `agent_message` or the `--output-last-message` file, as the audit watcher already does.
7. **Codex sends requests with no sign-in** (X16, X17): no local check. Check readiness first (the plan does);
   `codex login status` is a 30 ms local check (X18). A signed-out or offline call retries and, with no network,
   lasts the full 45 s limit (X16).
8. **Both CLIs send the work folder's path to the provider** (C1, C5, X3: Claude's environment block; Codex's
   `<environment_context>`). Codex also sends the timezone, its `tmp/arg0` path under `CODEX_HOME`, and the per-user
   temp folder (in its permissions text). With the work folder at `<data folder>/corc/work`, the macOS user name goes
   in that path. Not repo-derived, but §4.5's "no paths leave the Mac" cannot cover the CLIs' own context.
9. **Codex analytics**: every stand-in exec tried `ab.chatgpt.com:443`; `-c analytics.enabled=false` stopped it and
   was accepted, against the stand-in (X10) and live (X19). corc's ruling: K1 pins it as a Corc-only key.
10. **The work folder in `/private/tmp` meets the fence's `:slash_tmp` deny** (X3 permissions text: `/private/tmp`
    denied, the work folder read). The more specific read won (X6, X15 read the folder). Production's work folder
    is in the data folder, so this probe-only overlap does not arise there.
11. Latency for the bubble: Claude answered in 1.5–2.3 s of API time (2.2–3.0 s per process); Codex luna in
    2.2–3.0 s (2.6–3.4 s per process). Both well under §4.5's 30 s and 45 s limits.

## Not proved

- Any Codex model but `gpt-6-luna` on the 0.164.0 list; an audit on 0.164.0 (the list is a Corc list only).
- That Codex keeps the pinned list against the real provider for every model: X11–X15 and X19 ran the real provider with
  the list and saw no code-mode host and only shell items, for `gpt-6-luna` (X19 too).
- K1's exact argv order and its init-check expectation: K1 pins both with its own fake-CLI tests; the raw init lines
  here are fixtures for that.
- A non-default Claude account (`CLAUDE_CONFIG_DIR`): this Mac has only the default account.

## Redaction review

Done before commit, on every file in the raw folder (a script, then a grep pass and `Scripts/scan-secrets.sh
--path docs/evidence/corc-headless-probe`, which passed):

- **Replaced:** the home folder → `~`; the per-user temp folder → `<tmpdir>`; every UUID shape (Claude
  `session_id` and `uuid`, Codex `thread_id`, rollout names) → `<id>` or a named placeholder; Anthropic request and
  message ids → `<request-id>` / `<message-id>`; thinking `signature` → `<signature>`; `rate_limit_event`
  `utilization` and `resetsAt` values and the two overage fields → `<redacted>`; Codex's `<timezone>` →
  `(redacted)`; stand-in ports → `127.0.0.1:<port>`.
- **Not exported:** the stand-ins' raw request bodies (they hold a hashed account id, Codex's installation id and
  per-run ids) — only the two `request-shape.json` summaries; Codex's 18k-character base instructions (size only).
- **Grep after export:** no UUID shape outside placeholders, no home-folder or per-user temp path, no owner name, no
  email, no IP but `127.0.0.1`, no token shape. The `sk-` hits are "task-specific", "task-related" and
  "task-relevant" inside the public model catalog.
- **Kept on purpose:** `~/.claude.json` key names (the brief's item; no values), plugin names in those key paths,
  executable paths with `~`, the work folders under `/private/tmp/corc-p0/`, pids.
