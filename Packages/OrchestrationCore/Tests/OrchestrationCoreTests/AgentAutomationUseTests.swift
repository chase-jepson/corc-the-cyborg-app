import AgentSignalsCore
import AgentStateCore
import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// What a Relaunch would use, and the per-agent automation use (review-i1a MED-2, MED-6): both come from the facts the
/// pane's own launch saw, never from what is installed now.
final class AgentAutomationUseTests: XCTestCase {
  private let probed = SignalSupport(isCodexWriteEnabled: true)

  private func facts(_ gate: WriteGate, _ provider: Provider = .claude, lineage: AgentLineageUse = .usable) -> AgentLaunchFacts {
    AgentLaunchFacts(provider: provider, writeGate: gate, lineage: lineage)
  }

  /// ⟲ review-anyver LOW-2: the launch's team-hook fact travels with its facts, a refused journal start included.
  func testTheLaunchsTeamHookFactIsKept() {
    let launch = AgentLaunchFacts(provider: .claude, writeGate: .allowed, lineage: .usable, hasTeamHooks: true)
    XCTAssertTrue(launch.recordRefused(.missing).hasTeamHooks)
    XCTAssertFalse(AgentLaunchFacts(provider: .claude, writeGate: .allowed, lineage: .usable).hasTeamHooks)
  }

  /// ⟲ review-cxw S5: a launch that was reads only of its own (a Codex launch through Codex's background
  /// server) stays reads only, with its reason, whatever its gate and lineage allow — and after a refused
  /// journal start too.
  func testALaunchReadsOnlyOfItsOwnStaysReadsOnly() {
    let routed = AgentLaunchFacts(
      provider: .codex, writeGate: .allowed, lineage: .usable, readsOnlyReason: CodexDaemonRoute.readsOnlyReason)
    XCTAssertEqual(AgentAutomationUse.of(launch: routed, offReason: nil), .readsOnly(CodexDaemonRoute.readsOnlyReason))
    XCTAssertEqual(routed.recordRefused(.other("x")).readsOnlyReason, CodexDaemonRoute.readsOnlyReason)
    XCTAssertEqual(AgentAutomationUse.of(launch: facts(.allowed, .codex), offReason: nil), .full)
  }

  /// ⟲ A14, CX7: a pane launched with the toggle off stays reads only for its life, whatever the toggle says now, and its words
  /// say a Relaunch is what uses it. A pane launched with it on and turned off since holds at its next check instead (`CodexKillSwitchTests`).
  func testAPaneLaunchedWithTheToggleOffNeedsARelaunchAndSaysSo() {
    let gate = SignalSupport.automation(codexWritesEnabled: false).writeGate(provider: .codex, version: "0.164.0")
    let use = AgentAutomationUse.of(launch: facts(gate, .codex), offReason: nil, hasConversation: true)
    XCTAssertEqual(
      use,
      .readsOnly("This session started with Type into Codex sessions off. With it on in Settings ▸ Automation, a Relaunch lets Corc type here."))
    let on = SignalSupport.automation(codexWritesEnabled: true)
    XCTAssertEqual(on.writeGate(provider: .codex, version: "0.164.0"), .allowed)
    XCTAssertEqual(use, AgentAutomationUse.of(launch: facts(gate, .codex), offReason: nil, livePause: nil, hasConversation: true), "the toggle on now changes nothing")
    let reported = ReportedCLIVersion(provider: .codex, version: "0.164.0")
    XCTAssertTrue(VersionRelaunch.isNeeded(launch: facts(gate, .codex), reported: reported, support: on))
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: facts(gate, .codex), reported: reported, support: .automation(codexWritesEnabled: false)))
  }

  /// ⟲ #87, the mutant that matters: a Relaunch fails on a pane with no conversation (Chase's 2026-09-24 ruling), so a pane Corc doesn't know to have one is never told plainly that a Relaunch
  /// fixes it. It hears what works, in words true whether or not it has one. Every other pause reads the same either way.
  func testAPaneWithNoConversationIsNotPromisedARelaunch() {
    let gate = SignalSupport.automation(codexWritesEnabled: false).writeGate(provider: .codex, version: "0.164.0")
    let reason = AgentAutomationUse.of(launch: facts(gate, .codex), offReason: nil, hasConversation: false).reason
    XCTAssertEqual(
      reason,
      "This session started with Type into Codex sessions off. With it on in Settings ▸ Automation, type a first prompt by hand if it has had none, then Relaunch so Corc can type here. A new session also works.")
    let others: [WritePause] = [.versionUnknown(.codex), .contractChanged(.codex, version: nil, findings: []), .selfCheckWaiting(.codex, waitingFor: ["x"])]
    for pause in others {
      XCTAssertEqual(pause.atLaunchText(hasConversation: false), pause.text)
      XCTAssertEqual(pause.atLaunchText(hasConversation: true), pause.text)
    }
  }

  /// ⟲ F5, checked: Rotate Now, Hand Off and the automatic move read the pane's live gate, so a Codex pane's self-check wait refuses
  /// them in its own words until the first turn's records arrive: fail closed, and it clears by itself. Messages rank it below a
  /// running turn; these routes end or move a session, so they keep the refusal.
  func testASelfCheckWaitRefusesTheRoutesThatMoveASession() {
    let pause = WritePause.selfCheckWaiting(.codex, waitingFor: ["a Codex turn end"])
    XCTAssertEqual(AgentAutomationUse.of(launch: facts(.allowed, .codex), offReason: nil, livePause: pause), .readsOnly(pause.text))
    XCTAssertEqual(AgentAutomationUse.of(launch: facts(.allowed, .codex), offReason: nil, livePause: nil), .full)
  }

  // MARK: A Relaunch uses the version (lane-f6)

  /// ⟲ (review-i1a's I1b nits) A reported version the gate allows now, in a pane whose launch was paused (a version-check
  /// cache miss, or Codex writes off), needs a Relaunch: its launch left the writes out. A report of another CLI than the
  /// launch's is ignored.
  func testAReportedVersionAllowedSinceAPausedLaunchNeedsARelaunch() {
    let claude = ReportedCLIVersion(provider: .claude, version: "2.1.311")
    let codex = ReportedCLIVersion(provider: .codex, version: "0.999.0")
    let cacheMiss = facts(.paused(.versionUnknown(.claude)))
    XCTAssertTrue(VersionRelaunch.isNeeded(launch: cacheMiss, reported: claude, support: probed))
    let writesOff = facts(.paused(.providerWritesOff(.codex)), .codex)
    XCTAssertTrue(VersionRelaunch.isNeeded(launch: writesOff, reported: codex, support: probed))
    let unknown = facts(.paused(.versionUnknown(.claude)))
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: unknown, reported: codex, support: probed), "another CLI's report")
  }

  /// ⟲ #87 gap 3, every case the first on-screen run saw: a pane launched with the toggle off asks for a Relaunch once the toggle is on, from its launch's facts alone. A fresh pane
  /// with no turn and a resumed one with no turn report no version; a resumed one with a typed turn does. None of them says so with the toggle off.
  func testEveryOffLaunchedCodexPaneAsksForARelaunchOnceTheToggleIsOn() {
    let writesOff = facts(.paused(.providerWritesOff(.codex)), .codex)
    let reports: [(String, ReportedCLIVersion?, hasConversation: Bool)] = [
      ("fresh, no turn", nil, false), ("resumed, no turn", nil, true), ("resumed, one typed turn", ReportedCLIVersion(provider: .codex, version: "0.164.0"), true),
      ("a version it can't read", ReportedCLIVersion(provider: .codex, version: "unknown"), true),
    ]
    for (name, reported, hasConversation) in reports {
      XCTAssertTrue(VersionRelaunch.isNeeded(launch: writesOff, reported: reported, support: probed), name)
      XCTAssertFalse(VersionRelaunch.isNeeded(launch: writesOff, reported: reported, support: .automation(codexWritesEnabled: false)), name)
      let banner = PausedVersionBanner.banner(notice: nil, needsRelaunch: true, provider: .codex, hasConversation: hasConversation)
      XCTAssertEqual(banner?.text, hasConversation ? VersionRelaunch.codexTypingWords : VersionRelaunch.codexFirstPromptWords, name)
    }
  }

  /// ⟲ #87 gap 3: the words promise what a Relaunch does. It fixes only the toggle: a launch reads only for another reason would come back the same, so it says nothing.
  func testACodexPaneReadsOnlyForAnotherReasonAsksForNoRelaunch() {
    let daemon = AgentLaunchFacts(
      provider: .codex, writeGate: .paused(.providerWritesOff(.codex)), lineage: .usable, readsOnlyReason: CodexDaemonRoute.readsOnlyReason)
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: daemon, reported: nil, support: probed))
    let lineage = facts(.paused(.providerWritesOff(.codex)), .codex, lineage: .readsOnly("x"))
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: lineage, reported: nil, support: probed))
  }

  /// ⟲ #87 gap 3: Claude still waits for a report. Its pane's own version is what its Relaunch uses.
  func testAClaudePaneStillNeedsAReport() {
    let cacheMiss = facts(.paused(.versionUnknown(.claude)))
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: cacheMiss, reported: nil, support: probed))
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: cacheMiss, reported: ReportedCLIVersion(provider: .claude, version: "unknown"), support: probed))
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: facts(.paused(.versionUnknown(.codex)), .codex), reported: nil, support: probed))
  }

  /// ⟲ A launch that had its writes needs none; nor does no launch, or a toggle off now.
  func testNothingElseNeedsARelaunch() {
    let reported = ReportedCLIVersion(provider: .codex, version: "0.164.0")
    let writesOff = facts(.paused(.providerWritesOff(.codex)), .codex)
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: facts(.allowed, .codex), reported: reported, support: probed))
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: nil, reported: reported, support: probed))
    XCTAssertFalse(VersionRelaunch.isNeeded(launch: writesOff, reported: reported, support: .automation(codexWritesEnabled: false)))
  }

  /// ⟲ CX6: Settings become the write gate in one place: Codex writes follow their setting, on any version it can read.
  func testTheSettingsBecomeTheGate() {
    let support = SignalSupport.automation(codexWritesEnabled: true)
    XCTAssertTrue(support.isCodexWriteEnabled)
    for version in ["0.161.0", "0.171.0", "0.999.0"] {
      XCTAssertTrue(support.writeGate(provider: .codex, version: version).isAllowed, version)
    }
    for version in ["2.1.293", "2.1.294", "2.1.311"] {
      XCTAssertTrue(support.writeGate(provider: .claude, version: version).isAllowed, version)
    }
    XCTAssertFalse(SignalSupport.automation(codexWritesEnabled: false).isCodexWriteEnabled)
  }

  // MARK: Per-agent automation use (MED-6)

  /// ⟲ review-anyver F1, mutant "the live pause is dropped": for the routes that end or move a session, the pane's live
  /// write pause makes its use reads only, in the pause's words — after the launch's own reasons, which stay first.
  func testThePanesLivePauseMakesItReadsOnly() {
    let changed = WritePause.contractChanged(.claude, version: "2.1.311", findings: ["Claude's Stop hook data has no prompt_id."])
    XCTAssertEqual(AgentAutomationUse.of(launch: facts(.allowed), offReason: nil, livePause: changed), .readsOnly(changed.text))
    XCTAssertEqual(
      AgentAutomationUse.of(launch: facts(.allowed), offReason: nil, livePause: .versionUnknown(.claude)),
      .readsOnly(WritePause.versionUnknown(.claude).text))
    XCTAssertEqual(AgentAutomationUse.of(launch: facts(.allowed), offReason: nil, livePause: nil), .full)
    XCTAssertEqual(AgentAutomationUse.of(launch: facts(.allowed), offReason: nil), .full)
    XCTAssertEqual(
      AgentAutomationUse.of(launch: facts(.allowed, lineage: .readsOnly("no history")), offReason: nil, livePause: changed),
      .readsOnly("no history"))
    XCTAssertEqual(
      AgentAutomationUse.of(launch: facts(.allowed), offReason: "Automation is off: x", livePause: changed),
      .off("Automation is off: x"))
    XCTAssertEqual(AgentAutomationUse.of(launch: nil, offReason: nil, livePause: changed), .off("This session started without automation."))
  }

  /// ⟲ An agent's use: off when automation is off or its pane started without it; reads only when its
  /// lineage can't be used, its journal refused the start, or its version may not be written; else full.
  func testAnAgentsUseFollowsItsLaunch() {
    XCTAssertEqual(AgentAutomationUse.of(launch: facts(.allowed), offReason: nil), .full)
    XCTAssertEqual(AgentAutomationUse.of(launch: facts(.allowed), offReason: "Automation is off: x"), .off("Automation is off: x"))
    XCTAssertEqual(AgentAutomationUse.of(launch: nil, offReason: nil), .off("This session started without automation."))
    XCTAssertEqual(
      AgentAutomationUse.of(launch: facts(.allowed, lineage: .readsOnly("no history")), offReason: nil),
      .readsOnly("no history"))
    XCTAssertEqual(
      AgentAutomationUse.of(launch: facts(.allowed).recordRefused(.missing), offReason: nil),
      .readsOnly(LineageProblem.missing.description))
    let pause = WritePause.versionUnknown(.claude)
    XCTAssertEqual(AgentAutomationUse.of(launch: facts(.paused(pause)), offReason: nil), .readsOnly(pause.text))
    XCTAssertFalse(AgentAutomationUse.readsOnly("x").allowsWrites)
    XCTAssertFalse(AgentAutomationUse.off("x").allowsWrites)
    XCTAssertTrue(AgentAutomationUse.full.allowsWrites)
    XCTAssertEqual(AgentAutomationUse.off("x").reason, "x")
    XCTAssertNil(AgentAutomationUse.full.reason)
  }
}
