import Foundation
@testable import OrchestrationCore
import SessionAllocation
import XCTest

/// R10 (Chase, 2026-10-02): every Codex session CommandOS starts — a new one, a relaunch (resume), an
/// Own copy, with or without `--no-daemon` — starts with Codex's update check off, so its "Update
/// available" dialog never takes the first keys typed into the pane. The key is the playbook audit's own
/// (`check_for_update_on_startup=false`); `codex resume --help` (0.157.1) lists `-c` too.
final class CodexUpdateCheckLaunchTests: XCTestCase {
  private let toolchain = AgentToolchain(
    claudeExecutablePath: "/private/tmp/fixtures/claude",
    claudeConfigDirByWorkspace: [.personal: "/private/tmp/fixtures/claude-personal"],
    codexExecutablePath: "/private/tmp/fixtures/codex",
    codexHomeByWorkspace: [.personal: "/private/tmp/fixtures/codex-home-personal"])

  private static let updateCheckOff = ["-c", "check_for_update_on_startup=false"]

  private func arguments(
    _ subscription: Subscription, _ conversation: AgentConversationLaunch?, withoutDaemon: Bool = false,
    ownCopy: Bool = false
  ) throws -> [String] {
    try AgentLaunchResolver(toolchain: toolchain).resolve(
      subscription: subscription, model: "gpt-6-sol", projectDirectory: "/private/tmp/project",
      conversation: conversation, setsWorkingDirectory: ownCopy, codexWithoutDaemon: withoutDaemon,
      banners: .untouched, automation: nil
    ).arguments
  }

  /// How many times `pair` appears in `arguments` as two neighbors.
  private func count(_ pair: [String], in arguments: [String]) -> Int {
    guard arguments.count >= 2 else { return 0 }
    return (0..<(arguments.count - 1)).filter { Array(arguments[$0...$0 + 1]) == pair }.count
  }

  /// ⟲ Each kind of Codex launch turns the check off exactly once, as one `-c key=value` pair.
  func testEveryCodexLaunchTurnsTheUpdateCheckOffOnce() throws {
    let conversations: [AgentConversationLaunch?] = [
      .new(sessionID: UUID()), .resume(sessionID: "01a0d3ee-8ee7-7000-8000-000000000012"), nil,
    ]
    for conversation in conversations {
      for withoutDaemon in [false, true] {
        for ownCopy in [false, true] {
          let arguments = try arguments(.codexPersonal, conversation, withoutDaemon: withoutDaemon, ownCopy: ownCopy)
          let launch = "\(String(describing: conversation)) withoutDaemon=\(withoutDaemon) ownCopy=\(ownCopy)"
          XCTAssertEqual(count(Self.updateCheckOff, in: arguments), 1, launch)
          XCTAssertEqual(arguments.filter { $0 == "-c" }.count, 1, "no other setting is overridden: \(launch)")
        }
      }
    }
  }

  /// ⟲ A relaunch passes it after `resume <id>`, where `codex resume` reads its own `-c` options.
  func testTheResumeSubcommandStaysFirst() throws {
    let arguments = try arguments(.codexPersonal, .resume(sessionID: "abc"), withoutDaemon: true)
    XCTAssertEqual(Array(arguments.prefix(2)), ["resume", "abc"])
  }

  /// ⟲ It is a Codex setting: a Claude launch never gets it.
  func testClaudeLaunchesNeverGetIt() throws {
    for conversation: AgentConversationLaunch? in [.new(sessionID: UUID()), .resume(sessionID: "abc"), nil] {
      XCTAssertFalse(try arguments(.claudePersonal, conversation).contains("check_for_update_on_startup=false"))
    }
  }
}
