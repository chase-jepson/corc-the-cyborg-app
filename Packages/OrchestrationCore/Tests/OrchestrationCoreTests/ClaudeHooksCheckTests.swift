import AgentSignalsCore
import Foundation
@testable import OrchestrationCore
import XCTest

/// V1h delta 4 (Claude Code 2.1.295, V1d): `disableAllHooks: true` in the user's, the project's or the
/// local settings turns off every hook — CommandOS's too — and its status line, with no message. The pane
/// then says why automation is off there; CommandOS never turns the user's hooks back on (Q77 default).
final class ClaudeHooksCheckTests: XCTestCase {
  private let folder = "/private/tmp/project"
  private let account = "/private/tmp/claude-personal"
  private var local: String { "\(folder)/.claude/settings.local.json" }
  private var project: String { "\(folder)/.claude/settings.json" }
  private var user: String { "\(account)/settings.json" }
  private var managed: String { ClaudeManagedSettings.settingsPath }
  private let dropIns = ClaudeManagedSettings.dropInFolder

  private func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

  private func check(_ files: [String: Data], dropIns names: [String] = []) -> ClaudeHooksCheck {
    ClaudeHooksCheck.check(
      launchDirectory: folder, accountConfigDirectory: account, read: { files[$0] },
      list: { [dropIns] path in path == dropIns ? names : nil }, user: "owner")
  }

  /// ⟲ The V1d rows: `disableAllHooks: true` in the user's, the project's or the local file turns them off.
  func testDisableAllHooksInAnySettingsFileTurnsThemOff() {
    for path in [user, project, local] {
      XCTAssertEqual(check([path: json(["disableAllHooks": true])]), .off(ClaudeHooksCheck.disabledNote), path)
    }
    XCTAssertEqual(check([:]), .on)
    XCTAssertEqual(check([user: json(["theme": "dark"])]), .on)
  }

  /// ⟲ The highest file that sets it decides: the local `false` turns the user's `true` back on.
  func testTheHighestFileThatSetsItDecides() {
    XCTAssertEqual(check([user: json(["disableAllHooks": true]), local: json(["disableAllHooks": false])]), .on)
    XCTAssertEqual(
      check([user: json(["disableAllHooks": false]), project: json(["disableAllHooks": true])]),
      .off(ClaudeHooksCheck.disabledNote))
  }

  /// Only a boolean counts (Claude's schema refuses anything else); `allowManagedHooksOnly` outside the
  /// policy is ignored (V1d row `user-managedonly`).
  func testOnlyABooleanAndOnlyThePolicysManagedOnlyCount() {
    XCTAssertEqual(check([user: json(["disableAllHooks": 1])]), .on)
    XCTAssertEqual(check([user: json(["disableAllHooks": "true"])]), .on)
    XCTAssertEqual(check([user: json(["allowManagedHooksOnly": true])]), .on)
  }

  /// ⟲ The policy beats every file: its `disableAllHooks`, or its `allowManagedHooksOnly`, turns ours
  /// off whatever the files say — a drop-in alone too.
  func testThePolicyBeatsEveryFile() {
    let localOn = [local: json(["disableAllHooks": false])]
    XCTAssertEqual(check(localOn.merging([managed: json(["disableAllHooks": true])]) { $1 }), .off(ClaudeHooksCheck.disabledNote))
    XCTAssertEqual(
      check(localOn.merging([managed: json(["allowManagedHooksOnly": true])]) { $1 }), .off(ClaudeHooksCheck.managedOnlyNote))
    XCTAssertEqual(
      check(localOn.merging(["\(dropIns)/hooks.json": json(["disableAllHooks": true])]) { $1 }, dropIns: ["hooks.json"]),
      .off(ClaudeHooksCheck.disabledNote))
  }

  // MARK: The pane

  /// ⟲ The note is the pane's banner: alone, with no button; with a pause after it, the note first.
  func testThePaneSaysWhyItsAutomationIsOff() throws {
    let note = try XCTUnwrap(ClaudeHooksCheck.off(ClaudeHooksCheck.disabledNote).note)
    XCTAssertEqual(note, "Claude's hooks are off for this folder (disableAllHooks), so Corc automation is off in this pane.")
    let alone = try XCTUnwrap(PausedVersionBanner.banner(notice: nil, needsRelaunch: true, hooksOff: note))
    XCTAssertEqual(alone.source, .pausedVersion)
    XCTAssertEqual(alone.tone, .warning)
    XCTAssertEqual(alone.text, note)
    XCTAssertEqual(alone.buttons, [])

    let gate = SignalSupport(isCodexWriteEnabled: true).writeGate(provider: .codex, version: "0..162")
    let paused = try XCTUnwrap(PausedVersionNotice(gate, provider: .codex))
    let both = try XCTUnwrap(PausedVersionBanner.banner(notice: paused, needsRelaunch: false, hooksOff: note))
    XCTAssertEqual(both.text, "\(note) \(paused.text)")
    XCTAssertEqual(both.buttons, [])
    XCTAssertNil(ClaudeHooksCheck.on.note)
    XCTAssertNil(ClaudeHooksCheck.unknown.note)
  }

  /// ⟲ The launch lookups keep the answer per account and launch folder, as they keep the status line.
  func testTheLaunchLookupsKeepTheAnswer() {
    let lookups = AgentLaunchLookups(
      claudeServer: { _ in .none }, claudeStatusLine: { _ in .none }, codexServer: { _ in .none },
      claudeHooks: { [folder] key in key.launchDirectory == folder ? .off(ClaudeHooksCheck.disabledNote) : .on },
      startThread: { $0() })
    XCTAssertEqual(lookups.claudeHooks(account: account, launchDirectory: folder, waitingUpTo: nil), .unknown, "not read yet")
    lookups.warm(claudeAccounts: [account], launchDirectories: [folder, "/private/tmp/other"])
    XCTAssertEqual(lookups.claudeHooks(account: account, launchDirectory: folder, waitingUpTo: nil), .off(ClaudeHooksCheck.disabledNote))
    XCTAssertEqual(lookups.claudeHooks(account: account, launchDirectory: "/private/tmp/other", waitingUpTo: nil), .on)
  }
}
