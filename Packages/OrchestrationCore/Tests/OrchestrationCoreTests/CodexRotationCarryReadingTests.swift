import AgentSignalsCore
import AgentStateCore
import Foundation
import SessionAllocation
import SessionRotation
import XCTest
@testable import OrchestrationCore

/// CX8, round 2: what one Codex pane's reading gives its rotation: its sub-agents, its model and effort, and a launch that keeps them.
final class CodexRotationCarryReadingTests: XCTestCase {
  private let agent = AgentRef(agentID: AgentID(), generation: .first)

  private func pane(
    provider: Provider = .codex, holds: [InjectionHold] = [], dependents: SessionDependents = .none,
    codexSession: CodexSessionSettings = CodexSessionSettings(), session: ClaudeSessionSettings = ClaudeSessionSettings(),
    isDoubtDue: Bool = false, isDoubtLetGo: Bool = false
  ) -> RotationPaneReading {
    RotationPaneReading(
      agent: agent, provider: provider, state: .atPrompt(since: Date(timeIntervalSince1970: 1_800_000_000)), holds: holds,
      reading: ContextReading(
        provider: provider, generation: nil, label: .unavailable, usedPercent: nil, usedTokens: nil, windowTokens: nil,
        observedAt: nil, source: .none, reason: "No reading yet."),
      lastCleanTurnEndAt: nil, isTurnOpen: false, dependents: dependents, session: session, codexSession: codexSession,
      isSubAgentDoubtDue: isDoubtDue, isSubAgentDoubtLetGo: isDoubtLetGo)
  }

  private func observation(_ pane: RotationPaneReading) -> RotationObservation {
    RotationObservationMaker.observation(
      pane, work: .none, protectedOperations: [], owner: nil, settings: RotationTrigger(), isOptedOut: false)
  }

  /// ⟲ Chase, 2026-11-05: 30 quiet minutes on, a doubt no longer holds the rotation, also one that has stood long enough to ask; the verdict holds nothing of it, so the pane is at its prompt. The run hears
  /// how many it goes past. One known to run still holds. Mutants: the maker keeps it, or says none.
  func testALetGoDoubtHoldsNoRotation() {
    let doubt = SessionDependents(subAgents: 0, unclearSubAgents: 2)
    let quiet = observation(pane(dependents: doubt, isDoubtDue: true, isDoubtLetGo: true))
    XCTAssertEqual(quiet.dependents, .none)
    XCTAssertEqual(quiet.subAgentDoubtsLetGo, 2)
    XCTAssertEqual(quiet.input, .atPrompt)

    let known = SessionDependents(subAgents: 1, unclearSubAgents: 1)
    let running = observation(pane(dependents: known, isDoubtDue: true, isDoubtLetGo: true))
    XCTAssertEqual(running.dependents, SessionDependents(subAgents: 1), "one known to run still holds")

    let asked = observation(pane(dependents: doubt, isDoubtDue: true))
    XCTAssertEqual(asked.dependents, doubt, "before the quiet it asks, as it did")
    XCTAssertEqual(asked.subAgentDoubtsLetGo, 0)
  }

  /// ⟲ Mutant: Codex's dependents left at none. One that runs reaches the policy, and the pane still reads busy for a typed line (M3).
  func testASubAgentThatRunsReachesThePolicyAndReadsBusy() {
    let running = pane(holds: [.codexSubAgentRunning], dependents: SessionDependents(subAgents: 1))
    XCTAssertEqual(observation(running).dependents, SessionDependents(subAgents: 1))
    XCTAssertEqual(observation(running).input, .idleHold(InjectionHold.codexSubAgentRunning.text))
  }

  /// ⟲ A young doubt is a wait in the verdict's words, with no banner (N8). One that has stood is the policy's: a banner with Rotate Anyway, and
  /// nothing here to keep the handoff request from its safe point once that click came.
  func testADoubtWaitsThenAsks() {
    let unclear = SessionDependents(unclearSubAgents: 1)
    let young = observation(pane(holds: [.codexSubAgentUnclear], dependents: unclear))
    XCTAssertEqual(young.dependents, SessionDependents.none)
    XCTAssertEqual(young.input, .idleHold(InjectionHold.codexSubAgentUnclear.text))
    let stood = observation(pane(holds: [.codexSubAgentUnclear], dependents: unclear, isDoubtDue: true))
    XCTAssertEqual(stood.dependents, unclear)
    XCTAssertEqual(stood.input, .atPrompt)
    let withOthers = observation(pane(holds: [.codexSubAgentUnclear, .pasteModeOff], dependents: unclear, isDoubtDue: true))
    XCTAssertEqual(withOthers.input, .idleHold(InjectionHold.pasteModeOff.text), "only that hold goes")
  }

  /// ⟲ Mutant: carried effort dropped. Model and effort reach the observation. Claude's stays what it was.
  func testTheFreshSessionKeepsTheModelAndEffort() {
    let codex = pane(codexSession: CodexSessionSettings(model: "gpt-6-sol", effort: "high"))
    XCTAssertEqual(RotationObservationMaker.carried(codex), CarriedSession(model: "gpt-6-sol", effort: "high"))
    let claude = pane(provider: .claude, codexSession: CodexSessionSettings(model: "gpt-6-sol", effort: "high"), session: ClaudeSessionSettings(permissionMode: "plan"))
    XCTAssertEqual(RotationObservationMaker.carried(claude), CarriedSession(permissionMode: "plan"))
  }

  /// ⟲ The review's M6: `withoutUnclear` is Claude's guard too. A young doubt takes itself out and nothing else: all four kinds still hold, on either provider.
  func testAYoungDoubtLeavesEveryOtherDependentHolding() {
    let all = SessionDependents(teammates: 1, subAgents: 2, backgroundTasks: 3, scheduledTasks: 4, unclearSubAgents: 5)
    let kept = SessionDependents(teammates: 1, subAgents: 2, backgroundTasks: 3, scheduledTasks: 4)
    for provider in [Provider.claude, .codex] {
      XCTAssertEqual(observation(pane(provider: provider, dependents: all)).dependents, kept, "\(provider)")
      XCTAssertEqual(observation(pane(provider: provider, dependents: all, isDoubtDue: true)).dependents, all, "\(provider)")
    }
  }

  /// ⟲ Mutant: the mode dropped in the maker. It reaches the observation.
  func testTheFreshSessionKeepsThePermissionMode() {
    let mode = CodexPermissions(approvalPolicy: "never", sandboxMode: "workspace-write")
    let codex = pane(codexSession: CodexSessionSettings(model: "gpt-6-sol", effort: "high", permissions: mode))
    XCTAssertEqual(RotationObservationMaker.carried(codex), CarriedSession(model: "gpt-6-sol", effort: "high", codexPermissions: mode))
    let claude = pane(provider: .claude, codexSession: CodexSessionSettings(permissions: mode), session: ClaudeSessionSettings(permissionMode: "plan"))
    XCTAssertEqual(RotationObservationMaker.carried(claude), CarriedSession(permissionMode: "plan"))
  }

  /// ⟲ Mutant: Plan mode dropped in the maker. It reaches the observation, for a Codex session only.
  func testPlanModeReachesTheObservation() {
    let plan = pane(codexSession: CodexSessionSettings(isPlanMode: true))
    XCTAssertTrue(RotationObservationMaker.carried(plan).isPlanMode)
    XCTAssertFalse(RotationObservationMaker.carried(pane()).isPlanMode)
    XCTAssertFalse(RotationObservationMaker.carried(pane(provider: .claude, codexSession: CodexSessionSettings(isPlanMode: true))).isPlanMode)
  }

  /// ⟲ Mutants: the row's note not asked (CX8h, F5), or folded into the record's word (CX8j). Plan mode by Shift-Tab writes no record until the next turn, and the status row says so. The two reach the coordinator apart, as only the row may latch in a run. Claude's panes ask neither.
  func testTheRowsPlanNoteReachesTheObservationApartFromTheRecord() {
    let shown = { (pane: RotationPaneReading, isShown: Bool) in
      RotationPaneReading(
        agent: pane.agent, provider: pane.provider, state: pane.state, holds: pane.holds, reading: pane.reading, lastCleanTurnEndAt: pane.lastCleanTurnEndAt, isTurnOpen: pane.isTurnOpen,
        dependents: pane.dependents, codexSession: pane.codexSession, isPlanModeShown: isShown)
    }
    XCTAssertEqual(RotationObservationMaker.carried(shown(pane(), true)), CarriedSession(isPlanModeShown: true))
    XCTAssertEqual(RotationObservationMaker.carried(shown(pane(), false)), CarriedSession())
    XCTAssertEqual(RotationObservationMaker.carried(shown(pane(codexSession: CodexSessionSettings(isPlanMode: true)), false)), CarriedSession(isPlanMode: true), "a record with no note")
    XCTAssertEqual(RotationObservationMaker.carried(shown(pane(provider: .claude), true)), CarriedSession())
  }

  private let resolver = AgentLaunchResolver(
    toolchain: AgentToolchain(
      claudeExecutablePath: "/private/tmp/fixtures/claude",
      claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal"],
      codexExecutablePath: "/private/tmp/fixtures/codex",
      codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-home-personal"]))

  /// A fresh session's launch: its kickoff last, after `--`.
  private func launchArguments(
    _ subscription: Subscription, effort: String? = "high", permissions: CodexPermissions? = nil
  ) throws -> [String] {
    let automation = AutomationLaunchArguments(
      agent: agent, helperPath: "/private/tmp/fixtures/helper", dataRoot: "/private/tmp/fixtures/data", socketPath: "/private/tmp/fixtures/socket",
      parts: .init(hooks: false, statusLine: false, messages: false, writes: true, codexNotices: false), kickoff: "Corc handoff: read this.")
    return try resolver.resolve(
      subscription: subscription, model: "gpt-6-luna", projectDirectory: "/private/tmp/project", banners: .untouched, automation: automation,
      codexEffort: effort, codexPermissions: permissions
    ).arguments
  }

  /// ⟲ The review's M5, and F5: a mutant drops either from the launch. They reach argv as `-c` pairs before `--`, so Codex reads them as settings, never as the prompt.
  func testTheCarriedSettingsReachArgvBeforeTheKickoff() throws {
    let arguments = try launchArguments(.codexPersonal, permissions: CodexPermissions(approvalPolicy: "never", sandboxMode: "workspace-write"))
    let end = try XCTUnwrap(arguments.firstIndex(of: "--"))
    XCTAssertEqual(arguments.last, "Corc handoff: read this.")
    for pair in [#"model_reasoning_effort="high""#, #"approval_policy="never""#, #"sandbox_mode="workspace-write""#] {
      let at = try XCTUnwrap(arguments.firstIndex(of: pair), pair)
      XCTAssertEqual(arguments[at - 1], "-c", pair)
      XCTAssertLessThan(at, end, pair)
    }
  }

  /// ⟲ Mutant: the word check off at the launch. A word the CLI refuses would stop the launch: 0.166.0 exits on `approval_policy = "untrusted"`.
  func testOnlyTheExactWordsReachTheLaunch() {
    XCTAssertEqual(
      AgentLaunchResolver.codexPermissionArguments(CodexPermissions(approvalPolicy: "on-request", sandboxMode: "read-only")),
      ["-c", #"approval_policy="on-request""#, "-c", #"sandbox_mode="read-only""#])
    XCTAssertEqual(AgentLaunchResolver.codexPermissionArguments(CodexPermissions(sandboxMode: "danger-full-access")), ["-c", #"sandbox_mode="danger-full-access""#])
    XCTAssertEqual(AgentLaunchResolver.codexPermissionArguments(CodexPermissions(approvalPolicy: "never")), ["-c", #"approval_policy="never""#])
    XCTAssertEqual(AgentLaunchResolver.codexPermissionArguments(CodexPermissions(approvalPolicy: "untrusted", sandboxMode: "x\"y")), [])
    XCTAssertEqual(AgentLaunchResolver.codexPermissionArguments(nil), [])
  }

  /// ⟲ A Claude launch takes none of it. A Codex launch with nothing carried is as before.
  func testNoOtherLaunchTakesThem() throws {
    let mode = CodexPermissions(approvalPolicy: "never", sandboxMode: "danger-full-access")
    let claude = try launchArguments(.claudePersonal, permissions: mode)
    for word in ["approval_policy", "sandbox_mode", "model_reasoning_effort"] {
      XCTAssertFalse(claude.contains { $0.contains(word) }, word)
    }
    let plain = try launchArguments(.codexPersonal, effort: nil, permissions: nil)
    for word in ["approval_policy", "sandbox_mode", "model_reasoning_effort"] {
      XCTAssertFalse(plain.contains { $0.contains(word) }, word)
    }
  }

  /// ⟲ Only a plain lowercase word reaches the launch: it came from a file.
  func testTheEffortArgumentTakesOnlyAPlainWord() {
    XCTAssertEqual(AgentLaunchResolver.codexEffortArguments("high"), ["-c", #"model_reasoning_effort="high""#])
    XCTAssertEqual(AgentLaunchResolver.codexEffortArguments("x-high_2"), ["-c", #"model_reasoning_effort="x-high_2""#])
    for bad in [nil, "", "High", "a\"b", "a b", "--x", "-x", "a=b", String(repeating: "a", count: 33)] as [String?] {
      XCTAssertEqual(AgentLaunchResolver.codexEffortArguments(bad), [], "\(String(describing: bad))")
    }
  }
}
