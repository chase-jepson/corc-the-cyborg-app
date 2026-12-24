import XCTest
@testable import SessionAllocation

/// Plan S4 #4 (gate A2, PF3, fold A, A20): Claude resumes through its own auto-continue setting, which
/// CommandOS never sets; known off, not offered or disabled → Claude waits at its limit screen.
/// CommandOS never types into a Claude pane after a limit. Codex's typed "continue" stays off until
/// `codexWritesEnabled`.
final class ResumeOwnerTests: XCTestCase {
  /// ⟲ Claude resumes itself unless its setting is known off, not offered, or a disabled notice says
  /// so; then it waits at its limit screen.
  func testClaudeResumesItselfUnlessItsSettingIsKnownOff() {
    func claude(
      _ setting: ClaudeAutoContinueSetting = .notKnownOff, _ notice: ClaudeAutoResumeNotice? = nil
    ) -> ResumeOwner {
      ResumeCapabilities(claudeAutoContinue: setting)
        .resumeOwner(for: .claude, policy: .waitAndResume, lastClaudeNotice: notice)
    }
    XCTAssertEqual(claude(), .claudeAutoContinue)
    XCTAssertEqual(claude(.notKnownOff, .fired), .claudeAutoContinue)
    XCTAssertEqual(claude(.notKnownOff, .stale), .claudeAutoContinue)
    XCTAssertEqual(claude(.notKnownOff, .disabled), .limitScreen)
    XCTAssertEqual(claude(.knownOff), .limitScreen)
    XCTAssertEqual(claude(.notOffered), .limitScreen)
  }

  /// ⟲ I14: CommandOS never types into Claude, whatever its setting, its notices, or Codex's flag.
  func testClaudeIsNeverTypedInto() {
    for setting in ClaudeAutoContinueSetting.allCases {
      for notice in [nil] + ClaudeAutoResumeNotice.allCases.map(Optional.some) {
        for policy in LimitPolicy.allCases {
          let caps = ResumeCapabilities(claudeAutoContinue: setting, codexWritesEnabled: true, codexLimitContinue: true)
          XCTAssertNotEqual(caps.resumeOwner(for: .claude, policy: policy, lastClaudeNotice: notice), .typedContinue)
        }
      }
    }
  }

  /// ⟲ Codex's typed "continue" is off by default (C0b not passed); the owner resumes.
  func testCodexTypedContinueIsOffUntilEnabled() {
    XCTAssertEqual(ResumeCapabilities().resumeOwner(for: .codex, policy: .waitAndResume), .owner)
    let enabled = ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true)
    XCTAssertEqual(enabled.resumeOwner(for: .codex, policy: .waitAndResume), .typedContinue)
  }

  /// ⟲ A2, D1: writes on and the limit continue's own switch off (its default) give the owner, under every policy.
  /// The switch alone, with writes off, gives the owner too.
  func testWritesOnAndTheSwitchOffGiveTheOwner() {
    let writesOnly = ResumeCapabilities(codexWritesEnabled: true)
    XCTAssertFalse(writesOnly.codexLimitContinue, "off by default")
    let switchOnly = ResumeCapabilities(codexWritesEnabled: false, codexLimitContinue: true)
    for policy in LimitPolicy.allCases {
      XCTAssertEqual(writesOnly.resumeOwner(for: .codex, policy: policy), .owner, "\(policy)")
      XCTAssertEqual(switchOnly.resumeOwner(for: .codex, policy: policy), .owner, "\(policy)")
    }
  }

  /// ⟲ corc3 (F2): Ask me types nothing — a Codex session waits for its owner even with the flag on;
  /// Claude's own setting still decides for Claude.
  func testAskMeTypesNothing() {
    let caps = ResumeCapabilities(codexWritesEnabled: true, codexLimitContinue: true)
    XCTAssertEqual(caps.resumeOwner(for: .codex, policy: .ask), .owner)
    XCTAssertEqual(caps.resumeOwner(for: .codex, policy: .keepWorking), .typedContinue)
    XCTAssertEqual(caps.resumeOwner(for: .claude, policy: .ask), .claudeAutoContinue)
  }

  /// Review F8: a hook's `notification_type` names the notice; any other type is none.
  func testNoticesDecodeFromTheirWireNames() {
    XCTAssertEqual(ClaudeAutoResumeNotice(notificationType: "quota_auto_resume_fired"), .fired)
    XCTAssertEqual(ClaudeAutoResumeNotice(notificationType: "quota_auto_resume_stale"), .stale)
    XCTAssertEqual(ClaudeAutoResumeNotice(notificationType: "quota_auto_resume_disabled"), .disabled)
    XCTAssertNil(ClaudeAutoResumeNotice(notificationType: "idle_prompt"))
    XCTAssertNil(ClaudeAutoResumeNotice(notificationType: "fired"))
  }

  /// Review F8: the types S1 adopts survive a JSON round trip.
  func testTheSharedTypesAreCodable() throws {
    let hit = UsageLimitHit(
      subscription: .claudeWork, window: .modelBucket("opus"), resetsAt: LimitFixtures.t0, observedAt: LimitFixtures.t0)
    XCTAssertEqual(try JSONDecoder().decode(UsageLimitHit.self, from: JSONEncoder().encode(hit)), hit)
    let notice = ClaudeAutoResumeNotice.disabled
    XCTAssertEqual(try JSONDecoder().decode(ClaudeAutoResumeNotice.self, from: JSONEncoder().encode(notice)), notice)
  }
}
