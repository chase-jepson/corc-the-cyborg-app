# AgentBridgeCore — the `commandos-agent` helper and the bridge socket

Session S5 of the core-three plan (unpublished plan "core-three" §3.1, §3.3, §3.9, §3.12).
The app embeds the helper at `Contents/Helpers/commandos-agent` (I1a) and serves the bridge socket
(F2). Pure SwiftPM; `swift test` runs it; every guard test was revert-checked.

## Package boundary

- The **library** `AgentBridgeCore` depends on AgentStateCore only. It never names AgentSignalsCore
  (`PackageBoundaryTests`, fail closed).
- The **executable** `commandos-agent` adds AgentSignalsCore, whose `ClaudeHookProjection` and
  `StatusLineProjection` build every `signals.jsonl` line (it owns the format on both sides). The
  library takes them through `SpoolLineProjector`.
- `bridge-probe` is a test helper, never shipped: a second Corc, a stand-in helper with a
  recursive stand-in builder, a stand-in pane root.

## The helper command line — one owner

`HelperInvocation` is the only builder and parser (`parse`, `arguments`, `shellCommand(helperPath:)`).
The app (I1a, from OrchestrationCore) imports this library for it and never copies the format.
Every subcommand carries `--data-root` and `--socket`; nothing comes from HOME (I27). Hook and
status-line commands are shell strings with every word POSIX single-quote-escaped on Unicode scalars;
the user's status-line command is one argument after `--` (I29).

## The three subcommands

- `hook`: empty stdout and exit 0 on every path, crashes included; a 200 ms deadline; one
  `O_APPEND | O_NONBLOCK` write, no lock; input nested past 64 levels is spooled unread (I24).
  The helper never makes or rolls `signals.jsonl`'s folder: the app makes `agents/<id>/` before a
  launch, and the reader rolls the file. One more write, before that append: the whole reply of a
  `Stop` the line's builder asks to keep (it holds a rotation marker and is over 1 KB) goes into the
  agent's `replies/` folder (AgentStateCore's `ReplyCaptureStore`: 0600, at most 256 KB, at most 8
  files), and the line names it. With no `replies/` folder nothing is kept and the line is as before.
- `statusline`: spool a projection (200 ms budget, a failure or a crash never skips the exec), then
  `execve /bin/sh -c <his command>` with the same stdin, cwd, env, stderr and signal mask. No cap, no
  process group of its own (A5).
- `mcp`: the `commandos` stdio MCP server, five tools pre-approved by exact name
  (`BridgeTool.qualifiedName`).

## For F2: the bridge contract

- `BridgeServer.start(layout:verifier:handler:)` serves only under `run/agent.lock`;
  `.anotherCommandOSServes` means messages are off in this process (A14). `stop()` on quit.
- Each call reaches `BridgeRequestHandling.handle(_:)` as a `BridgeCall`: the operation, the caller
  **proved** from the socket peer's process tree (`PeerVerifier` over your `AgentProcessDirectory`,
  A12), and its `requestID`. Same-project, active-generation (I3) and loop-guard checks are yours.
- **Request ids.** The helper mints a fresh random UUID per tool call and resends a call once, with
  the same id, when its request went out and no answer came (a timeout, the app's own `timed_out`, a
  connection broken before a full reply). Dedupe sends by (caller, request id) in the ledger.
- **Idempotency.** The resend can arrive while the first attempt is still inside `handle`. Anything
  `handle` does before the ledger's own request-id dedupe runs twice, possibly at the same time, and
  must be safe that way.
- **Status by request id.** A send that got no answer tells the agent "…check message_status
  <request id>…". `message_status` with a UUID arrives as `.sendStatus(requestID:)`: look it up by
  (caller, request id).
- **Sizes and time.** Request lines up to 128 KB (16 KB bodies); answers up to 2 MB, else the agent
  gets "too many messages to return at once" — `read_messages` needs paging. The server answers
  `timed_out` at its own 5 s deadline; with the one resend, a tool call can take up to about 10 s.
- **Codex.** If Codex's sandbox blocks the socket (C0b M-C3, unproven), its tools say "Corc is
  not reachable" and it stays receive-only: delivery types into its pane and needs no socket.
