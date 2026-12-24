import Foundation
import HelpCore
import XCTest

/// The automation topics (core-three plan F6 #2, A18e) state rules and numbers the code enforces. Each
/// fact pairs a source fragment that holds the rule with the Help sentence that states it, so changing
/// one without the other fails here, naming both. It reads the source text of the packages that own the
/// rules; it proves no behavior — their own suites do.
final class HelpAutomationFactsTests: XCTestCase {
  private struct Fact {
    let source: String
    let code: String
    let topic: String
    let help: String
  }

  private static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // HelpCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // HelpCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  private static let meter = "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Display/ContextMeterText.swift"
  private static let fold = "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Reading/ContextReadingFold.swift"
  private static let limits = "Packages/SessionMessaging/Sources/SessionMessaging/Model/MessageLimits.swift"
  private static let trigger = "Packages/SessionRotation/Sources/SessionRotation/Model/RotationTrigger.swift"
  private static let builder = "Packages/SessionRotation/Sources/SessionRotation/Handoff/CommandOSHandoffBuilder.swift"
  private static let settings = "Packages/SettingsCore/Sources/SettingsCore/AutomationSettings.swift"
  private static let orchestration = "Packages/OrchestrationCore/Sources/OrchestrationCore/"
  private static let verdict = "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputStateMachine.swift"
  private static let planner = "Packages/SessionMessaging/Sources/SessionMessaging/Delivery/DeliveryPlanner.swift"
  private static let ledgerState = "Packages/SessionMessaging/Sources/SessionMessaging/Ledger/MessageLedgerState.swift"
  private static let messagingText = "Packages/OrchestrationCore/Sources/OrchestrationCore/Messaging/MessagingText.swift"
  private static let automationTab = "App/Sources/Settings/AutomationSettingsTab.swift"
  private static let limitWatch = "Packages/OrchestrationCore/Sources/OrchestrationCore/LimitWatchPane.swift"
  private static let failover = "Packages/OrchestrationCore/Sources/OrchestrationCore/Failover/"
  private static let limitBanner = "Packages/SessionAllocation/Sources/SessionAllocation/Limits/LimitBanner.swift"

  private static let injectionHold = "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputState.swift"

  private static let facts: [Fact] = [
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "run?.isCutoverWon = true",
      topic: "context-and-rotation", help: "If the checks pass, Corc records the switch and tries to give the fresh session the old session's cell."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if outcome.isOldSessionHeld {",
      topic: "context-and-rotation", help: "A running git command can keep the old session open until the command finishes."),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: "case .retiring:", topic: "context-and-rotation",
      help: #"| "Finishing the handoff…" | None. Corc has already recorded the switch. |"#),
    // CT-176: the scrolled lead's hold words, quoted where Help describes the wait.
    Fact(
      source: injectionHold,
      code: #"case .leadScrolledUp: "This session was scrolled up, so its messages wait for its next turn.""#,
      topic: "agent-messages", help: "This session was scrolled up, so its messages wait for its next turn."),
    Fact(
      source: injectionHold,
      code: #"case .leadScrolledUpForHandoff: "This session was scrolled up, so its handoff waits for its next turn.""#,
      topic: "agent-messages", help: "This session was scrolled up, so its handoff waits for its next turn."),
    Fact(
      source: injectionHold,
      code: #"case .leadScrolledUpForHandoff: "This session was scrolled up, so its handoff waits for its next turn.""#,
      topic: "context-and-rotation", help: "This session was scrolled up, so its handoff waits for its next turn."),
    // Claude always opens fullscreen (Chase 2026-10-14).
    Fact(
      source: orchestration + "AgentLaunchResolver.swift", code: #"claudeFullscreenVariable = "CLAUDE_CODE_NO_FLICKER""#,
      topic: "agents-and-accounts", help: "in Claude's fullscreen view. This overrides `CLAUDE_CODE_NO_FLICKER`"),
    Fact(
      source: orchestration + "AgentLaunchResolver.swift", code: #""CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN": "0""#,
      topic: "agents-and-accounts", help: "and `CLAUDE_CODE_DISABLE_ALTERNATE_SCREEN` in your login environment and in your Claude settings files."),
    // The context meter's chips (F1).
    Fact(source: meter, code: #"chip = "\(percent)%""#, topic: "context-and-rotation", help: "| `42%` |"),
    Fact(source: meter, code: #"chip = "~\(percent)%""#, topic: "context-and-rotation", help: "| `~42%` |"),
    Fact(
      source: meter, code: #"chip = age.map { "\(number) · \($0.short)" } ?? number"#, topic: "context-and-rotation",
      help: "| Grey `42% · 12 min` |"),
    Fact(
      source: meter, code: #"chip = "\(Self.tokens(tokens)) tok""#, topic: "context-and-rotation",
      help: "| Grey `84K tok` |"),
    Fact(source: meter, code: #"chip = "—""#, topic: "context-and-rotation", help: "| Grey `—` |"),
    // A Codex reading is live-proven (C0b delta 10); only a compaction leaves it unread until the next turn.
    Fact(
      source: fold, code: #"reason: "Compacted — the size shows after the next turn.""#, topic: "context-and-rotation",
      help: "Right after a Codex compaction, the chip shows `—` until the next turn ends. "
        + #"The hover says "Compacted — the size shows after the next turn.""#),
    // C0b2 R7: a Codex successor starts only where Codex trusts the folder or its main repository root;
    // lane-cx3 (e): the folder's own entry decides first, as in Codex 0.161.0.
    Fact(
      source: orchestration + "CodexProjectTrust.swift",
      code: "return levels(root) == [\"trusted\"]", topic: "troubleshooting",
      help: "Corc starts it only where Codex's settings trust the folder or its main repository."),
    Fact(
      source: orchestration + "CodexProjectTrust.swift",
      code: "if !own.isEmpty { return own == [\"trusted\"] }", topic: "troubleshooting",
      help: "a folder Codex trusts starts even when its repository is set to untrusted, and a folder set to "
        + "untrusted never starts."),
    // review-cx4 LOW-6, review-cx6: Retry's search reads every rollout the Codex CLI held open since the
    // attempt, closed ones included; a record in a sub-agent's is no delivery.
    Fact(
      source: orchestration + "Messaging/SpoolPromptSearch.swift",
      code: "for path in rollout.heldOpen + seenOpen where !paths.contains(path) { paths.append(path) }",
      topic: "agent-messages",
      help: "every Codex log that session had open since the message was typed, also one it closed since"),
    Fact(
      source: orchestration + "Messaging/SpoolPromptSearch.swift",
      code: #"static let recordInSubAgent = "The message went into a sub-agent's conversation, not this session's.""#,
      topic: "agent-messages",
      help: "If the message went into a sub-agent's conversation, Retry changes nothing and the list says so."),
    Fact(
      source: orchestration + "CodexProjectTrust.swift",
      code: #"public static let notTrustedReason = "Open this folder once in Codex first.""#, topic: "troubleshooting",
      help: #"the handoff stops and says "Open this folder once in Codex first.""#),
    // review-cx4 on cx6 (trust-layers, lane-cx9): Codex 0.161.0 merges the system, account and managed
    // layers for trust; an unreadable layer or a forced managed-preferences config refuses.
    Fact(
      source: orchestration + "CodexProjectTrust.swift",
      code: "return [system, CodexThreadUnloadDelay.config(codexHome: codexHome)] + profile + [managed]", topic: "troubleshooting",
      help: "your Codex `config.toml`, the Mac's `/etc/codex/config.toml`, and the Mac's "
        + "`/etc/codex/managed_config.toml`, which wins over both."),
    Fact(
      source: orchestration + "CodexProjectTrust.swift",
      code: "if !isForcedConfig(), let trust = mergedTrust(files: files, read: read),", topic: "troubleshooting",
      help: "If Corc can't read one of them, or a device management profile sets Codex's config, the handoff stops."),
    // CT-122 (lane-cx9): Codex writes hold while Codex shows a sub-agent's conversation, or while CommandOS
    // can't tell which conversation shows (a cut status line among the cases).
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputState.swift",
      code: #""Codex is showing a sub-agent's conversation, so Corc holds its messages until you go back to the main one.""#,
      topic: "agent-messages",
      help: "the recipient is a Codex session that shows a sub-agent's conversation, where anything typed would go to "
        + "the sub-agent."),
    // CX4's row, CX7: the hooks screen is a named dialog that holds, with words.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexApprovalShapes.swift",
      code: #"static let hooksTitle = "Hooks need review""#, topic: "agent-messages",
      help: "Codex shows \"Hooks need review\" in the recipient's pane. An Enter there would pick **Review hooks**"),
    // Live miss 1: a Codex key lapses on the idle main box only when it went to a `/side` box. Any other key keeps its hold.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputStateMachine.swift",
      code: "return drafts.isOnlySideBoxKeysUnsent && isAnsweredByCodexIdleBox(", topic: "agent-messages",
      help: "a key you pressed in a `/side` conversation, like the ^c that closes it, stops holding once the main conversation's empty input box has stood a few seconds"),
    // M3 (Chase, 2026-11-02, provisional words): every typed kind holds while a Codex sub-agent may run.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputState.swift",
      code: #"case .codexSubAgentRunning: "A Codex sub-agent is running, so Corc holds its messages until it ends.""#,
      topic: "agent-messages",
      help: "a Codex sub-agent is running in the recipient's session. A sub-agent's approval could land as Corc presses Enter"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputStateMachine.swift",
      code: "if provider == .codex, let hold = codexSubAgents.hold, !(isDoubtPassed && hold == .codexSubAgentUnclear) { holds.append(hold) }",
      topic: "agent-messages", help: "**Deliver Now** then sends it anyway, and it passes only this hold."),
    // cl5a (PQ-3, provisional words): Claude writes hold while Claude shows a teammate's conversation, or while
    // CommandOS can't tell which one shows (its agent list focused among the cases); the handoff request too.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputState.swift",
      code: #""Claude is showing a teammate's conversation, so Corc holds its messages until you go back to the main one.""#,
      topic: "agent-messages",
      help: "the recipient is a Claude session that shows a teammate's conversation, where anything typed would go to "
        + "the teammate."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Screen/ClaudeViewReader.swift",
      code: "guard !list.contains(where: \\.isFocused), shown.count == 1, let index = shown.first else { return .unclear }",
      topic: "agent-messages",
      help: "Corc can't tell which conversation a Claude session shows, for example while Claude's agent list has "
        + "the keyboard, while a dialog shows in place of Claude's input box, or while the list has more agents than the "
        + "pane can show and `main` is cut off."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Screen/ClaudeViewReader.swift",
      code: "guard let box = inputBox(rows) else { return .unclear }", topic: "agent-messages",
      help: "while a dialog shows in place of Claude's input box"),
    // review-cl5d MUST-1 (provisional words): off Claude's full-screen view, writes hold only while an agent lives.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputState.swift",
      code: #""Claude isn't showing its full-screen view, so Corc can't see where typed text would go.""#,
      topic: "agent-messages",
      help: "a Claude session with a teammate or a background sub-agent isn't showing its full-screen view, for example "
        + "in screen reader mode, so Corc can't see where typed text would go;"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Screen/ClaudeViewReader.swift",
      code: "guard screen.isAlternateScreen else { return hasAgents ? .notFullScreen : .noList }",
      topic: "context-and-rotation",
      help: "Both also wait while a Claude session with a teammate or a background sub-agent isn't showing its "
        + "full-screen view."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Screen/ClaudeViewReader.swift",
      code: "case .teammate?: .claudeTeammateViewShown", topic: "context-and-rotation",
      help: "The handoff request waits like a message while a Claude session shows a teammate's conversation"),
    // cl5a (review-cl5d M3, S5): a teammate's report starts a lead turn with no hook; every write waits for it, 15 s
    // at most when no such turn shows.
    Fact(
      source: verdict, code: "public static let reportWaitSeconds: TimeInterval = 15", topic: "agent-messages",
      help: "Claude then starts a turn for the teammate's report, and the message waits until that turn ends. If no "
        + "such turn shows, it waits 15 seconds;"),
    Fact(
      source: verdict, code: "if reportDue != nil { holds.append(.teammateReportDue) }", topic: "context-and-rotation",
      help: "and while a teammate's report is coming: a teammate just went idle, stopped, or sent the session a message."),
    // cl5b (CT-176, PQ-1 and PQ-2; provisional words): rule 4 reads a Claude lead's own rows, so its teammates' timers
    // hold no message and no handoff request — at a proven bottom of its flow only.
    Fact(
      source: verdict, code: "guard provider == .claude, let region = context.leadRegion else { return false }",
      topic: "agent-messages",
      help: "a Claude session at its prompt takes messages while its teammates or background sub-agents work: the timers "
        + "in its agent list under the input box don't hold them."),
    Fact(
      source: "Packages/SessionPaneCore/Sources/SessionPaneCore/PaneScrollInput.swift",
      code: "static let provenHarmlessButtons: Set<Int> = [65, 0, 1, 2, 32]", topic: "agent-messages",
      help: "After you turn the mouse wheel up or press Page Up in that pane, its conversation may no longer show its "
        + "newest line"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Screen/ClaudeLeadRegionWatch.swift",
      code: "if size != next.lastSize { next.bottomProvenAt = nil }", topic: "agent-messages",
      help: "Resizing the pane, or a dialog in place of Claude's input box, does the same."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSupport.swift",
      code: #"public static let provenScrollInputVersions: Set<String> = ["2.1.303", "2.1.308", "2.1.310"]"#, topic: "agent-messages",
      help: "On Claude 2.1.302, so does any other key except text, Backspace and Enter, and any click in the pane."),
    Fact(
      source: verdict, code: "return region.isQuiet(for: Self.quietOutputSeconds, now: now, readThrough: context.terminal.lastFrameSequence)",
      topic: "context-and-rotation",
      help: "After **Rotate Anyway**, a Claude session at its prompt gets the handoff request at once, even while its "
        + "teammates still work"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexScreenReader.swift",
      code: #"case .statusLineCut: "the pane is too narrow for Codex's status line""#, topic: "agent-messages",
      help: "Corc can't tell which conversation a Codex session shows, for example when the pane is too narrow for "
        + "Codex's status line"),
    // review-cx9 MUST-1, SHOULD-1, MUST-A, LOW-A: with no second thread, the main conversation reads from a status
    // line that ends with the thread's own name (before any label test) or, with no label, the folder; a custom one
    // that ends otherwise holds.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexScreenReader.swift",
      code: "if !isLabelRule, !isCut, endsWithOwnName(status, threadName) {",
      topic: "agent-messages",
      help: "or your Codex status line ends with neither the session's folder nor the conversation's name;"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexScreenReader.swift",
      code: "return isFolder(last) ? .mainConversation : .cannotTell(.labelUnclear)",
      topic: "agent-messages",
      help: "or your Codex status line ends with neither the session's folder nor the conversation's name;"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexScreenReader.swift",
      code: """
        if hasItemAfterOwnName(status, threadName) {
                if case .subAgent(let name) = label { return .subAgent(label: name) }
                return .cannotTell(.labelUnclear)
              }
              return .mainConversation
        """,
      topic: "agent-messages",
      help: "If it shows a side conversation, return to the main conversation before sending;"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexScreenReader.swift",
      code: """
        guard reading == .mainConversation, let screen, hasWrappedStatusFooter(screen, threadName: threadName, folder: folder) else { return reading }
            return .cannotTell(.statusLineWrapped)
        """,
      topic: "agent-messages",
      help: "Codex's status line wraps onto a second row and Corc can't tell which conversation has the input box. "
        + "Widen the pane so Corc can read the full status line."),
    // review-cx9 DELTA 4 (lane-cx10): Codex animates its status line when the effort changes to Max or Ultra;
    // a main reading holds for a moment after the owner's key, Deliver Now included.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexScreenReader.swift",
      code: "public static let keyAnimationSeconds: TimeInterval = 3.5", topic: "agent-messages",
      help: "you pressed a key in a Codex session in the last few seconds. When a key changes Codex's reasoning "
        + "effort to Max or Ultra, Codex animates its status line, and Corc can't read it until the animation "
        + "ends. This holds Deliver Now too;"),
    // review-cx3 S1: in no git repository, the refusal says what can work there.
    Fact(
      source: orchestration + "CodexProjectTrust.swift",
      code: #"+ "Use a git repository Codex trusts, or list this folder as trusted in Codex's config.toml.""#,
      topic: "troubleshooting",
      help: "a git repository Codex trusts, or the folder listed as trusted in Codex's config.toml."),
    // C0b3 delta 5 (lane-cx4), CX1: Codex's recap and thread title drop every `-c` MCP server, ours included; CX2: Corc's
    // one file in the Codex folder keeps both working, and without it they fail.
    Fact(
      source: orchestration + "AutomationLaunchArguments.swift", code: #"let server = "mcp_servers.\(BridgeTool.serverName)""#,
      topic: "troubleshooting",
      help: "Turning the servers off there also drops the `commandos` server that Corc adds at launch, so the side conversation can't start."),
    Fact(
      source: orchestration + "AutomationLaunchArguments.swift",
      code: #"let profile = parts.passesCodexProfile ? ["-p", CodexMessageToolsProfile.profileName] : []"#,
      topic: "troubleshooting",
      help: "Corc's file in your Codex folder keeps `/recap` and conversation titles working"),
    Fact(
      source: orchestration + "CodexMessageToolsProfile.swift", code: #"public static let fileName = "\(profileName).config.toml""#,
      topic: "settings", help: "Corc writes one file there, `corc-message-tools.config.toml`"),
    Fact(
      source: orchestration + "CodexMessageToolsProfile.swift", code: #"public static let profileName = "corc-message-tools""#,
      topic: "data-locations", help: "`corc-message-tools.config.toml` in Codex's, and only once Codex typing is on."),
    // CX5, Chase's "Yes, resume it": what a goal at its limit takes, and that only the limit's own note counts.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Inject/PromptLine.swift", code: #"public static let goalResume = PromptLine(value: "/goal resume", marker: goalCommandMarker)"#,
      topic: "usage-limits", help: "it types `/goal resume` instead"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexLimitShapes.swift", code: #"static let goalNote = "Goal hit usage limits (/goal resume)""#,
      topic: "usage-limits", help: "A goal you paused yourself stays paused."),
    // CX5, D5: the recorder's folder, its life and its count, as Help says them.
    Fact(
      source: orchestration + "CodexLimitRecorder.swift", code: #"public static let folderName = "codex-limit-screens""#,
      topic: "data-locations", help: "`~/Library/Application Support/corc-the-cyborg/codex-limit-screens/`"),
    Fact(
      source: orchestration + "CodexLimitRecorder.swift", code: "public static let retention: TimeInterval = 30 * 24 * 60 * 60",
      topic: "data-locations", help: "Corc deletes each file after 30 days"),
    Fact(
      source: orchestration + "CodexLimitRecorder.swift", code: "public static let maxFiles = 40",
      topic: "data-locations", help: "keeps at most 40"),
    Fact(
      source: orchestration + "LimitWatchPane.swift", code: "if let owed = owedFailureLook, isCodex {",
      topic: "data-locations", help: "Corc saves it whether or not Codex typing is on"),
    Fact(
      source: orchestration + "LimitWatchPane.swift", code: "static let otherRecordingGap: TimeInterval = 60 * 60",
      topic: "data-locations", help: "saves at most once an hour"),
    // #86 I8: the saved limit waits, where and how long, as Help says them.
    Fact(
      source: orchestration + "LimitWatchWaitStore.swift", code: #"public static let fileName = "limit-waits.json""#,
      topic: "data-locations", help: "`~/Library/Application Support/corc-the-cyborg/limit-waits.json`"),
    Fact(
      source: orchestration + "LimitWatchWaits.swift", code: "public static let keptPastReset: TimeInterval = 24 * 60 * 60",
      topic: "data-locations", help: "a day after its reset"),
    Fact(
      source: orchestration + "LimitWatchWaits.swift", code: "public func closing(_ conversation: LimitWatchConversation, live: [AgentSessionRecord], at now: Date)",
      topic: "data-locations", help: "when you close its pane"),
    // CX2, the lane's D1: with Codex automation off, a launch writes nothing and passes no `-p`.
    Fact(
      source: orchestration + "CodexMessageToolsProfileStore.swift", code: "guard parts.mcpServer, let codexHome else { return prepared }",
      topic: "settings", help: "With Codex typing off, Corc writes nothing there."),
    // CX2, A8: never over a file that is there.
    Fact(
      source: orchestration + "CodexMessageToolsProfileStore.swift", code: "guard renamex_np(temporary, path, UInt32(RENAME_EXCL)) == 0 else {",
      topic: "settings", help: "never over a file that is already there."),
    // CX2, owner ruling G2: Codex saves its choices in the file; Remove refuses while they are there, and shows them.
    Fact(
      source: orchestration + "CodexMessageToolsProfileStore.swift",
      code: "case .ours(let lines) where !lines.isEmpty: return .refused(userLines: lines)", topic: "settings", help: "It won't delete a file that holds lines Corc did not write. It shows them"),
    Fact(
      source: orchestration + "CodexMessageToolsProfileText.swift", code: #"public static let removeButton = "Remove Corc's Codex File""#,
      topic: "settings", help: "**Remove Corc's Codex File** deletes it."),
    Fact(
      source: orchestration + "CodexMessageToolsProfileText.swift", code: #"public static let addButton = "Add the File Again""#,
      topic: "settings", help: "**Add the File Again** brings the file back."),
    Fact(
      source: orchestration + "CodexMessageToolsProfileText.swift",
      code: #""In Codex sessions that use this file, Codex saves your /model and notice choices and the folders you trust in it, ""#,
      topic: "settings",
      help: "Codex saves your `/model` and notice choices and the folders you trust in this file, not in your `config.toml`."),
    // CX2, D4: after a delete, never written again; the tools stay, and the recap and the title fail.
    Fact(
      source: orchestration + "CodexMessageToolsProfileText.swift",
      code: #""Codex sessions still get Corc's message tools, but /recap and conversation titles fail in them.""#,
      topic: "settings", help: "Codex sessions still get the message tools, but `/recap` and conversation titles fail in them."),
    // review-cx2 item 5: the words name what each cause offers. A write failure and a removed file get the button; a file
    // that isn't Corc's doesn't.
    Fact(
      source: orchestration + "CodexMessageToolsProfileText.swift", code: "case .removedByUser, .unwritable: showsAdd = mayAdd",
      topic: "troubleshooting",
      help: "If you removed it, or Corc can't write there, **Add the File Again** in Settings ▸ Automation tries again."),
    Fact(
      source: orchestration + "CodexMessageToolsProfileText.swift", code: "case .ours, .notOurs: showsAdd = false",
      topic: "troubleshooting", help: "If a different file has its name, move that file away first."),
    Fact(
      source: orchestration + "CodexMessageToolsProfileText.swift", code: "case .setAside(let path, let lines):",
      topic: "settings", help: "If Corc can't tell which file holds your lines, it keeps both and says where."),
    // CX2, D3: a trust answer under `-p` lands in Corc's file, and the reader takes that layer.
    Fact(
      source: orchestration + "CodexProjectTrust.swift",
      code: "let profile = usesProfile ? [CodexMessageToolsProfile.path(codexHome: codexHome)] : []",
      topic: "troubleshooting", help: "A session that uses Corc's file also reads that file, and Codex saves a folder you trust there."),
    Fact(
      source: orchestration + "CodexThreadUnloadDelay.swift",
      code: "[config(codexHome: codexHome), CodexMessageToolsProfile.path(codexHome: codexHome)]", topic: "agent-messages",
      help: "Corc's `corc-message-tools.config.toml` beside it"),
    // review-pol2 LOW-3 (lane-cx4): a thread switch is followed; a resumed older thread waits for the old file.
    Fact(
      source: orchestration + "CodexRolloutFinder.swift",
      code: "let newer = topLevel.filter { other in other.createdAt.map { $0 > created } ?? false }",
      topic: "agent-messages",
      help: "After `/resume` of an older conversation, Corc waits until Codex closes the one you left"),
    // review-cx4 (cx6 delta, lane-flag1): Codex may close a rollout before a look sees it when the account's
    // config sets thread_unload_delay_secs under the 12 s look gap (3 looks 4 s apart), or can't be read.
    Fact(
      source: orchestration + "CodexRolloutFinder.swift",
      code: "let isShort = seconds.map { TimeInterval($0) <= Self.maximumLookGap } ?? true", topic: "agent-messages",
      help: "sets `thread_unload_delay_secs` to 12 or less, or Corc can't read one of them, Codex may close a log "
        + "before Corc sees it."),
    Fact(
      source: orchestration + "CodexRolloutFinder.swift",
      code: "public static let switchInterval: TimeInterval = 4", topic: "agent-messages",
      help: "sets `thread_unload_delay_secs` to 12 or less,"),
    Fact(
      source: orchestration + "CodexRolloutFinder.swift",
      code: "static let maximumLookGap: TimeInterval = 3 * switchInterval", topic: "agent-messages",
      help: "sets `thread_unload_delay_secs` to 12 or less,"),
    Fact(
      source: orchestration + "CodexThreadUnloadDelay.swift",
      code: #"static let systemConfig = "/etc/codex/config.toml""#, topic: "agent-messages",
      help: "If your Codex `config.toml`, Corc's `corc-message-tools.config.toml` beside it, the Mac's `/etc/codex/config.toml` or"),
    // review-cx7 OOS-1: Codex's legacy managed config, its top layer, counts too.
    Fact(
      source: orchestration + "CodexThreadUnloadDelay.swift",
      code: #"static let managedConfig = "/etc/codex/managed_config.toml""#, topic: "agent-messages",
      help: "the Mac's `/etc/codex/config.toml` or `/etc/codex/managed_config.toml`, or a `.codex/config.toml`"),
    // lane-cx7: the project layers of the folder the CLI runs in, up to its project root (a linked
    // worktree's own top), count too.
    Fact(
      source: orchestration + "CodexRolloutFinder.swift", code: "let project = CodexThreadUnloadDelay.projectSeconds(",
      topic: "agent-messages", help: "or a `.codex/config.toml` in the session's folder or a folder above it,"),
    Fact(
      source: orchestration + "CodexThreadUnloadDelay.swift",
      code: "if let root = folders.firstIndex(where: holdsMarker) { return Array(folders[...root]) }",
      topic: "agent-messages",
      help: "up to the top of its git repository (for an Own copy, the copy's top folder), sets"),
    // review-flag1 SHOULD-2: with the record unknown, the open logs are still read; only "found" stands.
    Fact(
      source: orchestration + "Messaging/SpoolPromptSearch.swift", code: "case .mayCloseUnseen: ([], rolloutsCloseUnseen)",
      topic: "agent-messages",
      help: "Retry then still finds the message in the logs Codex has open, but if it isn't there, nothing changes."),
    // lane-cl2's question, review-flag1 OOS-1: a Claude turn started without the owner's proven prompt ends
    // a limit wait only at its clean end (lane-cl3c: its start is held until its proof comes, or never does).
    Fact(
      source: limitWatch, code: "guard isCodex || isOwnerPrompt else { return holdStart(signal) }", topic: "usage-limits",
      help: "A turn Claude starts without you at the limit, such as for a finished background task or a scheduled "
        + "prompt, ends the wait only when it ends cleanly. If it fails on the limit, the same wait goes on."),
    Fact(
      source: limitWatch, code: "case .automaticPrompt, .automaticPromptRecorded:", topic: "usage-limits",
      help: "such as for a finished background task"),
    // review-cx4 LOW-3 (lane-cx5): a choice it can't make leaves the pane where it was, and the Enter holds.
    Fact(
      source: orchestration + "CodexRolloutFinder.swift", code: "return last.count == 1 ? last[0].path : followed",
      topic: "agent-messages",
      help: "If Corc can't tell which conversation Codex writes now, such as after `/resume` of a conversation "
        + "that another Codex has open, messages keep waiting."),
    // Rotation's guards and the built handoff (F3).
    Fact(
      source: trigger, code: "automaticPerHour: Int = 3,", topic: "context-and-rotation",
      help: "At most 3 automatic tries to rotate per agent per hour, counting tries that went back."),
    Fact(
      source: trigger, code: "failuresBeforePause: Int = 2", topic: "context-and-rotation",
      help: "After 2 failed rotations in a row, automatic rotation pauses"),
    Fact(
      source: builder, code: "static let recentPromptCount = 10\n  static let replyCount = 3",
      topic: "context-and-rotation", help: "the first prompt, the last 10 prompts, the last 3 replies"),
    Fact(
      source: builder, code: "public static let capBytes = 24 * 1024", topic: "context-and-rotation",
      help: "It is at most 24 KB"),
    // Chase, 2026-11-05: 30 quiet minutes let go of "can't tell", and nothing else.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexSubAgentLife.swift",
      code: "public static let quietSeconds: TimeInterval = 30 * 60",
      topic: "context-and-rotation", help: "After 30 minutes with no activity from the session or its sub-agents, Corc treats that sub-agent as ended"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexSubAgentLife.swift",
      code: #"public static let wentOn = "Corc went on: this session was quiet for 30 minutes and Corc couldn't tell whether its sub-agent had ended.""#,
      topic: "agent-messages", help: #"its row says "Corc went on: this session was quiet for 30 minutes and Corc couldn't tell whether its sub-agent had ended.""#),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputStateMachine.swift",
      code: "guard provider == .codex, codexSubAgents == .cantTell, phase != .exited else { return false }",
      topic: "context-and-rotation", help: "A sub-agent known to run never passes this way, and an approval that shows in the pane still holds."),
    // Chase, 2026-11-05: sleep is not quiet.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexSubAgentLife.swift",
      code: "public static let sleepGap: TimeInterval = 60",
      topic: "agent-messages", help: "So does the Mac waking from sleep: time asleep isn't quiet."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexSubAgentLife.swift",
      code: "Date().timeIntervalSince1970 - TimeInterval(clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) / 1_000_000_000",
      topic: "context-and-rotation", help: "So does the Mac waking from sleep: time asleep isn't quiet."),
    // Chase, 2026-11-05: the 90 % mark on its own stops a background process. Nothing else that's forced does, and git holds.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationTriggerPolicy.swift",
      code: "plan.initiator == .automatic && plan.reason != .contextFull && isPastTheMark(observation)",
      topic: "context-and-rotation", help: "On **Automatic**, a background process no longer holds it either: Corc stops the process and rotates."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationTriggerPolicy.swift",
      code: "case .near(let target): return (plan(.usageNear, .agentWritten, target), isPastTheMark(observation))",
      topic: "context-and-rotation", help: "The same goes for a move for a usage limit, or near one, while the context is at or past that mark."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationObservation.swift",
      code: "kind == .process && pid != nil && !isGit",
      topic: "context-and-rotation", help: "Git still holds there: its index lock, and a running `git`."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationObservation.swift",
      code: #"kind == .gitIndexLock || name == "git" || name.hasPrefix("git-")"#,
      topic: "context-and-rotation", help: "Git still holds there: its index lock, and a running `git`."),
    // review-holds finding 5b: a passed process can start git after the last look. One more look for git, as late as a rollback can come.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "static let gitWaitLimit: TimeInterval = 10",
      topic: "context-and-rotation",
      help: "Right before the switch, Corc looks for `git` once more: one that runs gets up to 10 seconds to finish, or the rotation goes back to its banner."),
    // Chase, 2026-11-05: the morning note lasts until morning, and a process stays past the mark only by the opt-out.
    Fact(
      source: "Packages/OrchestrationCore/Sources/OrchestrationCore/Rotation/RotationBanners.swift",
      code: #"static let dismissDone = AutomationBannerButton("Dismiss", action: .dismiss)"#,
      topic: "context-and-rotation", help: #"| "Rotated at 90%. Corc stopped npm." | **Dismiss** |"#),
    Fact(
      source: "Packages/OrchestrationCore/Sources/OrchestrationCore/Rotation/RotationBanners.swift",
      code: "buttons: status.isNoteKept ? [dismissDone] : handoff,",
      topic: "context-and-rotation", help: "**Show Handoff** is in the pane's ⋯ menu too."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: "stoppedNote != nil || launchNote?.contains(CodexSubAgentDoubt.wentOn) == true",
      topic: "context-and-rotation",
      help: #"A "Rotated" banner that says what Corc stopped, or that Corc went on after 30 quiet minutes, stays until you click **Dismiss**"#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationTriggerPolicy.swift",
      code: "if settings.mode == .off || input.observation.isOptedOut { return .rotationOff }",
      topic: "context-and-rotation", help: "To keep a process running past the mark, choose **Don't Rotate This Session** for that session."),
    // review-holds finding 9: Settings says the mark stops a background process too, in the table and in the Automatic footer.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationTriggerPolicy.swift",
      code: "plan.initiator == .automatic && plan.reason != .contextFull && isPastTheMark(observation)",
      topic: "settings", help: "When **Not Now** stops holding. On **Automatic**, Corc also stops a background process there."),
    Fact(
      source: automationTab, code: #"+ " At Rotate anyway at, Corc stops a background process that still runs.""#,
      topic: "settings", help: "On **Automatic**, Corc also stops a background process there."),
    // review-holds finding 2: the kickoff's look, only on a run that named a process, names what it still finds.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if (isMarkInForce && run?.stoppedProcesses.isEmpty == false) || hasPassedTheAgentsWork {",
      topic: "context-and-rotation",
      help: "If the banner would name one, the fresh session's first prompt names those that still run as it starts, whatever its handoff says."),
    // lane-mark15 item 3b (headed-mark6 R7b): what Rotate Anyway passed of the agent's work is named the same way, when retire ends it.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "marked + found.filter { episode.passes($0) && !marked.contains($0) }",
      topic: "context-and-rotation",
      help: "So does a background process of the agent's that you passed with **Rotate Anyway**: the first prompt and the pane name it once the old session ends it."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "return RotationTemplates.processNames(marked(run?.stoppedProcesses ?? [], passedWorkIn: found).filter(found.contains))",
      topic: "context-and-rotation", help: "Neither one names a process that started later."),
    // headed-89 U8: the kickoff keeps the fresh session's check inside this project, by its folder.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Handoff/RotationTemplates.swift",
      code: #"return "\n\n\(opening), check only for this project's own processes\(place), and leave every other process alone.""#,
      topic: "context-and-rotation",
      help: "It tells the session to check only this project's own processes, in its folder, before it starts one again, and to leave every other process alone."),
    // Since CX8 a Codex session rotates with Type into Codex sessions on: the Automatic footer says so, on every mode, as Settings Help does.
    Fact(
      source: automationTab, code: #"+ " Codex sessions rotate only with Type into Codex sessions on.""#,
      topic: "settings", help: "When on, Corc types messages and handoffs into Codex sessions"),
    // headed-89 U4: Corc can't see a Codex box it can't read, so it doesn't say the owner is typing there.
    Fact(
      source: "Packages/OrchestrationCore/Sources/OrchestrationCore/Messaging/MessageRecipient.swift",
      code: "case .codexScreenUnclear, .codexSubAgentShown: true",
      topic: "agent-messages",
      help: "If Corc can't see a Codex session's input box, because it shows a sub-agent's conversation or Corc can't tell which conversation shows, the message names that reason instead;"),
    // headed-89 U6: one job, not the Bash tool's wrapper shell, in words and counts only.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationObservation.swift",
      code: "return operations.filter { $0.parent == pid }.count != 1",
      topic: "context-and-rotation",
      help: #"A command that Claude's Bash tool runs in your shell counts as one process, by its own name: "Waiting for 1 background process: sleep.", not "zsh, sleep"."#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "if case .backgroundProcesses(let banner)? = waiting?.wait { named = banner } else { named = [] }",
      topic: "context-and-rotation", help: "**Rotate Anyway** still stops the shell with it."),
    // headed-89 U6: the mark stopped the owner's own Stop hook. It stops only what ran when its run began, and waits for what started later.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: #"run?.stoppedProcesses = observation.protectedOperations.filter(\.isStoppedAtTheMark)"#,
      topic: "context-and-rotation", help: "It stops only what ran before Corc asked the session for its handoff, and what those processes start."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "static let lateWaitLimit: TimeInterval = 60",
      topic: "context-and-rotation",
      help: "A process that starts after that is never stopped: the rotation waits up to a minute for it to end."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "guard isMarkInForce, held.allSatisfy(\\.isStoppedAtTheMark), environment.clock.now() < lateWaitDeadline() else {",
      topic: "context-and-rotation",
      help: "If it still runs then, the rotation goes back to its banner, and the next rotation at the mark stops it."),
    // headed-89 U6, lane-mark6 item 1: what the CLI starts outside the agent's turns is its own, no background process at all. The mark bullet and the helpers bullet both say so.
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "case .unseen, .hookShell, .cliOwn: continue",
      topic: "context-and-rotation", help: "the next rotation at the mark stops it. The mark never stops a hook or another part of your CLI."),
    // lane-mark8 item 2: the classification, in order.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "if callers.contains(where: { caller in near.allSatisfy { $0.agent == caller && $0.isAgentsEnd } }) { return .toolCall }",
      topic: "context-and-rotation",
      help: "One that starts while a tool call of the agent runs is the agent's work: the session's own call, a sub-agent's or a teammate's."),
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "case .hook: return .cliOwn(.hook)",
      topic: "context-and-rotation",
      help: "One that starts within a quarter of a second of one of Corc's own hooks is a hook of your CLI, like a Stop hook or a notification (within a second, when an older Corc helper ran that hook). A hook that starts while another agent's tool call runs is still a hook."),
    // lane-mark10 item 1 (headed-mark2 M7): a stamp with its helper's birth reaches a quarter second; an older helper's line keeps a second.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "public static let claudeHookReach = HookReach(before: 1, after: 1, bornBefore: 0.25, bornAfter: 0.25)",
      topic: "context-and-rotation",
      help: "within a quarter of a second of one of Corc's own hooks is a hook of your CLI, like a Stop hook or a notification (within a second, when an older Corc helper ran that hook)."),
    // lane-mark9 item 3 (review-mark3 F2): only the agent's own end ranks below its own call.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "case .notification, .userPromptSubmit, .sessionStart, .sessionEnd, .preCompact, .postCompact: false",
      topic: "context-and-rotation",
      help: "So is a notification or prompt hook that starts while the agent's own tool call runs, like one while it waits for your permission."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "public static let codexHookReach = HookReach(before: 0.5, after: 2)",
      topic: "context-and-rotation", help: "On Codex, one that starts from half a second before a turn ends to 2 seconds after it is its `notify` hook."),
    // lane-mark9 item 1 (review-mark3 F1): a turn is the agent's to its end; only between turns is the CLI's own.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "return lag > 0 ? birth < end.addingTimeInterval(-lag) : birth <= end",
      topic: "context-and-rotation", help: "Any other one that starts while the agent runs a turn is the agent's work, up to the turn's last moment."),
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "case .betweenTurns: return .cliOwn(.betweenTurns)",
      topic: "context-and-rotation",
      help: "One that starts between the agent's turns counts as your CLI's own, like a server that your CLI starts again while the agent waits."),
    // lane-mark7 item 2: born inside one of the agent's own tool calls is its work, in the turn's last moments too.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "return window.toolCalls.contains { birth >= $0.start && birth <= $0.end }",
      topic: "context-and-rotation",
      help: "One that starts while one of the agent's own tool calls runs is still the agent's work, like a server it starts in the background just before it replies."),
    // lane-mark9 item 1: a call with no end record runs to its turn's end.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "if let since = runningSince { calls = Array((calls + [ToolCall(start: since, end: end.addingTimeInterval(-Self.toolCallEndMargin))]).suffix(Self.toolCallLimit)) }",
      topic: "context-and-rotation", help: "A tool call that never finished, like one that you or a hook said no to, counts until the turn ends."),
    // lane-mark8 item 2 step 8: no record, the agent's work, as on main.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "public static let none = AgentTurnWindows([], provider: nil, isRecorded: false)",
      topic: "context-and-rotation", help: "One that Corc has no record of is the agent's work, like one from a turn that you stopped with Esc."),
    // lane-mark8 item 2 step 3: a launch-time member in any group.
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "if launchTime.contains(child, of: root) { return .longLived(isFromLaunch: true) }",
      topic: "context-and-rotation", help: "The same goes for anything else that ran before your first prompt."),
    // lane-mark9 item 2 (review-mark3 F3): what the CLI started between turns is held as a hook is; only Rotate Anyway ends it.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "throw RotationStop(reason: .cliHelpersStillRunning(found))",
      topic: "context-and-rotation",
      help: "One that never ends, like a server, holds until you click **Rotate Anyway**, also at the mark."),
    // lane-mark4 item 3: a server from launch is one process again.
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "if !(isFromLaunch && launchTime.contains(entry, of: rootEntry)) { found.append(operation(entry)) }",
      topic: "context-and-rotation",
      help: "An MCP or plugin server that your CLI started at launch is that one process only: what it starts later, like a build or a browser for one of its tools, holds like any other process."),
    // lane-mark4 item 1, lane-mark6 item 1, lane-mark9 item 4: Corc ends no hook by its own choice. Each one gets 5 minutes from its own first sighting, all of them 15 minutes in all,
    // then the run goes back to a banner that names it as the CLI's.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "static let helperWaitLimit: TimeInterval = 5 * 60",
      topic: "context-and-rotation",
      help: "After the agent writes its handoff, the rotation waits up to 5 minutes for each one that still runs, from when it first sees that one, before the fresh session starts."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "try await settleBeforeLaunch()",
      topic: "context-and-rotation", help: "You can type in the session all the while: your key stops the rotation, as always."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if isCLIOwnWaitOver(found, now: environment.clock.now())",
      topic: "context-and-rotation", help: "Right before the switch it waits again for one that started since."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "static let cliOwnRunWaitLimit: TimeInterval = 15 * 60",
      topic: "context-and-rotation", help: "All of a rotation's waits for them stop at 15 minutes."),
    // lane-mark7 item 3: the two waits for the CLI's own say what they wait for.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: "case .handoffRequest: return \"Waiting for your CLI to finish \\(names). Corc asks for a handoff after.\"",
      topic: "context-and-rotation", help: "| \"Waiting for your CLI to finish node. Corc asks for a handoff after.\" | **Cancel** |"),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: "case .launch: return \"Waiting for your CLI to finish \\(names) before the fresh session starts.\"",
      topic: "context-and-rotation", help: "| \"Waiting for your CLI to finish node before the fresh session starts.\" | **Cancel** |"),
    // lane-mark6 item 7: never into Claude's Stop phase, the handoff request and Continue alike.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "try await settleStopPhase(of: predecessor)",
      topic: "context-and-rotation",
      help: "Corc types nothing into a session while what your CLI started at the end of the agent's last turn still runs, like a Stop hook: Claude would hold it until the hook ends."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "guard !holdsContinue(after: found) else { return }",
      topic: "context-and-rotation", help: "So the handoff request waits for it too, and so does **Continue** in the fresh session."),
    // lane-mark8 item 5: Continue waits as long as a hook runs, and after 5 minutes the banner says why.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "static let continueHoldWordsAfter: TimeInterval = 5 * 60",
      topic: "context-and-rotation", help: "**Continue** waits as long as such a hook runs. After 5 minutes, the fresh session's banner says why"),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: "return \"Your CLI is still running \\(RotationWait.cliHelperNames(continueHeldBy)). Corc sends Continue once \\(RotationWait.isOneProcess(continueHeldBy) ? \"it ends\" : \"they end\").\"",
      topic: "context-and-rotation", help: "\"Your CLI is still running node. Corc sends Continue once it ends.\""),
    // lane-mark4 item 4 (review-holds round 4, R4c): an owner's click at the mark retries 3 times in a row at most.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationEpisode.swift",
      code: "static let markRollbacksBeforeHold = 3",
      topic: "context-and-rotation",
      help: "At **Rotate anyway at**, your own **Rotate Now** goes on past that pause, as the mark does, but after 3 times in a row it waits for **Try Again** too."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "throw RotationStop(reason: .cliHelpersStillRunning(found))",
      topic: "context-and-rotation",
      help: "If a hook still runs then, the rotation goes back to its banner, which names it as your CLI's: \"Your CLI is still running node. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.\""),
    // lane-mark6 item 3: true for a hook, a status-line run, a server or a notify program, and it says what Rotate Anyway does, as the process banner does (PF13).
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: "\"Your CLI is still running ",
      topic: "context-and-rotation", help: "\"Your CLI is still running node. Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.\""),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: "return lead + \" Rotate Anyway goes on now and ends ",
      topic: "context-and-rotation", help: "Corc rotates once it ends. Rotate Anyway goes on now and ends it with this session.\""),
    // lane-mark16 items 1-3 (review-mark6 R9 F1-F4): a CLI held for git is left running, nothing of it signalled, and ends within a second of git's end, past 15 minutes too.
    Fact(
      source: "Packages/CommandOSShell/Sources/CommandOSShell/BoundedProcess/TrackedProcessTree.swift",
      code: "private func holdTheRoot() -> EndReport {",
      topic: "context-and-rotation", help: "If git still runs then, Corc leaves the old session running and stops nothing of it while git runs."),
    Fact(
      source: "Packages/OrchestrationCore/Sources/OrchestrationCore/AgentPaneProcesses.swift",
      code: "public static let defaultPoll: TimeInterval = TrackedProcessTree.rootGitPoll",
      topic: "context-and-rotation", help: "It ends the old session within a second of git's end, however long git takes."),
    // lane-mark16 (headed-mark7 R4): a hook Corc ended for the click is named in the done note, as what retire ended is.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "let stopped = retired + hooksEndedForTheClick.filter",
      topic: "context-and-rotation",
      help: "After the switch, the banner names a hook that Corc ended this way, as it names what the old session's end stopped: \"Rotated. Corc stopped Python.\""),
    // lane-mark16 item 5 (review-mark6 R9 F5): each name once, with how many processes it stands for, and "it" or "they" by the processes.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: "counts[name, default: 0] > 1 ? \"\\(name) (\\(counts[name, default: 0]))\" : name",
      topic: "context-and-rotation",
      help: "When one name stands for more than one process, the banner says how many, like \"Your CLI is still running Python (2). Corc rotates once they end.\""),
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "return found == .work && !isGitHelper(orphan.process.pid) ? orphanOperation(orphan, name: name) : nil",
      topic: "context-and-rotation",
      help: "One that has left your CLI's tree from the agent's work, like a dev server whose wrapper ended, still counts as the agent's work."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "if case .cliHelpersRunning(let helpers)? = waiting?.wait {",
      topic: "context-and-rotation", help: "**Rotate Anyway** ends it with the old session."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationEpisode.swift",
      code: "case .cliHelpersStillRunning(let helpers): .cliHelpersKeepRunning(helpers)",
      topic: "context-and-rotation", help: "After 2 times in a row the rotation waits for **Try Again**."),
    // lane-mark3 item 8: Corc never stops git, so the CLI's own git holds as git always did.
    Fact(
      source: "App/Sources/Orchestration/Rotation/RotationService.swift",
      code: "+ ProtectedOperationScan.ownGit(in: tree, root: target.root, turns: turns, launchTime: target.launchTime, verdicts: verdicts)",
      topic: "context-and-rotation", help: "Git is the one exception: Corc never stops git, and **Rotate Anyway** never passes it."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if isCLIOwnWaitOver(found, now: environment.clock.now()) { throw RotationStop(reason: .cliHelpersStillRunning(found)) }",
      topic: "context-and-rotation",
      help: "Your CLI's own `git` is waited for as the hook it runs under is, and the banner names it with the rest."),
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "if isCodeModeHost(child, of: root) || isOwnSleepInhibitor(child, of: root) { return .longLived(isFromLaunch: false) }",
      topic: "context-and-rotation", help: "No rotation waits for `caffeinate`, or for what your CLI started at launch, before your first prompt."),
    // review-holds finding 3: the settings as they are now, at each look of a mark run.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "return latest.settings.mode == .automatic && !latest.isOptedOut",
      topic: "context-and-rotation",
      help: "If you choose **Off**, **Ask first** or **Don't Rotate This Session** while such a rotation runs, the process holds again, and the rotation goes back to its banner."),
    // Chase, 2026-11-05: a click mustn't be worse than no click. A move to another account isn't the mark's run.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationTriggerPolicy.swift",
      code: "guard plan.initiator == .owner, plan.target.map({ $0.account == input.activeAccount }) ?? true else { return false }",
      topic: "context-and-rotation", help: "Nor does **Don't Rotate This Session**, or a move to another account that you ask for."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationTriggerPolicy.swift",
      code: "return automaticHold(plan: plan, isForced: isForced, input: input) == nil",
      topic: "context-and-rotation", help: "Your own **Rotate Now** that waits for a background process does the same there, so a click never leaves a rotation waiting that would go without it."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Handoff/RotationTemplates.swift",
      code: #"percent.map { "Rotated at \($0)%." } ?? "Rotated.""#,
      topic: "context-and-rotation", help: #""Rotated at 90%. Corc stopped npm.""#),
    // lane-mark14 (headed-mark5 R3): a hook of your CLI that Rotate Anyway passed, and that retire ended, is named too, with no percent below the mark.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "let passed = run.passedHelpersAtLastLook.filter { episode.passes($0) && !marked.contains($0) }",
      topic: "context-and-rotation", help: #"| "Rotated. Corc stopped Python." | **Dismiss** |"#),
    // lane-mark10 item 3 (headed-mark2 M4, headed-mark): a busy pane never hides a hold's banner.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/SafePointRule.swift",
      code: "if case .busy = observation.input, !holding.isEmpty { return .backgroundProcesses(holding) }",
      topic: "context-and-rotation",
      help: "While a background process holds the rotation, its banner stays, with **Rotate Anyway**, also while the session prints or the agent works."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationTriggerPolicy.swift",
      code: "let wait = helpers.isEmpty || !(ruleBesidesOwnGit == nil || SafePointRule.isBusyInput(ruleBesidesOwnGit)) ? rule : .cliHelpersRunning(helpers)",
      topic: "context-and-rotation", help: "So does the banner of your CLI's own process that a rotation went back for."),
    // lane-mark10 item 8 (headed-mark2 M1): the Stop-phase words on the Rotate Now path too.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "return running.isEmpty ? nil : RotationRunWait(step: .handoffRequest, processes: running)",
      topic: "context-and-rotation",
      help: "While what your CLI started at the end of the agent's last turn still runs, like a Stop hook, and the session prints, the banner says \"Waiting for your CLI to finish node. Corc asks for a handoff after.\", as a rotation that has begun does."),
    // lane-mark10 item 4 (headed-mark2 M7): Continue's hold is timed while the fresh session prints.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "else if pendingContinue == observation.agent, !observation.cliHelpers.isEmpty || !continueHold.isEmpty { await timeContinueHold() }",
      topic: "context-and-rotation", help: "**Continue** waits as long as such a hook runs. After 5 minutes, the fresh session's banner says why"),
    // lane-mark12 item 8 (headed-mark3 N2): after the Stop phase ends, the request waits for the pane's quiet in the same run.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if hasWaitedOutStopPhase { written = try await writtenOncePaneIsQuiet(written, request, to: predecessor, lease: lease) }",
      topic: "context-and-rotation",
      help: "Your CLI prints as such a hook ends, so the request then also waits until the session stops printing, for up to 5 seconds."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "static let stopPhaseQuietLimit: TimeInterval = 5",
      topic: "context-and-rotation", help: "until the session stops printing, for up to 5 seconds"),
    // lane-mark12 item 9 (headed-mark3 N3): Rotate Anyway ends a hook that holds the CLI in its Stop phase at the click, and the next run takes the handoff already written.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "let ending = hooksToEnd.filter { hook in observation.stopPhase.contains { $0.identity == hook.identity && $0.isTurnEndHook } }",
      topic: "context-and-rotation",
      help: "When that hook keeps your CLI busy at its turn's end, like a Stop hook, **Rotate Anyway** ends it at once"),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if let kept = try await keptHandoffStillCurrent(for: current.predecessor) {",
      topic: "context-and-rotation",
      help: "and the rotation goes on with the handoff the agent already wrote, unless the session did something since."),
    // lane-mark12 item 6 (review-mark3 R5-5): a still-open tool call's own foreground work is no background process while that call runs.
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "case .work where turns.isInsideARunningToolCall(birth(of: child)): continue",
      topic: "context-and-rotation",
      help: "While the tool call that started it still runs, like a test run the agent waits for, it is no background process: no banner names it until that call ends."),
    // lane-mark10 item 6, lane-mark12 item 2 (headed-mark2: the nested claude's hook got SIGTERM at retire): retire spares an orphan of the CLI's own trees, and no look lists it.
    Fact(
      source: "App/Sources/Orchestration/Rotation/RotationPaneSeamsAdapter.swift",
      code: "let report = await launcher.retire(agent, sparing: spared)",
      topic: "context-and-rotation",
      help: "That goes for one that has left your CLI's tree too, like a hook that a nested `claude` ran after its own parent hook ended."),
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "orphanClass(orphan, root: root, turns: turns, startupGrace: startupGrace, launchTime: launchTime, hookReach: hookReach, verdicts: verdicts) == .cliOwn",
      topic: "context-and-rotation",
      help: "No rotation waits for it or names it, and Corc never ends it: it keeps running after the switch, as your CLI itself never waits for it."),
    // lane-mark10 item 8 (headed-mark2: "Rotated at 15%." at an 18 % reading): the note says the reading, not the mark.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "run?.markPercent = Self.percent(observation.liveFraction ?? observation.settings.hardCeiling)",
      topic: "context-and-rotation", help: "with the context's reading when the rotation began"),
    // CX8: Plan mode can't carry, so nothing starts the work; the note is for a value the session changed.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: #"static let planModeNotCarried = "Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do.""#,
      topic: "context-and-rotation", help: #""Plan mode didn't carry over, so Corc didn't start the work. Set it again with /plan, or tell this session what to do.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if status == .working, !current.leavesPlanModeBehind, run?.isCancelled != true { holdContinue(for: successor.agent) } else { dropContinue() }",
      topic: "context-and-rotation", help: #"Corc doesn't type "Continue" there"#),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputStateMachine.swift",
      code: "if context.isPlanModeWait, kind != .deliverNow, kind != .handoffRequest { holds.append(.planModeNotCarried) }",
      topic: "context-and-rotation", help: "Messages from other agents wait there too, until you type. **Deliver Now** sends one anyway."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputStateMachine.swift",
      code: "if context.isPlanModeWait, kind != .deliverNow, kind != .handoffRequest { holds.append(.planModeNotCarried) }",
      topic: "agent-messages", help: "The message waits until you type in that session. **Deliver Now** sends it anyway;"),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "public func waitAfterPlanMode(in agent: AgentRef, note: String? = nil) async {",
      topic: "context-and-rotation", help: "If you relaunch that session, it keeps waiting too, because it resumes in default mode."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "var isPlanMode = waitingAfterPlanMode != nil",
      topic: "context-and-rotation", help: "If that session rotates again before you type, the next fresh session waits the same way."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: #"static let codexProfileNotCarried = "Your named permission profile didn't carry over: the fresh session started with your default permissions.""#,
      topic: "context-and-rotation", help: #""Your named permission profile didn't carry over: the fresh session started with your default permissions.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if fallsToDefault, approval == CodexPermissions.noAsks {",
      topic: "context-and-rotation", help: "When it doesn't carry, the `never` approval setting doesn't either, and the banner says so too."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if fallsToDefault, approval == CodexPermissions.noAsks {",
      topic: "context-and-rotation", help: "A `never` approval setting doesn't carry over with it either."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "var fallsToDefault = permissions.sandboxMode == nil && predecessorAccount != target.account",
      topic: "context-and-rotation", help: "and for a move to another account with no sandbox setting Corc can pass."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexSessionSettings.swift",
      code: "let isNamedProfile = Self.isNamed(record.profile)",
      topic: "context-and-rotation", help: "A profile your Codex settings pick still applies to the fresh session, with its approvals: Corc passes no sandbox setting over it."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexSessionSettings.swift",
      code: "if record.approval != nil, record.approval != first.approval { left.append(.approval) }",
      topic: "context-and-rotation", help: "A setting you never changed in that session starts the fresh session the same way, so nothing is said of it."),
    // CX8: a Codex rotation's own words.
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: #"static let codexNotCarried = "Codex's thread name and any paused goal don't carry over.""#,
      topic: "context-and-rotation", help: #""Codex's thread name and any paused goal don't carry over.""#),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: #"static let goalCompactsItself = "Codex is working on a goal, so it compacts this session by itself instead of rotating.""#,
      topic: "context-and-rotation", help: #""Codex is working on a goal, so it compacts this session by itself instead of rotating.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #""Corc can't tell whether a sub-agent of this session ended — rotating would end it.""#,
      topic: "context-and-rotation", help: #""Corc can't tell whether a sub-agent of this session ended — rotating would end it.""#),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Codex/CodexRolloutRecordParser.swift",
      code: #"public var isContextFull: Bool { kind == "context_window_exceeded" }"#,
      topic: "context-and-rotation", help: #"a Codex turn fails because it "ran out of room in the model's context window""#),
    // Q119 (Chase, 2026-10-12): the fresh session keeps the model and the permission mode; the banner says what
    // does not carry over.
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: #"static let notCarried = "Claude's /rename name and scheduled tasks don't carry over.""#,
      topic: "context-and-rotation", help: "Claude's `/rename` name and its scheduled tasks (`/loop`) don't carry over. The pending rotation banners say so."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "RotationTarget(account: active.start.account, model: observation.carried.model ?? active.start.model)",
      topic: "context-and-rotation", help: "a `/model` change carries over"),
    // Chase, 2026-10-15: bypass permissions carries too, only to the same account (its bypass warning is accepted).
    Fact(
      source: orchestration + "AgentLaunchResolver.swift",
      code: #""default", "manual", "acceptEdits", "plan", "auto", "dontAsk", "bypassPermissions","#,
      topic: "context-and-rotation", help: "Bypass permissions carries over on the same account"),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: #""Bypass permissions didn't carry over to the other account: the fresh session started in your default permission mode.""#,
      topic: "context-and-rotation",
      help: #""Bypass permissions didn't carry over to the other account: the fresh session started in your default permission mode.""#),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Pane/AgentPaneSignals.swift",
      code: "session = session.noting(modelID: sample.modelID)", topic: "context-and-rotation",
      help: "The model comes from Claude's status line."),
    // review-rq MUST-1: the mode and model are read again when the fresh session launches.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "mode = newest.carried.permissionMode ?? mode", topic: "context-and-rotation",
      help: "read again when the fresh session starts"),
    // Q121 (Chase, 2026-10-12): a session that kept working after its handoff says so, in its own words.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #"public static let keptWorkingText = "This session kept working after its handoff.""#,
      topic: "context-and-rotation", help: #"The pane says "This session kept working after its handoff. Rotating when the agent pauses.""#),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: #"static let keptWorkingAtSafePoint = "\(RotationRollback.keptWorkingText) Rotating when the agent pauses.""#,
      topic: "context-and-rotation", help: #"| "This session kept working after its handoff. Rotating when the agent pauses." | **Cancel** |"#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #"case .keptWorkingAfterHandoff: "\(RotationRollback.keptWorkingText) Rotation is paused — click Try Again when it is done.""#,
      topic: "context-and-rotation",
      help: #""This session kept working after its handoff. Rotation is paused — click Try Again when it is done.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "case .value(.wentOnAfterItsReply): throw RotationStop(reason: .keptWorkingAfterHandoff)",
      topic: "context-and-rotation", help: "a teammate's report can start a turn — the rotation goes back and asks for a new handoff"),
    // Q115 (Chase, 2026-10-12): a full context always asks, on every setting; a request that finds it full too.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationTriggerPolicy.swift",
      code: "if settings.mode == .askFirst || plan.reason == .contextFull { return .askFirst }",
      topic: "context-and-rotation", help: "Corc always asks first, with every **Rotation** setting, **Automatic** too"),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "      throw RotationStop(reason: .contextFull)\n    }\n    let built = try await buildHandoff()",
      topic: "context-and-rotation", help: "A handoff request that finds the context full asks the same way"),
    // The settings' defaults (I1a). Rotation starts on Ask first (Chase's Q112, 2026-10-12).
    Fact(source: settings, code: "rotation: .ask,", topic: "settings", help: "| Rotation | Ask first |"),
    Fact(
      source: settings, code: "rotation: .ask,", topic: "context-and-rotation", help: "| Ask first (the default) |"),
    Fact(
      source: settings, code: "rotationPendingPercent: 70,", topic: "settings",
      help: "| Show rotation pending at | 70% |"),
    Fact(source: settings, code: "rotationForcePercent: 90,", topic: "settings", help: "| Rotate anyway at | 90% |"),
    Fact(
      source: settings, code: "rotationNoticeMinutes: 2,", topic: "settings",
      help: "| Notice before an automatic rotation | 2 min |"),
    Fact(
      source: settings, code: "rotationBudgetTurns: 40,", topic: "settings",
      help: "| With no context reading, rotate after | 40 turns |"),
    Fact(
      source: settings, code: "rotationBudgetWorkingMinutes: 120,", topic: "settings",
      help: "| or after Working time of | 2 h |"),
    // lane-anyver (Chase, 2026-10-23): every Claude version CommandOS can read is typed into; the live checks hold.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSupport.swift",
      code: "guard CLIVersion.normalized(version) != nil else { return .paused(.versionUnknown(provider)) }", topic: "settings",
      help: "Claude shows \"Every version\": Corc checks each pane as it works and holds a pane it can't read"),
    Fact(
      source: "Packages/SettingsCore/Sources/SettingsCore/AutomationSettingsText.swift",
      code: #"public static let everyVersion = "Every version""#, topic: "settings", help: "Claude shows \"Every version\""),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSupport.swift",
      code: "guard CLIVersion.normalized(version) != nil else { return .paused(.versionUnknown(provider)) }", topic: "context-and-rotation",
      help: "Corc types into every Claude version. It checks each pane as it works, and it holds a pane it can't read, with the reason."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSupport.swift",
      code: #""Automation paused: Corc can't tell which \(provider.displayName) version runs here.""#,
      topic: "context-and-rotation", help: "\"Automation paused: Corc can't tell which Claude version runs here.\""),
    // lane-anyver P5: a change a pane's own self-check found holds that pane, with its findings.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSupport.swift",
      code: #"changed in a way "\#n        + "Corc can't read."]"#, topic: "context-and-rotation",
      help: "\"Automation paused: Claude 2.1.311 changed in a way Corc can't read. Claude's Stop hook data has no background_tasks.\""),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSelfCheck.swift",
      code: #"next.note("Claude's \(hook.name) hook data has no \(field).")"#, topic: "context-and-rotation",
      help: "Claude's Stop hook data has no background_tasks."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Pane/AgentPaneSignals.swift",
      code: "return .paused(.contractChanged(provider, version: CLIVersion.normalized(reportedVersion), findings: findings))", topic: "troubleshooting",
      help: "Corc types nothing into that pane: no rotation, no messages."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSupport.swift",
      code: #"changed in a way "\#n        + "Corc can't read."]"#, topic: "troubleshooting",
      help: "## \"Automation paused: Claude … changed in a way Corc can't read\""),
    // review-anyver F1: a changed-contract pane rotates, moves and hands off by no route; Relaunch is the manual one.
    Fact(
      source: orchestration + "Rotation/RotationObservationMaker.swift",
      code: "if let paused = holds?.first(where: isWritesPaused) { return .busy(paused.text) }", topic: "context-and-rotation",
      help: "Rotate Now, Start Fresh Session, Rotate To and Hand Off Now are off there"),
    Fact(
      source: "App/Sources/Orchestration/Failover/FailoverService.swift",
      code: "if let reason = hub.liveAutomationUse(of: agent).reason { return reason }", topic: "context-and-rotation",
      help: "and so is the automatic handoff at a usage limit."),
    Fact(
      source: "App/Sources/Orchestration/Rotation/RotationService.swift",
      code: "let refusal = RotationAvailability.refusal(rotationAction, use: hub.liveAutomationUse(of: agent), facts: facts)",
      topic: "troubleshooting", help: "Rotation, Start Fresh Session and Hand Off are off there; Relaunch still starts the session over."),
    // review-anyver LOW-3: after the first turn end, the hover names what an exact reading still waits for.
    Fact(
      source: meter, code: #"return "Estimate: Corc is waiting for \(missing).""#, topic: "context-and-rotation",
      help: "\"Estimate: Corc is waiting for a status-line update with its token counts.\""),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSelfCheck.swift",
      code: #"case statusLineTokens = "a status-line update with its token counts""#, topic: "context-and-rotation",
      help: "waiting for a status-line update with its token counts."),
    // lane-anyver P4, CX6: a reading is exact once the pane's self-check saw what it rests on.
    Fact(
      source: meter, code: #"return "Estimate: Corc checks this session's signals at its first turn end.""#,
      topic: "context-and-rotation", help: "\"Estimate: Corc checks this session's signals at its first turn end.\""),
    Fact(
      source: meter, code: #"return "Estimate: this \(provider) version changed what Corc reads.""#,
      topic: "context-and-rotation", help: "\"Estimate: this Claude version changed what Corc reads.\""),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSelfCheck.swift",
      code: "case .claude: [.stop, .statusLine, .statusLineTokens]",
      topic: "context-and-rotation",
      help: "A reading is exact once Corc has checked that session's signals at its first turn end."),
    // lane-anyver P3: the region rule keys on the version the pane reported, among the proven layouts only.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSupport.swift",
      code: #"public static let provenLayoutVersions: Set<String> = ["2.1.302", "2.1.303", "2.1.308", "2.1.310"]"#,
      topic: "agent-messages",
      help: "On Claude 2.1.302, 2.1.303, 2.1.308 and 2.1.310, a Claude session at its prompt takes messages while its teammates"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Screen/ClaudeLeadRegion.swift",
      code: "guard signals.provider == .claude, SignalSupport.isProvenLayout(version),\n",
      topic: "agent-messages", help: "On a Claude version Corc hasn't checked yet, messages wait while those timers run."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Screen/ClaudeLeadRegion.swift",
      code: "let version = signals.reportedVersion", topic: "agent-messages",
      help: "So they do when **Use Claude's status line for the context meter** is off: Corc then can't see which Claude version runs."),
    // review-install S1: a session's teammates, sub-agents and scheduled tasks hold every rotation until Rotate Anyway.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #"still \(dependents.isPlural ? "run" : "runs") — rotating ends \(dependents.isPlural ? "them" : "it")."#,
      topic: "context-and-rotation", help: #""1 teammate still runs — rotating ends it.""#),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: "buttons: [rotateAnyway, notNow], showsBeforeLimit: isLimitMove))", topic: "context-and-rotation",
      help: #"| "2 teammates and 1 sub-agent still run — rotating ends them." | **Rotate Anyway**, **Not Now** |"#),
    // V1h delta 1: a turn the agent started on its own sends a rotation back to the safe point, no one's hold.
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: #"return banner("Rotating when the agent pauses.", detail(.awaitingPause, status), buttons: [cancel])"#,
      topic: "context-and-rotation",
      help: #"the pane says "Rotating when the agent pauses." again"#),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: "case .heldAtWrite, .turnStartedOnItsOwn, .backgroundTaskTurn, .keptWorkingAfterHandoff:\n      // Not the owner's act", topic: "context-and-rotation",
      help: #"the pane never says "Rotation held" for it or for a Codex goal's turn"#),
    // V1h delta 2: a body counts only whole, its size in its first frame line.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Markers/BodyFrame.swift",
      code: #"private static let sizeWords = " non-space characters)""#, topic: "agent-messages",
      help: "The first of those lines gives the pasted part's size."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Markers/PromptMarkers.swift",
      code: "let broken = Set(framed.map(\\.marker)).subtracting(whole)", topic: "agent-messages",
      help: "A pasted part that arrived cut short does not count."),
    // V1h delta 4: the pane's words when the user's Claude settings turn hooks off.
    Fact(
      source: orchestration + "ClaudeHooksCheck.swift",
      code: #""Claude's hooks are off for this folder (disableAllHooks), so Corc automation is off in this pane.""#,
      topic: "context-and-rotation",
      help: #""Claude's hooks are off for this folder (disableAllHooks), so Corc automation is off in this pane.""#),
    // V1h delta 5: the managed policy's sources.
    Fact(
      source: orchestration + "ClaudeManagedSettings.swift",
      code: #"public static let dropInFolder = folder + "/managed-settings.d""#, topic: "context-and-rotation",
      help: "Claude's `managed-settings.json` with its `managed-settings.d` files"),
    // review-cx3 delta S-b: the goal hold's words and its count.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #"case .goalKeepsWorking: "Codex keeps working on a goal, so rotation is paused. Click Try Again when the goal is done.""#,
      topic: "context-and-rotation",
      help: #""Codex keeps working on a goal, so rotation is paused. Click Try Again when the goal is done.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationEpisode.swift",
      code: "static let goalRollbacksBeforeHold = 2", topic: "context-and-rotation",
      help: "If it happens twice for the same rotation"),
    // lane-proc R1: work that starts in every handoff holds after the second rollback, in its own words.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #"), so rotation is paused. Click Try Again when they are done.""#,
      topic: "context-and-rotation",
      help: #"so rotation is paused. Click Try Again when they are done.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #""Background processes keep starting during the handoff (\(ProtectedOperation.shown(operations).map(\.name).joined(separator: ", ")))"#,
      topic: "context-and-rotation",
      help: #""Background processes keep starting during the handoff (npm)"#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #""New work keeps starting during the handoff (\(dependents.listText)), so rotation is paused. Click Try Again when it is done.""#,
      topic: "context-and-rotation",
      help: #""New work keeps starting during the handoff (1 sub-agent), so rotation is paused. Click Try Again when it is done.""#),
    // review-proc MUST-1: that hold in a session that can't take input — its lead at a usage limit.
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: #"static let atLimitLead = "This account hit its usage limit.""#, topic: "context-and-rotation",
      help: #"A session at its usage limit says "This account hit its usage limit." first."#),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: "let retry = isRetryHold(status.wait) ? [tryAgain, notNow] : []", topic: "context-and-rotation",
      help: "it keeps **Start Fresh Session** beside **Try Again** and **Not Now**"),
    // lane-proc R2: the CLI's own helpers hold nothing — its sleep inhibitor, and what it started at launch.
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: #"public static let sleepInhibitorName = "caffeinate""#, topic: "context-and-rotation",
      help: "Another is the `caffeinate` process that Claude runs to keep the Mac awake while it works"),
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: #"public static let sleepInhibitorFolder = "/usr/bin""#, topic: "context-and-rotation",
      help: "(the system's own, from `/usr/bin`)"),
    // review-proc SHOULD-3 (a follow-up rule): a rotation's fresh session has no launch-time set, only the window.
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "public static let startupGrace: TimeInterval = 15", topic: "context-and-rotation",
      help: "so there what the CLI starts in its first 15 seconds is part of its start, unless it starts during a tool call of the agent or as a turn ends."),
    // lane-mark10 item 2 (headed-mark2 M1b, M7), kept by lane-mark13 item 8a: a fresh session's kickoff Stop hook is a hook, inside the grace too.
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "return !turns.isInsideAToolCall(born, reach: reach) && !turns.isNearAnAgentsEnd(born, reach: reach)",
      topic: "context-and-rotation",
      help: "A hook that starts as that first turn ends is still a hook: the rotation waits for it, and so does **Continue**."),
    // lane-mark11 item 3 (review-mark3 S2): what the CLI started between turns holds the safe point before the request.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationEpisode.swift",
      code: "cliHelpers.filter { $0.cliOwn == .betweenTurns && !$0.isGit && !passes($0) }",
      topic: "context-and-rotation",
      help: "If one runs when a rotation is due, the rotation holds before it asks for a handoff, as it does for the agent's work"),
    // review-mark3 R4-1, kept by lane-mark13 item 8a: what the agent starts in a tool call in those 15 s is its work.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "guard toolCallAgents(covering: birth).isEmpty else { return true }",
      topic: "context-and-rotation",
      help: "A server that the agent starts again in the **Continue** turn is its work: the rotation waits for it."),
    // lane-mark13 item 8a (headed-mark4 Q3): a call reaches past its PostToolUse by that record's reach, for Claude's run_in_background shell.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentTurnWindows.swift",
      code: "let reached = call.end.addingTimeInterval(max(0, reach.span(isBorn: call.isEndBorn).after))",
      topic: "context-and-rotation",
      help: "So is a job that it starts in the background as a tool call ends."),
    // lane-mark13 item 8a (headed-mark4: the MCP launcher was born ~0.16 s before the kickoff prompt's helper, and held every rotated session).
    Fact(
      source: orchestration + "Rotation/ProtectedOperationScan.swift",
      code: "born ~0.16 s before its kickoff prompt's helper (headed-mark4: −0.159, −0.182, −0.152 s), so it was that prompt's hook, and held every rotated session until Rotate Anyway.",
      topic: "context-and-rotation",
      help: "An MCP server that your CLI starts in those 15 seconds is part of its start, also one that starts a moment before or after that first prompt: no rotation waits for it."),
    Fact(
      source: orchestration + "Rotation/LaunchTimeProcesses.swift",
      code: "guard !hasTurnActivity else {", topic: "context-and-rotation",
      help: "or for what your CLI started at launch, before your first prompt."),
    // Q117 (Chase, 2026-10-12): only a compaction the CLI starts on its own makes a rotation pending.
    Fact(
      source: orchestration + "Rotation/RotationPaneFold.swift", code: "if !byOwner { compacted = true }",
      topic: "context-and-rotation", help: "Your own `/compact` keeps the session: it never makes a rotation pending."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Claude/ClaudeHookEvent.swift",
      code: "byOwner: trigger == AgentPaneSignals.manualCompactionTrigger", topic: "context-and-rotation",
      help: "Claude compacted the session's context on its own."),
    Fact(
      source: orchestration + "Rotation/RotationPaneFold.swift", code: "if hasUndecidedCompaction, !isOwners { compacted = true }",
      topic: "context-and-rotation", help: "For Codex, a turn that only compacts, like `/compact`, is yours"),
    // lane-cx3 (g), lane-cl3a: a compaction's own turn is no turn for the budget, and no Working time.
    Fact(
      source: orchestration + "Rotation/RotationPaneFold.swift",
      code: "if !isCompactionOnly { turns += 1 }", topic: "context-and-rotation",
      help: "A turn that only compacts, like Codex's `/compact`, counts toward neither."),
    Fact(
      source: orchestration + "Rotation/RotationPaneFold.swift",
      code: "endTurn(at: signal.at, isWork: !isCompactionOnly)", topic: "context-and-rotation",
      help: "A turn that only compacts, like Codex's `/compact`, counts toward neither."),
    // review-cl1b final LOW-1: the count lives in one rotation episode.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "guards = guards.endingEpisode()", topic: "context-and-rotation",
      help: "The count starts over when a rotation finishes, and when you click **Try Again** or **Cancel**."),
    // review-cl1b on rot1 (a): only a fresh reading shows the episode closed.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "if observation.liveFraction != nil || isGoalCompacting {\n        guards = guards.endingEpisode()", topic: "context-and-rotation",
      help: "It also starts over when the context meter has a fresh reading and no rotation is due."),
    // review-cl1b: Claude's background-task turns count toward the same hold, in their own words; review-cl3b
    // SHOULD-2 (Q93): its scheduled turns too.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #""Claude keeps starting turns on its own (scheduled or background tasks), so rotation is paused. Click Try Again when they finish.""#,
      topic: "context-and-rotation",
      help: #""Claude keeps starting turns on its own (scheduled or background tasks), so rotation is paused. Click Try Again when they finish.""#),
    // review-cl3b SHOULD-2: a turn that looked typed waits up to 1 s for the record that says Claude started it.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "static let ownTurnRecordWait: TimeInterval = 1", topic: "context-and-rotation",
      help: "Corc waits up to 1 second for Claude's record of who started the turn."),
    // V1l R1 (lane-cl3d): a Claude `Stop` ends its turn only once the turn's end is confirmed, at most 10 s.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Pane/ClaudeStopConfirmation.swift",
      code: "if case .turnEnded = signal.kind, hasTranscript {", topic: "context-and-rotation",
      help: "So a Claude turn ends only when Claude's record says it did"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Pane/ClaudeStopConfirmation.swift",
      code: "static let confirmSeconds: TimeInterval = 10", topic: "context-and-rotation",
      help: "If no record comes in 10 seconds, the turn counts as ended."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Pane/AgentPaneSignals.swift",
      code: #"static let stopWentOnReason = "A Stop hook kept Claude's turn going after Corc read its end.""#,
      topic: "context-and-rotation",
      help: #""A Stop hook kept Claude's turn going after Corc read its end. Waiting for the next turn end.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "if current.predecessorProvider == .claude, current.ownTurnCheckSince == nil {", topic: "context-and-rotation",
      help: "A scheduled turn looks typed when it starts."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationEpisode.swift",
      code: "let isOwnTurn = rollback == .turnStartedOnItsOwn || rollback == .backgroundTaskTurn",
      topic: "context-and-rotation", help: "A Monitor starts one for every event."),
    Fact(
      // b6's ruling of 2026-10-11 (review-proc MUST-1): no gate on "the agent can run a turn" any more.
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationTriggerPolicy.swift",
      code: "if let hold = guards.retryHold, !isPassedAtTheMark(hold, plan: plan, observation: input.observation), !isPassedByQuiet(hold, input.observation) { return hold }",
      topic: "context-and-rotation", help: "A session with a full context or at its usage limit is paused the same way."),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationCoordinator.swift",
      code: "guards = guards.endingEpisode()", topic: "context-and-rotation",
      help: "**Start Fresh Session** always starts one: it counts as your own try."),
    // Messages (F2).
    Fact(source: limits, code: "maximumBodyBytes: 16 * 1024,", topic: "agent-messages", help: "| Message size | 16 KB |"),
    Fact(
      source: limits, code: "sendsPerWindow: 30,\n    sendWindow: 60 * 60,", topic: "agent-messages",
      help: "| Sends per agent | 30 per hour |"),
    Fact(
      source: limits, code: "waitingPerRecipient: 10,", topic: "agent-messages", help: "| Waiting per recipient | 10 |"),
    Fact(source: limits, code: "expiry: 24 * 60 * 60,", topic: "agent-messages", help: "| Expiry | 24 hours |"),
    Fact(source: limits, code: "maximumHop: 6,", topic: "agent-messages", help: "| Reply chain | 6 hops"),
    Fact(
      source: limits, code: "messageTurnsInARow: 10,", topic: "agent-messages",
      help: "| Message turns in a row | 10, then a hold |"),
    // Deliver Now's manual path passes the typing rule, own text, breaker and other named holds.
    Fact(
      source: verdict, code: "if kind != .deliverNow, let hold = userInputHold(for: kind, now: now) { holds.append(hold) }",
      topic: "agent-messages", help: "your unsent text, Corc's earlier text still in the input box,"),
    Fact(
      source: verdict, code: "if kind != .deliverNow, let writeLeftInBox { holds.append(.ownWriteInBox(writeLeftInBox.kind)) }",
      topic: "agent-messages", help: "Corc's earlier text still in the input box"),
    Fact(
      source: verdict, code: "if kind != .deliverNow, let breaker { holds.append(.breakerOpen(breaker.reason)) }",
      topic: "agent-messages", help: "an earlier input Corc couldn't confirm, the 10-turns-in-a-row hold, a Codex sub-agent Corc can't tell has ended,"),
    Fact(
      source: planner, code: "if picked == nil, streak >= limits.messageTurnsInARow", topic: "agent-messages",
      help: "the 10-turns-in-a-row hold, a Codex sub-agent"),
    Fact(
      source: verdict, code: "if kind != .deliverNow, let hold = userInputHold(for: kind, now: now) { holds.append(hold) }",
      topic: "troubleshooting",
      help: "**Deliver Now** lets you manually send through your unsent text, Corc's earlier text still in the input box, an earlier input Corc couldn't confirm, the 10-turns-in-a-row hold, a Codex sub-agent Corc can't tell has ended, or a fresh session's Plan-mode wait."),
    // lane-rsafe: an empty Claude input box answers an erased draft (a second after the last key) and a Relaunch's
    // first-turn hold, for the rotation's handoff request; Codex panes are unchanged.
    Fact(
      source: verdict,
      code: "if isUnsentInputAnswered(pending.kind, byEmptyBoxAt: look.at, settle: settle, isBoxQuiet: isQuiet) { return nil }",
      topic: "troubleshooting",
      help: "Corc sees the empty input box: text you typed and then deleted stops holding the "
        + "rotation a second later."),
    // review-rsafe MUST-1: any key that is no text edit holds until the next prompt.
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/DraftTracker.swift",
      code: "let isOtherUnsent = !keys.isEmpty || isUnsent(lastDudAt) || isUnsent(lastOtherKeyAt)", topic: "troubleshooting",
      help: "Any other key you pressed there, like an arrow, Tab or Esc, holds it until you send your next message."),
    Fact(
      source: "Packages/SessionPaneCore/Sources/SessionPaneCore/PaneInputBytes.swift",
      code: "return PaneInputBytes.isTextOrErase(bytes) ? .textKey : .key", topic: "troubleshooting",
      help: "like an arrow, Tab or Esc"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/DraftTracker.swift",
      code: "static let boxSettleSeconds: TimeInterval = 1", topic: "troubleshooting",
      help: "stops holding the rotation a second later"),
    Fact(
      source: verdict,
      code: "static let emptyBoxKinds: Set<WriteKind> = [.handoffRequest, .message]",
      topic: "context-and-rotation",
      help: "After a Relaunch of a Claude session, Rotate Now goes ahead once the session sits at its empty prompt. You "
        + "don't need to prompt it first."),
    Fact(
      source: orchestration + "Messaging/DeliverNowCheck.swift",
      code: #"if let hold = MessageReadiness.hold(for: deliverNowHolds) { return .refused("Can't deliver now: \(hold).") }"#,
      topic: "agent-messages", help: "Every other reason in the list above still holds it."),
    Fact(
      source: orchestration + "Messaging/MessageRecipient.swift",
      code: #"(2, .other("messages to \(provider.displayName) sessions wait until you turn on Type into \(provider.displayName) sessions"))"#,
      topic: "agent-messages", help: "- the recipient is a Codex session, until you turn on **Type into Codex sessions**;"),
    // review-cx D1: a session without our server holds its messages, with the true reason.
    Fact(
      source: messagingText, code: "\"This session started while Messages was off, so it has no Corc message tools",
      topic: "agent-messages", help: "A session that started while Messages was off has no tools. Messages to it wait"),
    Fact(
      source: messagingText,
      code: "\"This Codex session runs through Codex's background server, so Corc only reads it",
      topic: "agent-messages",
      help: "A Codex session that runs through Codex's background server has no tools, and Corc only reads it."),
    Fact(
      source: messagingText,
      code: #"public static let draftGoesToo = "Your unsent text in this pane will be sent with the message.""#,
      topic: "agent-messages", help: #"a confirm says "Your unsent text in this pane will be sent with the message.""#),
    Fact(
      source: messagingText,
      code: #""Text Corc couldn't confirm earlier may still be in this pane's input box. It will be sent too.""#,
      topic: "agent-messages", help: "the existing confirm says that earlier text may be sent too."),
    Fact(
      source: orchestration + "Messaging/DeliverNowCheck.swift", code: "case .breakerOpen, .ownWriteInBox: true",
      topic: "agent-messages", help: "This applies even after a clean turn closes the breaker."),
    Fact(
      source: orchestration + "Messaging/DeliverNowCheck.swift",
      code: #"return .refused("Can't deliver now: \(hold).")"#, topic: "agent-messages",
      help: #"like "Can't deliver now: agent is working.""#),
    // Retry, and what Delivered and Waiting mean.
    Fact(
      source: ledgerState, code: "case .requeued(let id): try move(id, from: [.uncertain], to: .queued,",
      topic: "agent-messages", help: "If not, it goes back to Waiting, like a new message."),
    Fact(
      source: "App/Sources/Orchestration/Messaging/MessagingService+Actions.swift",
      code: #"case .notChecked(let reason): actionProblem = "Not retried: \(reason) Corc types a message again only after a search.""#,
      topic: "agent-messages", help: "If Corc can't search the records, nothing changes, and the list says why."),
    Fact(
      source: "Packages/SessionMessaging/Sources/SessionMessaging/Ledger/LedgerMessage.swift",
      code: #"case .queued, .typing: "Waiting""#, topic: "agent-messages",
      help: "| Waiting | Not delivered yet. It waits, or Corc is typing it now."),
    Fact(
      source: "Packages/SessionMessaging/Sources/SessionMessaging/Ledger/MessageLedger+Reading.swift",
      code: "message.state == .delivered || message.state == .uncertain",
      topic: "agent-messages",
      help: "| `read_messages` | Reads the newest 20 messages that reached this agent and are not confirmed yet, newest first. |"),
    Fact(source: limits, code: "readPage: 20,", topic: "agent-messages", help: "Reads the newest 20 messages"),
    Fact(
      source: "Packages/SessionMessaging/Sources/SessionMessaging/Ledger/MessageLedger+Reading.swift",
      code: "Array(state.messages(to: agent).filter(isUnconfirmed).suffix(pageSize(limit, limits)))",
      topic: "agent-messages", help: "Reads the newest 20 messages that reached this agent"),
    Fact(
      source: orchestration + "Messaging/MessagingBridgeHandler.swift",
      code: "return .messages(newest.reversed().map { Self.inbox($0, in: project) })", topic: "agent-messages",
      help: "are not confirmed yet, newest first. |"),
    Fact(
      source: ledgerState,
      code: "try move(id, from: [.uncertain], to: .delivered, at: at) { message in\n      message.deliveredAt = at\n      message.evidence = .readMessages",
      topic: "agent-messages",
      help: "A Not confirmed message also becomes Delivered when the recipient reads it with `read_messages`."),
    // The loop guard's banner, and what starts its count over.
    Fact(
      source: "App/Sources/Orchestration/Messaging/MessagingService.swift",
      code: "guard mode == .serving, case .messageTurnsInARow(let count) = holds[agent] else { return nil }",
      topic: "agent-messages", help: "After 10 message turns in a row, new messages wait. While one waits, a banner says"),
    Fact(
      source: messagingText,
      code: #""\(count) message turns in a row with no prompt from you. Corc holds new messages for this session.""#,
      topic: "agent-messages",
      help: #"message turns in a row with no prompt from you. Corc holds new messages for this session.""#),
    Fact(
      source: ledgerState,
      code: "case .ownerPrompted(let agent):\n      turnsByAgent[agent] = AgentTurns(streak: 0,", topic: "agent-messages",
      help: "or type a prompt of your own. Either one starts the count over."),
    Fact(
      source: ledgerState,
      code: "case .keepDelivering(let agent):\n      let turns = turns(of: agent)\n      turnsByAgent[agent] = AgentTurns(streak: 0,",
      topic: "agent-messages", help: "Click **Keep Delivering**, or type a prompt of your own. Either one starts the count over."),
    Fact(
      source: verdict, code: "case .notStarted: holds.append(.firstTurnPending)", topic: "agent-messages",
      help: "After a Codex session's first message, the next one waits until that turn has shown Corc what it needs to read;"),
    // lane-rsafe, Chase 2026-10-15; CX7, the same rule for Codex: a message goes into an idle pane on the empty-box proof.
    Fact(
      source: verdict, code: "static let emptyBoxKinds: Set<WriteKind> = [.handoffRequest, .message]", topic: "agent-messages",
      help: "A new or relaunched session takes messages a few seconds after it starts, once its input box shows empty."),
    Fact(
      source: verdict, code: "static let messageBoxSettleSeconds: TimeInterval = 3", topic: "agent-messages",
      help: "takes messages a few seconds after it starts"),
    Fact(
      source: verdict, code: "static let emptyBoxKinds: Set<WriteKind> = [.handoffRequest, .message]", topic: "troubleshooting",
      help: "A new or relaunched session takes messages a few seconds after it starts, once Corc sees its empty "
        + "input box."),
    Fact(
      source: verdict, code: "case .notStarted: holds.append(.firstTurnPending)", topic: "troubleshooting",
      help: "A new or relaunched session takes messages a few seconds after it starts, once Corc sees its empty input box."),
    // CX7: Codex stands on the look too, on a positive read of its idle main box.
    Fact(
      source: verdict,
      code: "guard Self.emptyBoxKinds.contains(kind), let look = context.claudeBox, look.box == .empty else {",
      topic: "troubleshooting", help: "A new or relaunched session takes messages a few seconds after it starts, once Corc sees its empty input box."),
    Fact(
      source: verdict,
      code: "guard Self.emptyBoxKinds.contains(kind), let look = context.claudeBox, look.box == .empty else {",
      topic: "agent-messages", help: "After a Codex session's first message, the next one waits until that turn has shown Corc what it needs to read;"),
    // review-rsafe LOW-1: Deliver Now is no kind that stands on the look.
    Fact(
      source: verdict, code: "static let emptyBoxKinds: Set<WriteKind> = [.handoffRequest, .message]", topic: "agent-messages",
      help: "Deliver Now still waits for a new or relaunched session's first turn."),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/DraftTracker.swift",
      code: "let isOtherUnsent = !keys.isEmpty || isUnsent(lastDudAt) || isUnsent(lastOtherKeyAt)", topic: "agent-messages",
      help: "In a Claude session, text you typed and then deleted stops holding a few seconds later. Any other key you "
        + "pressed there, like an arrow, Tab or Esc, holds until you send your next prompt."),
    Fact(
      source: verdict, code: "static let messageBoxSettleSeconds: TimeInterval = 3", topic: "agent-messages",
      help: "stops holding a few seconds later"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/Support/SignalSupport.swift",
      code: "if provider == .codex, !isCodexWriteEnabled { return .paused(.providerWritesOff(provider)) }",
      topic: "agent-messages", help: "Codex agents get no tools until you turn on **Type into Codex sessions**"),
    Fact(
      source: messagingText, code: "so Corc didn't pre-approve its message tools",
      topic: "agent-messages",
      help: "If your own Claude setup already defines a server named `commandos`, Corc does not pre-approve the tools."),
    Fact(
      source: messagingText, code: "Corc couldn't check your MCP servers, so it didn't pre-approve its message tools.",
      topic: "agent-messages",
      help: "If Corc can't check your setup for one, it does the same. **Agents** ▸ **Messages** then says it couldn't check."),
    Fact(
      source: messagingText,
      code: "so Corc didn't give Codex its message tools. Messages to that Codex session wait.",
      topic: "agent-messages",
      help:
        "a Codex agent gets none if your Codex config already defines a server named `commandos`, or Corc couldn't read that config. A `commandos` server in an installed Codex plugin counts too, even in a plugin you turned off. Messages to such an agent wait"),
    Fact(
      source: orchestration + "CodexMCPServerCheck.swift",
      code: "if let finding = pluginFinding(codexHome: codexHome, server: serverName, read: read, listFolders: listFolders) {",
      topic: "agent-messages", help: "A `commandos` server in an installed Codex plugin counts too, even in a plugin you turned off."),
    Fact(
      source: orchestration + "Messaging/MessageRecipient.swift",
      code: "guard let reason = automationHold ?? MessagingText.noMessageToolsHold(tools) else {", topic: "agent-messages",
      help: "Messages to such an agent wait"),
    Fact(
      source: orchestration + "UserServerCheck.swift", code: "case .unknown: self = .unchecked", topic: "troubleshooting",
      help: "Corc does the same when it can't read those files."),
    Fact(
      source: orchestration + "ClaudeMCPServerCheck.swift",
      code: #"let local = projects.values.contains { names(($0 as? [String: Any])?["mcpServers"], server) }"#,
      topic: "troubleshooting",
      help: "Rename or remove every `commandos` server in your setup — one under any project in `.claude.json` counts."),
    Fact(
      source: orchestration + "LaunchLookupCache.swift",
      code: "if let cached = lock.withLock({ answers[key] }), now - cached.readAt <= maximumAge {\n      refresh(key)\n      return cached.value",
      topic: "troubleshooting",
      help: "The first relaunch may still use Corc's earlier check. If Claude still asks, relaunch it once more."),
    // Usage limits (F4) and notifications.
    Fact(
      source: limitWatch,
      code: "case .statusLine(let sample):\n      statusLine = StatusLineLimits(\n        fiveHour: sample.fiveHour ?? statusLine.fiveHour, sevenDay: sample.sevenDay ?? statusLine.sevenDay)\n    case .signal(let signal):",
      topic: "usage-limits", help: "Claude's status line and, with usage on, the usage readings never start a limit."),
    Fact(
      source: limitWatch,
      code: "window = statusLine.fullWindow(after: hit.observedAt) ?? quota.flatMap(Self.fullWindow) ?? .unknown",
      topic: "usage-limits", help: "They only fill in which limit it is and when it resets."),
    // Hand Off and Keep working (F5).
    Fact(
      source: failover + "FailoverMove.swift", code: "case .limitBlocked?, .contextExhausted?: .commandOSBuilt",
      topic: "usage-limits",
      help: "At its limit, Corc builds the handoff from the transcript. Before it, the agent writes its own at its next pause."),
    Fact(
      source: limitBanner, code: #"case .handingOff(let target, let model): sentence = "\(headline) — handing off to \(target) (\(model)).""#,
      topic: "usage-limits", help: "\"Claude 5-hour limit reached — handing off to Codex (gpt-6-sol).\""),
    Fact(
      source: failover + "FailoverTargets.swift", code: "public static let codexNotYet = \"can't take a session until Type into Codex sessions is on\"",
      topic: "usage-limits",
      help: "\"No account can take this session now — Codex: can't take a session until Type into Codex sessions is on.\""),
    Fact(
      source: limitWatch, code: "guard facts.target.target == nil, response.banner.note == nil else {", topic: "usage-limits",
      help: "With no account that can take the session, it waits, and the banner says why"),
    Fact(
      source: failover + "FailoverTargets.swift", code: #"public static let noRoomSentence = "No other account has room for a Hand Off now.""#,
      topic: "usage-limits", help: "\"No other account has room for a Hand Off now.\""),
    Fact(
      source: failover + "FailoverTargets.swift", code: "provider == .codex && !codexWritesEnabled ? codexNotYet : nil",
      topic: "usage-limits", help: "Codex takes a session only with **Type into Codex sessions** on."),
    Fact(
      source: failover + "FailoverTargets.swift", code: "provider == .codex && !codexWritesEnabled ? codexNotYet : nil",
      topic: "context-and-rotation", help: "Codex takes a session only with **Type into Codex sessions** on."),
    Fact(
      source: failover + "FailoverText.swift",
      code: "which runs under its own permission settings.",
      topic: "usage-limits", help: "to Codex, which runs under its own permission settings.\""),
    // PF1: only a move the owner starts asks; an automatic one (Keep working, near the limit) never does.
    Fact(
      source: "App/Sources/Orchestration/Failover/FailoverService.swift",
      code: "FailoverConfirm.ask(to: target.subscription.provider, from: record.subscription.provider, targetName: target.name)",
      topic: "usage-limits", help: "A handoff to the other vendor that you start — **Hand Off to Codex Now**, **Rotate To…**, or a move back — asks first"),
    Fact(
      source: "App/Sources/Orchestration/LimitWatch/LimitWatchService.swift", code: "handOffs?.handOff(pane: pane, to: target)",
      topic: "usage-limits",
      help: "An automatic handoff — **Keep working**, or **Hand off automatically near the limit** — does not ask."),
    Fact(
      source: "Packages/SessionAllocation/Sources/SessionAllocation/Limits/LimitResponder.swift",
      code: #"note: "The handoff didn't finish: \(handoffFailure).")"#, topic: "usage-limits",
      help: "\"The handoff didn't finish: the fresh session didn't start (it exited).\""),
    Fact(
      source: "Packages/SessionAllocation/Sources/SessionAllocation/Failover/MoveBudget.swift",
      code: #""This session already moved \(used) of \(limit) times today, so it waits.""#, topic: "usage-limits",
      help: "\"This session already moved 2 of 2 times today, so it waits.\""),
    Fact(source: settings, code: "usageMovesPerDay: 2,", topic: "usage-limits", help: "**Handoffs per agent per day, at most** (2)"),
    Fact(source: settings, code: "usageMovesPerDay: 2,", topic: "settings", help: "| Handoffs per agent per day, at most | 2 |"),
    Fact(
      source: orchestration + "AgentAutomationUse.swift",
      code: #"public static let words = "Corc can type into this version now. Relaunch this session to use it.""#,
      topic: "context-and-rotation",
      help: "its pane says \"Corc can type into this version now. Relaunch this session to use it.\""),
    Fact(
      source: orchestration + "PausedVersionBanner.swift",
      code: "return PaneAutomationBanner(source: .pausedVersion, text: VersionRelaunch.words(for: provider, hasConversation: hasConversation), detail: relaunch, tone: .info)",
      topic: "context-and-rotation", help: "A session that started with it off needs a Relaunch."),
    Fact(
      source: orchestration + "AgentAutomationUse.swift",
      code: #"public static let codexTypingWords = "Type into Codex sessions is on now. Relaunch this session so Corc can type into it.""#,
      topic: "context-and-rotation", help: "Type into Codex sessions is on now. Relaunch this session so Corc can type into it."),
    Fact(
      source: orchestration + "AgentAutomationUse.swift",
      code: #"public static let codexFirstPromptWords = "Type into Codex sessions is on now. Type a first prompt by hand if this session has had none, then Relaunch it so Corc can type into it. A new session also works.""#,
      topic: "context-and-rotation", help: "Type a first prompt by hand before the Relaunch, or start a new session."),
    // CX7, A15: the toggle's words, its default, and the emergency line: the installed domain and the key the app reads.
    Fact(
      source: "Packages/SettingsCore/Sources/SettingsCore/AutomationSettings.swift", code: "self.storedCodexWritesEnabled = false",
      topic: "settings", help: "**Type into Codex sessions** is off by default."),
    Fact(
      source: "Packages/SettingsCore/Sources/SettingsCore/AutomationSettingsText.swift",
      code: "A Codex session that is already running needs a Relaunch before Corc can type into it. ",
      topic: "settings", help: "A Codex session that is already running needs a Relaunch before Corc can type into it."),
    Fact(
      source: "App/project.yml", code: "PRODUCT_BUNDLE_IDENTIFIER: dev.commandos.app\n", topic: "settings",
      help: "`defaults write dev.commandos.app "),
    Fact(
      source: "Packages/SettingsCore/Sources/SettingsCore/SettingKey.swift",
      code: #"case automationCodexWritesEnabled = "commandos.settings.automation.typeIntoCodexSessions""#, topic: "settings",
      help: " commandos.settings.automation.typeIntoCodexSessions -bool false`"),
    Fact(source: settings, code: "preemptPercent: 90,", topic: "settings", help: "| Offer a handoff at | 90% of the 5-hour window |"),
    Fact(
      source: settings, code: "public static let preemptPercent = 50...95\n  public static let preemptStep = 5",
      topic: "settings", help: "**Hand Off**. 50% to 95%, in steps of 5. |"),
    Fact(
      source: settings, code: "preemptPercent: 90,", topic: "usage-limits",
      help: "**Offer a handoff at** (90% of the 5-hour window)"),
    Fact(
      source: settings, code: "preemptsAutomatically: false,", topic: "settings",
      help: "| Hand off automatically near the limit | Off |"),
    Fact(
      source: "Packages/SessionAllocation/Sources/SessionAllocation/Limits/LimitPolicy.swift",
      code: "public static let preemptWeekly = 0.95", topic: "usage-limits",
      help: "The weekly limit and a model's own limit offer at 95%."),
    Fact(
      source: "Packages/SessionAllocation/Sources/SessionAllocation/Limits/LimitPolicy.swift",
      code: "public static let preemptModelBucket = 0.95", topic: "usage-limits",
      help: "The weekly limit and a model's own limit offer at 95%."),
    Fact(
      source: automationTab, code: "private static let isHandOffBuilt = true", topic: "settings",
      help: "**Handoffs per agent per day, at most** apply to running sessions at once."),
    Fact(
      source: failover + "FailoverText.swift", code: #""Now on \(nowOn) · was \(was) · reason: \(reason).""#,
      topic: "usage-limits",
      help: "For a minute its banner says \"Now on Codex · was claude·personal·opus 2 · reason: Claude 5-hour limit.\""),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift", code: "public static let identityShows: TimeInterval = 60",
      topic: "usage-limits", help: "For a minute its banner says"),
    Fact(
      source: orchestration + "LimitWatchText.swift",
      code: #"body: "\(paneName) stopped at \(text.time(hit.observedAt)). \(detail)")"#, topic: "notifications",
      help: "| A session hit a usage limit. It names the session and the time it stopped."),
    Fact(
      source: orchestration + "LimitWatchText.swift",
      code: #"body: "\(paneName) stopped at \(text.time(hit.observedAt)). \(detail)")"#, topic: "usage-limits",
      help: "It names the session and the time it stopped. Most also say when the session should go on."),
    Fact(
      source: "Packages/SessionAllocation/Sources/SessionAllocation/Limits/LimitBanner.swift",
      code: #"case .limitScreen: sentence = "\(subject) is waiting at its limit screen — choose in the pane.""#,
      topic: "usage-limits", help: "At Claude's limit screen, it says to choose in the pane instead."),
    // review-f3a S1: a full session's draft banner.
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: #"static let draftInFull = "You have text typed in this session that isn't sent. Send it, then click Start Fresh Session.""#,
      topic: "context-and-rotation", help: "A full session says \"… Send it, then click Start Fresh Session.\""),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: #"static let draftAtLimit = "You have text typed in this session that isn't sent. Send it, then click Try Again.""#,
      topic: "context-and-rotation", help: "a session at its usage limit \"… Send it, then click Try Again.\""),
    // review-f3a delta MF-1: a process seen in only one look holds nothing.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "while !seen.isEmpty, waits < Self.processLookRounds {", topic: "context-and-rotation",
      help: "A shorter one — like a command a watcher keeps starting — and one that starts after that last look can still end with the old session."),
    // review-f3 B6: a predecessor that ended in its handoff turn is gone; it never "keeps working".
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #"case .predecessorEnded: "this session ended during its handoff turn""#, topic: "context-and-rotation",
      help: "\"Rotation didn't finish: this session ended during its handoff turn.\""),
    // review-f3 round 3 N3: a process holds only once two scans 2 s apart saw it.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationObservation.swift",
      code: "public static let heldAfter: TimeInterval = 2", topic: "context-and-rotation",
      help: "A process holds a rotation only after it has run for 2 seconds."),
    // review-f3 round 3 N1: an unsent draft stops the rotation before the switch (CT-76).
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #""You have text typed in this session that isn't sent, so it keeps working. Send it, then click Try Again.""#,
      topic: "context-and-rotation",
      help: "\"You have text typed in this session that isn't sent, so it keeps working. Send it, then click Try Again.\""),
    // lane-cx3 S3: an Enter CommandOS saw no prompt for stops it in its own words (review-pol2 LOW-1).
    // Chase's ruling, 2026-11-04: the waiting status.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: #"static let waitingForOwner = "This session is waiting for you, so Corc didn't start the work. Tell it what to do.""#,
      topic: "context-and-rotation", help: #""This session is waiting for you, so Corc didn't start the work. Tell it what to do.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: #"static let blockedForOwner = "This session is blocked, so Corc didn't start the work. Check what stopped it, then tell it what to do.""#,
      topic: "context-and-rotation", help: #""This session is blocked, so Corc didn't start the work. Check what stopped it, then tell it what to do.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: #"static let statusNotRead = "Corc couldn't read this handoff's status, so it didn't start the work. Tell this session what to do.""#,
      topic: "context-and-rotation", help: #""Corc couldn't read this handoff's status, so it didn't start the work. Tell this session what to do.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: #"static let planModeNotCarriedNoWorkLeft = "Plan mode didn't carry over. Set it again with /plan, or tell this session what to do.""#,
      topic: "context-and-rotation", help: #""Plan mode didn't carry over. Set it again with /plan, or tell this session what to do.""#),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Coordinator/RotationRun.swift",
      code: "if status == .working, !current.leavesPlanModeBehind, run?.isCancelled != true { holdContinue(for: successor.agent) }",
      topic: "context-and-rotation", help: "Corc types \"Continue\" only after working."),
    // CX8d: the kill switch's own stop, what answers an Enter for good, and what a Relaunch keeps.
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #"case .typingTurnedOff: "Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped.""#,
      topic: "context-and-rotation",
      help: "\"Type into Codex sessions went off in Settings ▸ Automation, so this rotation stopped.\""),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #"The handoff request is still in the box: erase it if you don't want it.""#,
      topic: "context-and-rotation",
      help: "The handoff request is still in the box: erase it if you don't want it.\""),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Policy/RotationEpisode.swift", code: "func forgettingStart(at time: Date?) -> RotationGuards {",
      topic: "context-and-rotation", help: "it doesn't count toward the hourly limit"),
    Fact(
      source: "Packages/AgentSignalsCore/Sources/AgentSignalsCore/State/AgentInputStateMachine.swift", code: "if turn != nil { answerEnterByCorcsTurn() }",
      topic: "context-and-rotation", help: "So does a turn Corc typed that ran to its end."),
    Fact(
      source: "Packages/OrchestrationCore/Sources/OrchestrationCore/CodexRelaunchCarry.swift", code: "settings.model == model ? settings.effort : nil",
      topic: "context-and-rotation", help: "keeps its model and the effort its newest turn ran with"),
    Fact(
      source: "Packages/SessionRotation/Sources/SessionRotation/Model/RotationStatus.swift",
      code: #""You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? So it keeps working. Send your next prompt, then click Try Again.""#,
      topic: "context-and-rotation",
      help: "\"You pressed Enter in this session, and Corc couldn't see a prompt go in — a / command, or a completion? So it keeps working. Send your next prompt, then click Try Again.\""),
    Fact(
      source: messagingText, code: #"public static let unseenEnterHold = "you pressed Enter and Corc couldn't see a prompt go in""#,
      topic: "agent-messages", help: "- you pressed Enter and Corc couldn't see a prompt go in,"),
    Fact(
      source: orchestration + "AutomationTurn.swift", code: "case .rotation: false", topic: "notifications",
      help: "sends no waiting notification when it ends"),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: "public static func done(agentName: String, isOnScreen: Bool, note: String? = nil) -> Notice? {\n    guard !isOnScreen else { return nil }",
      topic: "notifications", help: "Only while you can't see that session."),
    // Q118 (Chase, 2026-10-12): a pending rotation notifies once, in its banner's words, while its pane is off screen.
    Fact(
      source: orchestration + "Rotation/RotationPendingNotices.swift",
      code: "guard !told.contains(reason) else { return nil }", topic: "notifications",
      help: "Once per rotation and reason, only while you can't see that session."),
    Fact(
      source: orchestration + "Rotation/RotationPendingNotices.swift", code: "public static let cooldown: TimeInterval = 60",
      topic: "notifications", help: "At most one per session per minute."),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift", code: #""rotation-\(agent)""#, topic: "notifications",
      help: "Each session has one rotation notification at a time"),
    Fact(
      source: orchestration + "Rotation/RotationBanners.swift",
      code: #"Notice(title: "Rotation pending — \(agentName)", body: banner.text)"#, topic: "notifications",
      help: "| \"Rotation pending — claude·personal·opus\" |"),
    // CT-151 (Q116): History's Resume This Session — off, with the reason, while the old session ends or its
    // conversation is gone; a conversation open in a pane is shown, never started twice.
    Fact(
      source: orchestration + "Rotation/HistoryResume.swift",
      code: #"public static let stillEnding = "This session is still ending.""#, topic: "context-and-rotation",
      help: "For example: while the old session is still ending,"),
    Fact(
      source: orchestration + "Rotation/HistoryResume.swift",
      code: #"public static let conversationGone = "Its conversation is no longer on this Mac.""#,
      topic: "context-and-rotation", help: "when its conversation is no longer on this Mac,"),
    Fact(
      source: orchestration + "Rotation/HistoryResume.swift",
      code: "if let pane = facts.openPane(conversation) { return .focus(pane) }", topic: "context-and-rotation",
      help: "If the conversation is open in a pane already, Corc shows that pane instead."),
    Fact(
      source: orchestration + "Rotation/HistoryResume.swift",
      code: "if let user = facts.ownCopyUser { return .off(ownCopyInUse(by: user)) }", topic: "context-and-rotation",
      help: "or, for an agent in an Own copy, while another session uses the copy"),
    // review-hres S6: the Own-copy reason's steps, as Help gives them.
    Fact(
      source: orchestration + "Rotation/HistoryResume.swift",
      code: #"user.subscription.provider == .claude ? "type /exit in that pane" : "quit Codex in that pane""#,
      topic: "context-and-rotation", help: "type `/exit` in a Claude pane, or quit Codex. Keep the pane, and open History again from this agent's ⋯ menu."),
    // review-hres L11: "this agent's" menu, never "its" — the copy's user may be another agent.
    Fact(
      source: orchestration + "Rotation/HistoryResume.swift", code: #"+ "History again from this agent's ⋯ menu.""#,
      topic: "context-and-rotation", help: "open History again from this agent's ⋯ menu."),
    // review-hres S5, M1, S4, L4: the resumed pane's opt-out, P7's question, and the start model.
    Fact(
      source: "App/Sources/Orchestration/Rotation/RotationService+HistoryResume.swift",
      code: "hub.agent(ofPane: outcome.id).map { hub.startOptedOut($0.agentID) }", topic: "context-and-rotation",
      help: "The new pane starts with **Don't Rotate This Session** on"),
    // review-hres L13: a save that fails still leaves it on, until CommandOS quits, and says so.
    Fact(
      source: orchestration + "Rotation/HistoryResume.swift",
      code: #""Don't Rotate This Session is on for the new pane until Corc quits: it couldn't be saved.""#,
      topic: "context-and-rotation",
      help: "If Corc can't save that setting, it says so under the row, and the setting lasts until Corc quits."),
    Fact(
      source: orchestration + "Rotation/HistoryResume.swift",
      code: "return asksFirst && !sharedFolderConfirmed ? .confirmSharedFolder(resume) : .resume(resume)",
      topic: "context-and-rotation", help: "If another agent is open in the folder, Corc asks first, as New Session does."),
    Fact(
      source: orchestration + "Rotation/HistoryResume.swift", code: "model: record.start.model,",
      topic: "context-and-rotation", help: "on the old session's account and the model it started on"),
    // Headed QA 2026-10-18: the Files and Folders prompts CommandOS gives a reason for, as Help names them.
    Fact(
      source: "App/project.yml", code: "NSDownloadsFolderUsageDescription: \"", topic: "troubleshooting",
      help: "uses files in your Downloads, Documents or Desktop folder"),
    Fact(
      source: "App/project.yml", code: "NSDocumentsFolderUsageDescription: \"", topic: "troubleshooting",
      help: "uses files in your Downloads, Documents or Desktop folder"),
    Fact(
      source: "App/project.yml", code: "NSDesktopFolderUsageDescription: \"", topic: "troubleshooting",
      help: "uses files in your Downloads, Documents or Desktop folder"),
    Fact(
      source: "App/project.yml", code: "NSRemovableVolumesUsageDescription: \"", topic: "troubleshooting",
      help: "or on a removable or network volume."),
    Fact(
      source: "App/project.yml", code: "NSNetworkVolumesUsageDescription: \"", topic: "troubleshooting",
      help: "or on a removable or network volume."),
    // review-hres S7: an ask's "Use <other>" into a folder another live agent works in asks P7 first.
    Fact(
      source: orchestration + "UseOtherStart.swift",
      code: "WorkspaceOverlap.isOccupied(folder, byAnyOf: liveLaunchDirectories) ? .confirmSharedFolder : .at(.folder)",
      topic: "sessions", help: "If another agent is open in that folder, Corc asks first, as New Session does."),
    // review-hres SH2: one set of P7 buttons, New Session's, in the lane's question and History's alike.
    Fact(
      source: orchestration + "WorkspaceOverlap.swift",
      code: #"public static let launchInFolderAnywayTitle = "Launch in Your Folder Anyway""#, topic: "sessions",
      help: "**Use Own Copy**, **Launch in Your Folder Anyway** or **Cancel**"),
    // The Agents… sheet asks P7 on both start paths, as New Session does.
    Fact(
      source: "App/Sources/Orchestration/AgentLaunchView.swift", code: "askSharedFolder(.form)",
      topic: "agents-and-accounts",
      help: "If another agent is open in your folder, Corc asks first, as New Session does: **Use Own Copy**, **Launch in Your Folder Anyway** or **Cancel**."),
    Fact(
      source: "App/Sources/Orchestration/AgentSessionsView.swift", code: "DispatchQueue.main.async { askSharedFolder(ask) }",
      topic: "agents-and-accounts",
      help: "If another agent is open in that folder, Corc asks first, as New Session does."),
  ]

  /// ⟲ Each fact holds in both the code and the topic.
  func testEachAutomationFactInHelpMatchesTheCode() throws {
    let topics = try Self.topics()
    for fact in Self.facts {
      let code = try Self.source(fact.source)
      XCTAssertTrue(code.contains(fact.code), "\(fact.source) no longer holds `\(fact.code)`: check \(fact.topic).md")
      let topic = try XCTUnwrap(topics[fact.topic], "no topic \(fact.topic)")
      XCTAssertTrue(topic.contains(fact.help), "\(fact.topic).md no longer says: \(fact.help)")
    }
  }

  /// ⟲ Corc types no line for a process only the last look found (Chase, 2026-11-05: the typed stop note is gone), so no topic says it does (review-holds finding 9).
  func testNoTopicDescribesATypedStopNote() throws {
    for (name, topic) in try Self.topics() {
      for words in ["Corc types one line there", "If the last look found more", "It starts no work."] {
        XCTAssertFalse(topic.contains(words), "\(name).md describes the typed stop note: \(words)")
      }
    }
  }

  /// Help names every manual exception, including own text that remains after the breaker closes.
  func testDeliverNowHelpCoversManualExceptions() throws {
    let topics = try Self.topics()
    // Every `.deliverNow` token in the verdict: the manual exceptions, plus the scrolled-words arm.
    XCTAssertEqual(
      try Self.source(Self.verdict).components(separatedBy: ".deliverNow").count - 1, 6,
      "a Deliver Now token came or went in the verdict: check agent-messages.md and troubleshooting.md")
    XCTAssertEqual(
      try Self.source(Self.verdict).components(separatedBy: "!= .deliverNow").count - 1, 4,
      "the verdict's Deliver Now exceptions changed: check agent-messages.md and troubleshooting.md")
    XCTAssertEqual(
      try Self.source(Self.planner).components(separatedBy: "picked == nil").count - 1, 1,
      "the planner's Deliver Now exceptions changed: check agent-messages.md and troubleshooting.md")
    let messages = try XCTUnwrap(topics["agent-messages"])
    let troubleshooting = try XCTUnwrap(topics["troubleshooting"])
    for topic in [messages, troubleshooting] {
      XCTAssertTrue(topic.contains("Corc's earlier text still in the input box"), topic)
      XCTAssertTrue(topic.contains("an earlier input Corc couldn't confirm"), topic)
      XCTAssertFalse(topic.contains("only five holds"), topic)
    }
    XCTAssertTrue(messages.contains("This applies even after a clean turn closes the breaker."))
  }

  private static func topics() throws -> [String: String] {
    Dictionary(uniqueKeysWithValues: try HelpCatalog.bundledTopics().map { ($0.id, $0.markdown) })
  }

  private static func source(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }
}
