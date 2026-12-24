# CorcAsksCore

The asks feed of Corc's bubble (step 6 A1; unpublished plan "step6-corc" §4.4, T6). Pure and
deterministic: no actors, no timers, no clock, no I/O. U2 wires it into the App.

## The contract

1. **Snapshot.** Each time the bubble needs the asks, the App fills one `AskSources` from the live services (the
   field map below). Nothing in this package keeps state between two snapshots: the existing state stays the only
   source of truth, so an answer in either place (banner or bubble) empties both.
2. **Feed.** `CorcAskFeed.asks(from:)` returns the asks in the bubble's kind order. Each `CorcAsk` has an identity,
   Corc's words (templates in `CorcAskWords`, filled from the banner's `detail`, never its `text`), buttons (✓, ✗,
   then the others, each with a `CorcAskRoute`), a size, a sound cue and an animation cue.
3. **Book.** The App keeps ONE `CorcAskBook` per run (no file: A6b's scope is the run). For each snapshot, in this
   order and from the SAME snapshot: `book.unseen(asks)` names the new asks (never one already answered or put
   off), the only ones that play the sound and the `newAsk` / `paneHeld` cue; then `book = book.updated(with:
   sources)`; then `book.visible(asks)` is what the bubble shows (kind order, then oldest first, without Later,
   Dismiss or answered asks).
4. **Answer.** Every click goes through `AskAnswer.perform(click, live: <a FRESH snapshot>, book:)`, from the bubble
   (`.bubble(id, route)`) AND from the cell's banner (`.banner(pane:source:occurrence:action:)`; the cell knows
   the occurrence from `PaneAutomationBoard.entries`). Keep the returned `book`. On `.run(route)` carry out
   `route.handler`: `.bannerClick(PaneBannerClick)` through the cell's existing dispatch, `.place(_)` by opening that
   place, `.service(_)` by calling that service, `.bubbleOnly` by nothing. On `.changed` show `result.message`
   ("That ask changed."). On `.alreadyAnswered` run nothing.
   - Only a real answer latches the ask (Rotate, Not Now, Rotate Anyway, Cancel, Try Again, Start Fresh, Allow,
     Hand Off, Keep Delivering, Do Nothing/Dismiss, Retry, Send Again). A look or a setup step (Show Pane, Turn On Usage, the ✓
     Show fallback, every place) never latches, so the banner's own answers stay open; from the bubble it also hides
     the ask there, as Later does — except Show on the Send Again ask, which stays. Show Handoff and Show Details
     change nothing.
   - Before a `.bannerClick(.perform(action))`, check the agent service's `availability` (rotation:
     `RotationService.availability`, `App/Sources/Orchestration/Rotation/RotationService.swift:113`;
     `RotationService.perform` returns nothing and Rotate Now / Start Fresh return early on it). On a refusal, and
     whenever a handler runs nothing after all (Chase cancels `FailoverConfirm`, `MessagingService.retry` does not
     retry until a search), call `released(id)` on the CURRENT book — the handler is async and the book is a value,
     so never on the copy `perform` returned before it.
   - `MessagingService.retry(message:)` returns nothing today (`MessagingService+Actions.swift:83-101`: it returns
     silently when `find` or `writingLedger` is nil, and `.notChecked` or a thrown error only sets `actionProblem`
     in the Messages sheet). U2 makes it return its outcome (async, or a callback), calls `released(id)` on
     `.notChecked` or an error, and shows the reason in the bubble (review-a1 delta SHOULD-1).
   - Send Again (`.resendMessage(message:)`, Chase's Q-C ruling 2026-10-27) is U2's new
     `MessagingService.resend(message:)`, in `MessagingService+Actions.swift` beside `retry`: guard `isDelivering`
     (else show `offText`), find the message's project and its writing ledger, build that project's
     `AgentAddressBook` from its live agents at their newest generation off the main actor (as
     `AppMessagingDirectory.project(of:)` does), call `MessageLedger.resend(id, book:, search: promptSearch(layout),
     now:)` — the same search Retry passes — then `kick(recipient, in: project)`, as `retry` does after
     `.requeued`. A message typed before it failed or expired is searched for at the click (the ask's up-front
     check can't search, so it still offers Send again): found → `ResendRefusal.reachedAfterAll`, records that
     can't be searched → `.notChecked`. On a thrown `ResendRefusal` (or any error) call `released(id)` on the
     CURRENT book and show its `description` in the bubble. It is Chase's action only: no bridge tool, hook or
     automatic path may call it. `Packages/SessionMessaging/Tests/SessionMessagingTests/ResendOwnerOnlyTests.swift`
     scans every App and package source: the ledger's `resend` only in `func resend(message:)` there, and a call of
     `resend(message:` only in the dispatchers it lists — U2 adds its one bubble dispatcher to that list.
   - Show on the Send Again ask opens the Messages list and leaves the ask in the bubble until Send again or
     Dismiss (corc, review-msg1 SHOULD-2). Every other look still hides its ask, as Later does.
   - Not Now, Rotate Anyway, Cancel and Try Again go to the rotation coordinator as commands with no `availability`
     check (`RotationService.swift:163-166`). No path that drops one is known; U2's QA confirms it, because a dropped
     command would leave the banner latched (review-a1 delta LOW-3).
5. **Notifications.** `AgentNotice.post` records each post: `map = map.posting(id:, post)`. A banner's notice is
   owned by its board SLOT: record `.init(kind:, owner: .slot(pane:, source:))` at post time (no occurrence
   needed; `.init(kind:, ask:)` with a banner ask reads as its slot too). Another ask's notice is owned by that
   ask (`.init(kind:, ask:)`); a notice about no ask records `ask: nil` — Rotated, a failover batch, and a post
   whose banner is no ask (a limit "handing off" with no button). Post and publish its banner in ONE main-actor
   turn, with no sweep between them: `RotationService+Agents.swift:107-111` posts before `refreshDisplay`, so a
   sweep there would see the slot without its ask (or publish first). After each snapshot,
   `let sweep = map.sweep(liveAsks: Set(asks.map(\.id)))`, remove `sweep.remove` from Notification Center, keep
   `sweep.map`: a banner's notice goes only when its slot holds no ask in the feed, so a new occurrence of the same
   news (due → forced, a limit hit whose typed "continue" failed) keeps it. Never read delivered notifications
   back. Waiting alerts keep their own sweep. Sweep on EVERY board publish or clear, not only when the bubble reads
   the asks: otherwise a limit-hit notice can live on into a later, unrelated ask in the same slot (Do Nothing
   empties the slot, no sweep runs, then a near-limit offer arrives; review-a1 delta LOW-2).

## Field map for U2 (main 9f3c11be)

| `AskSources` field | Filled from |
|---|---|
| `now` | the snapshot time (`Date()`), the same `now` passed to `PaneAutomationBoard.entries(for:at:)` |
| `timeText` | `LimitTimeText()` (`Packages/OrchestrationCore/Sources/OrchestrationCore/LimitWatchFacts.swift:134`), as the limit watch formats its banners |
| `panes` | one `AskPane` per `AgentLauncher.allPanes` entry (`App/Sources/Orchestration/AgentLauncher.swift:703`), in the grid's order |
| `AskPane.id` | `SessionPane.id` (the board's pane key) |
| `AskPane.label` | `SessionPane.metadata.label` (`Packages/SessionPaneCore/Sources/SessionPaneCore/SessionPaneMetadata.swift:10`) |
| `AskPane.entries` | `hub.board.entries(for: id, at: now)` (`Packages/OrchestrationCore/Sources/OrchestrationCore/PaneAutomationBoard.swift:76`) |
| `AskPane.messageHeldForSubAgent` | `AgentSignalsService.mayTypeIntoCodex(pane:)`, the pane's `AgentPaneMonitor.isCodexSubAgentAskDue`, and the first queued message to its agent (`MessagingService.firstQueuedMessage(to:)`), with messages delivering |
| `AskPane.hasWaitingAlert` | the pane is in `WaitingAlertPolicy.outstanding` (`Packages/SessionPaneCore/Sources/SessionPaneCore/WaitingAlertPolicy.swift:86`, private today: U2 adds a public read, e.g. `alertedPanes`), read through `WaitingAlertMonitor.policy` (`App/Sources/Sessions/WaitingAlertMonitor.swift`) |
| `failedMessages` | every `.failed` or `.expired` `LedgerMessage` in `MessagingService.ledgers` (`App/Sources/Orchestration/Messaging/MessagingService.swift:49`) |
| `AskFailedMessage.id` | `LedgerMessage.id` (`Packages/SessionMessaging/Sources/SessionMessaging/Ledger/LedgerMessage.swift:85`) |
| `AskFailedMessage.recipientName` | `LedgerMessage.message.recipientName` (`Packages/SessionMessaging/Sources/SessionMessaging/Ledger/LedgerEvent.swift:15`) |
| `AskFailedMessage.state` | `LedgerMessage.state` (`.failed` / `.expired`) |
| `AskFailedMessage.sendAgain` | `.sent` when `LedgerMessage.resentAs` is set; else `.offered` when `MessagingService.isDelivering` and `MessageLedgerState.resendRefusal(of: id, liveAgents:)` is nil, with `liveAgents` the ids of the project's live agent panes not being retired (`AgentLauncher.sessions()`, as `callFacts` picks them, `MessagingService+Actions.swift:138`); else `.unavailable`. No address book (its project keys read the disk) is built for this |
| `AskFailedMessage.closedThisRun` | the message got its Failed/Expired notice in THIS run: `notifyNewlyClosed` (`MessagingService.swift:375`) posted it. `notified` (`:72`) is not enough: it also holds the ones that closed before the ledger opened (`:166`). U2 adds a set of the ids posted this run |
| `uncertainMessages` | every `.uncertain` ("Not confirmed") `LedgerMessage` in `MessagingService.ledgers` (`MessagingService.swift:49`), while `MessagingService.isDelivering` (`:142`; the Messages list's Retry and Cancel are off otherwise, `MessagesView.swift:142-151`) |
| `AskUncertainMessage.id`, `.recipientName` | `LedgerMessage.id` and `message.recipientName`, as for `failedMessages` |
| `playbooksNeedingReview` | each `PlaybookRow` of `PlaybookService.library.projects[].playbooks` whose `record.mode == .needsReview` (`App/Sources/Playbooks/PlaybooksProviding.swift:217-244`); several rows may share a key (a copy's group), the feed keeps one ask per key |
| `AskPlaybook.key` | `PlaybookRow.key` (`PlaybooksProviding.swift:221`), field for field (`repository`, `projectSubpath`, `id`) |
| `AskPlaybook.displayName` | `PlaybookRow.displayName` (`App/Sources/Playbooks/Views/PlaybooksSidebar.swift:84`) |
| `playbookUnreadableState` | `PlaybookService.library.unreadableState` (`PlaybooksProviding.swift:171`) |
| `isNotificationsOffNoticeVisible` | `NotificationPermission.shared.isNoticeVisible` (`App/Sources/Sessions/NotificationPermission.swift:37`) |
| `fileConflicts` | each `FileWorkspaceViewModel.liveWorkspaces` workspace (`App/Sources/Files/FileWorkspaceViewModel.swift:680`) whose `conflict` is set (`:72`) |
| `AskFileTab.projectID` | `FileWorkspaceViewModel.projectID` (`:660`) |
| `AskFileTab.fileURL` | `FileWorkspaceViewModel.activeBuffer?.url` (`:228`; `EditorBuffer.url`, `Packages/FileWorkspaceCore/Sources/FileWorkspaceCore/Buffer/EditorBuffer.swift:25`): the conflict belongs to the tab activated before it was set |

The message holds (`MessagingService.holds`) reach the feed through the `.messages` banner (A0's `.messageLoop` and
`.breaker` details), so they have no field of their own. The asks that answer Chase's own click (provider ask,
Relaunch ask, sign-in elsewhere, shared folder, missing project) have no field: they are never in the feed.

## Routes and the places they open

| Route | Handler | Opens |
|---|---|---|
| `.banner(pane, source, action)` | `.bannerClick(PaneBannerClick.of(action, on: source))` | the cell's dispatch (`App/Sources/Sessions/SessionGridView.swift:240`) |
| `.focusPane(pane)` | `.place(.paneFocus)` | `SessionGridModel.focus` (`App/Sources/Sessions/SessionGridModel.swift:381`), which also clears the waiting notification |
| `.openMessages(message:)` | `.place(.messages)` | the Agents sheet's Messages list (`App/Sources/Orchestration/AgentsSheet.swift`), at the message (`MessagingService.find`, `MessagingService+Actions.swift:173`) |
| `.resendMessage(message:)` | `.service(.messageResend)` | U2's `MessagingService.resend(message:)` over `MessageLedger.resend` (contract step 4); `released(id)` when it stores nothing |
| `.retryMessage(message:)` | `.service(.messageRetry)` | `MessagingService.retry(message:)` (`App/Sources/Orchestration/Messaging/MessagingService+Actions.swift:83`), the Messages list's Retry; `released(id)` when it does not retry |
| `.openPlaybook(key)` | `.place(.playbook)` | the Playbooks window at the row (Approve Changes, `App/Sources/Playbooks/Views/PlaybookControlsBar.swift`) |
| `.openPlaybooksBanner` | `.place(.playbooksStatusBanner)` | the Playbooks window (`PlaybookStatusBanner`'s Move Aside and Start Fresh) |
| `.openNotificationSettings` | `.place(.notificationSettings)` | `NotificationPermission.openSettings` (`NotificationPermission.swift:73`) |
| `.showFile(tab)` | `.place(.fileTab)` | the project's editor tab with `SaveConflictBanner` |
| `.later`, `.dismiss` | `.bubbleOnly` | nothing outside the bubble; the bubble may offer them on any live ask |

Only a real answer latches the ask (contract step 4).
