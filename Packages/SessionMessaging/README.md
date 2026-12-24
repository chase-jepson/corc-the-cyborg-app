# SessionMessaging — messages between agents (v1)

Durable messages between the agent panes of one project (core-three plan §3.9, §5, session S2). An agent
sends with its `commandos` tool; Corc stores the message, types it into the recipient at its next
pause (a one-line preface paste, the framed body paste, a guarded Enter), and calls it delivered only
when the recipient's own record of the prompt holds the message's wire id and the attempt's body nonce.
Built offline: the App's messaging service (F2) wires it to the bridge, the signals and the one injector.
Pure SwiftPM: `swift test`.

## States

```text
queued ─► typing ─► delivered ─► acknowledged
            │  └──► uncertain ──► delivered / acknowledged (a late whole record, a search, an ack)
            │                 └─► delivered (read_messages fetched the text)
            └─ returned (nothing was written) ─► queued
uncertain ─► requeued (Retry, after a search found nothing) ─► queued
queued ─► failed · expired · cancelled;  uncertain ─► cancelled
failed · expired ··► Send Again stores a NEW queued message (resentFrom); the original stays as it closed
```

- **Stored first.** A send is `queued` on disk before anything else; the delivery loop, never the sender's
  retry, moves it on. A retried tool call (same request id) is the same message.
- **One command id per write.** Never reused: a lost CAS is planned again under a new id; an I/O error is
  settled by reading the journal back for the write's id.
- **Write-ahead.** `typing` (with the attempt's body nonce) is written before the first byte reaches the
  pane. The outcome is written after the injector returns: a hop that wrote nothing puts the message back
  in the queue (the v0 apply-before-hop loss, R3, cannot happen); a hop that threw may have written part
  of it, so it is not confirmed (`interrupted`).
- **Delivered means recorded whole (A11).** Claude's `UserPromptSubmit` prompt or a Codex rollout user
  message holding the preface's wire id AND the attempt's body nonce, in the generation it was typed
  into, at or after the typing record. The preface alone means the body was lost: not confirmed, never
  delivered, and `ack_message` is refused until the agent fetched the text with `read_messages`. A turn
  start alone never counts.
- **Never re-typed on its own.** After a crash, a `typing` message is searched for in the recipient's
  records: found → delivered, else `uncertain`. A not-confirmed message waits for Chase's Retry, which
  searches first. At a cutover, delivered-but-unacknowledged messages go into the successor's kickoff and
  `read_messages`; only waiting messages go to the successor.
- **Send Again is a new message.** Chase's Send Again on a failed or expired message (`resend`) stores the
  same text, sender and hop to the same recipient as a new waiting message — its own id, wire id and request
  id, a fresh expiry, `resentFrom` naming the original — and the fold links the original back (`resentAs`).
  Once per original. A failed or expired message may have been typed before: a Retry put it back in the
  queue after its search found nothing. A record of that attempt that arrives while it waits again is not
  counted (`record` answers only a message being typed or not confirmed). So `resend` first searches the
  recipient's records for EVERY attempt that may have written into the pane (`LedgerMessage.typedAttempts`:
  each that left `typing` any way but `returned`, folded from the ledger), each with its own nonce and time:
  found whole in any → refused (`reachedAfterAll`), nothing stored; any that can't be searched → refused
  (`notChecked`). Nothing is typed again on a guess.
- **Bodies are cleaned like the injector cleans them.** Control and format characters dropped, Unicode
  line separators made line breaks, and any line that reads as Corc's own (after NFKC, case,
  Cyrillic/Greek look-alikes and leading punctuation or list markers) prefixed with "> ". The stored text
  is what `read_messages`, `message_status`, the Messages list and a kickoff show, so it can't forge a
  Corc line there either. AgentSignalsCore owns the shared vectors both packages must pass
  (`Tests/ContractFixtures/prompt-forgery-vectors.json` at the repository root; add vectors through it);
  this package's test reads that file and skips while it isn't on the branch, and its own pins cover each
  rule either way.

## Files

| Path | Role |
|---|---|
| `Model/` | `MessageWireID` (16–24 hex, unique in the recipient's open set), `BodyNonce` (16 hex, per attempt), `MessageBody` (cleaned, 16 KB, unframed), `MessagingAgent` (ledger key = project root, A25), `MessageLimits` |
| `Address/AgentAddressBook.swift` | Current name, former name or agent id; same project only; ambiguous → refused |
| `Ledger/` | `LedgerEvent` (+ file form), `MessageLedgerState` (in-place fold with per-recipient indexes; illegal transitions refused), `MessageLedger` (actor: send, typing, evidence, ack, reading, retry, Send Again, recovery, cutover) |
| `Delivery/` | `DeliveryPlanner` (FIFO, one in flight, generation stamp, body nonce, holds), `DeliveryDriver` (plan → typing record → inject → outcome), `MessageAttempt` (data: wire id, sender name, unframed body, nonce), `RecordedPrompt`, `DeliveryMarkers` and the search seam |
| `SessionAddress.swift` | v0 leftover, kept only for the App's offline status line until I1a (A18d) |

## Rules for callers (F2, F3, I1b)

- **The preface and the frame are AgentSignalsCore's.** Compose an attempt as
  `PromptSanitizer.sanitizeBody(attempt.body)` → `PromptBody.framing(_, nonce: attempt.bodyNonce.rawValue)`,
  `PromptLine.messagePreface(id: attempt.wireID.display, sender: attempt.senderName)`, then
  `PromptInjection.make(line:body:)`. This package holds no copy of either template.
- **The injector contract.** Return `.notWritten` only when no byte was written; `.submitted` or
  `.enterWithheld` once one was — with the injector's sentence and its reason code, which the ledger's
  `uncertain` event keeps (`code`, `detail`) and the message shows (`LedgerMessage.withheldEnter`); when the
  pane's screen held it, also its last look's facts (`WithheldLook`, under `look`: named numbers, flags and
  words, cleaned to letters and digits; no row shows them). Throwing means "unknown": the message turns not confirmed and is searched
  for before any re-type. A refusal that writes nothing (e.g. `.sameMarkerTwice`) is `.notWritten`.
- **Prompt origin.** `RecordedPrompt.origin` is `.owner` only when I1b's keystroke tap proves the owner
  sent it: real key, paste or drop input in that pane, ending with the owner's own submitting Enter.
  Bytes the terminal makes on its own (CPR, DA and OSC replies, focus in/out, mouse reports) and
  Corc's own injector writes are never owner input. The successor's kickoff, the handoff request
  and "Continue" are `.automation`; anything else (a scheduled or hook-made prompt, an origin you can't
  prove) is `.other`. Only `.owner`, newer than the last message turn, starts the loop guard over.
- **Markers.** Fill `RecordedPrompt.markers` with `PromptMarkers.markers(in:)` over the WHOLE recorded
  prompt, the pasted body included.
- **First turn is per generation.** `RecipientStatus.hasFinishedFirstTurn` is about the active
  generation: a Codex successor waits for its own first `task_complete`, whatever its predecessor did.
- **Reads.** The bridge's `read_messages` (it takes no cursor) is `readNewest(for:limit:changingState:now:)`:
  the agent's newest page, picked and read in ONE step, so a delivery meanwhile never pushes the newest
  message off it (review-f2 N2). A cursor walk is `readMessages(for:after:limit:now:)`. Both change state
  for the agent's active generation (a not-confirmed message it fetched turns delivered); a staged or
  retiring generation's `readNewest` passes `changingState: false`. The Messages list and the kickoff use
  `unconfirmed(for:after:limit:)`, which changes nothing. Pages are 20 by default and 50 at most, so one
  response stays under the bridge's 2 MB line. A page's `next` is a cursor (`c-` and an id), never a bare
  message id; a cursor that isn't one of the agent's is refused, never answered with an empty page. A
  walk follows queue order: a message delivered behind the cursor while the walk is under way is missed
  by that walk and shows in a fresh read without `after`.
- **Request ids.** `SendRequest(clientRequestID:)` needs a UUID the helper makes for each tool call and
  reuses only when it resends that same call. The key is (sender, request id): another sender's equal id
  is another message. The same id from the same sender for another recipient or text is refused
  (`requestReused`), never answered with the first message. The request id is never shown to an agent.
- **`message_status`.** `status(of:askedBy:)` takes a wire id (any message the asker sent or got) or a
  request id (only the asker's OWN sends: a sender whose send timed out holds just that id). The bridge's
  `send_request_id` argument maps to `status(ofRequest:askedBy:)`, the same lookup. Not found is
  `StatusRefusal`, with its own text for each.
- **Send Again (U2).** Chase's action only: no bridge tool, hook or automatic path calls `resend`. A source
  test scans every App and package source and allows the ledger's `resend` only inside its own declaration and
  in the App's `MessagingService+Actions.swift`, inside `func resend(message:)`, and allows a call of that wrapper
  only in the dispatchers it lists (none yet: U2 adds its one). Any "resend" word in a Swift string literal
  anywhere under `App/Sources` or `Packages/*/Sources` fails that scan by design: reword the string.
  `MessageLedgerState.resendRefusal(of:liveAgents:limits:)` is the one
  check: Corc's ask calls it with the project's live agent ids to offer the button, and
  `resend(_:book:search:now:)` runs it in the same step as its write, so the two never differ
  and a second click is `alreadyResent`. The check is pure, so a message typed before is searched for only at
  the click: pass the same search Retry uses, and show `reachedAfterAll` or `notChecked` as the refusal.
  `resend` only stores; kick the recipient's delivery loop after it, as after Retry. The message it stores
  meets every delivery rule (holds, the breaker, the loop guard, a rotation's floor, a Codex pane's first
  turn) like any other, and the recipient's waiting cap; the sender's sends for the hour are the agent's, and
  a resend neither needs nor uses one. Messages off is the App's check (`isDelivering`), as for Retry.
- **Threads.** Every journal call runs on the `MessageLedger` actor; never wrap it in the main actor (the
  file journal blocks on `fsync`). Open one ledger per project per process.

## Loop guard (A13)

A send in a turn a message started gets that message's hop + 1; past hop 6 it is refused ("Reply chain
too long — ask your owner"). After 10 message-started turns in a row with no owner prompt, deliveries to
that pane hold until the owner prompts it or clicks Keep Delivering. No sends to oneself. 30 sends per
agent per hour, 10 waiting per recipient, 24 h expiry. Both counts live in the ledger, so a restart keeps
them.

## Limits of this version

- The journal keeps every payload in memory and nothing compacts the ledger yet: it grows by at most one
  16 KB body (plus small state records) per message for the life of the project folder.
- Message-id matching inside prompt text is AgentSignalsCore's (`PromptMarkers`); this package takes the
  markers it found (`RecordedPrompt`) and a search seam (`RecordedPromptSearching`).
- Codex recipients get nothing before their first finished turn, and Codex writes stay off until C0b.
- A body cut short inside the paste (its end frame line missing) still counts as delivered when its start
  line arrived. C0 saw pastes up to 64 KB arrive whole, so v1 doesn't check for the end line (review-s2 M5).
