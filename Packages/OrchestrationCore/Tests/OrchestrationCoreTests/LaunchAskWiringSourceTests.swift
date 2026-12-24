import Foundation
import XCTest

/// Review-ask MED a and MED b in the app: while the launch forms' ask shows, its fix is the one default
/// button (prominent, Return), Launch / Launch Agent drop the default action, and both stay off — a CLI
/// that is not ready must not start a second login outside the sign-in sessions. The App has no test
/// target, so pin the wiring in the source; `NewSessionDraft.holdsLaunch` and `AgentSheetPick.holdsLaunch`
/// carry the rule and are tested in SettingsCore. Line comments are removed first.
final class LaunchAskWiringSourceTests: XCTestCase {
  private static let app = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // OrchestrationCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // OrchestrationCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private func source(_ path: String) throws -> String {
    try String(contentsOf: Self.app.appendingPathComponent(path), encoding: .utf8)
      .components(separatedBy: "\n")
      .map { line in line.range(of: "//").map { String(line[..<$0.lowerBound]) } ?? line }
      .joined(separator: "\n")
  }

  /// ⟲ MED a: the ask's fix is prominent and takes Return — in a Relaunch's popover on the Agents sheet
  /// too, where it names its action to the relay (BUG-3) inside its `.disabled`, so a fix that is off
  /// names none.
  func testTheFixIsTheDefaultButton() throws {
    let ask = try source("Orchestration/ProviderAskView.swift")

    XCTAssertTrue(
      ask.contains(
        "Button(ask.fixTitle, action: onFix)\n          .buttonStyle(.borderedProminent)\n"
          + "          .keyboardShortcut(.defaultAction)\n          .popoverReturnAction(onFix)\n"
          + "          .help(ask.fixHelp)\n          .disabled(ask.fix == .signIn && !canSignIn)"))
  }

  /// ⟲ MED a + b in New Session: Launch drops Return while asking, and is off then.
  func testNewSessionLaunchWaitsForTheAsk() throws {
    let form = try source("Sessions/NewSessionForm.swift")
    let lane = try source("Sessions/SessionsLane.swift")

    XCTAssertTrue(
      form.contains("if isAsking {\n          launchButton\n        } else {\n          launchButton.keyboardShortcut(.defaultAction)\n        }"))
    XCTAssertTrue(form.contains("private var isAsking: Bool { kind == .agent && providerStart.isAsk }"))
    XCTAssertTrue(lane.contains("canLaunch: canLaunch, onLaunch: launchFromPopover)"))
    XCTAssertTrue(lane.contains("&& !draft.holdsLaunch"))
    XCTAssertTrue(lane.contains("private func launchFromPopover() {\n    guard canLaunch else { return }"))
  }

  /// ⟲ MED a + b in the Agents… sheet: Launch Agent drops Return while asking, and is off then.
  func testLaunchAgentWaitsForTheAsk() throws {
    let sheet = try source("Orchestration/AgentLaunchView.swift")

    XCTAssertTrue(
      sheet.contains(
        "if pick.holdsLaunch {\n        launchAgentButton\n      } else {\n        launchAgentButton.keyboardShortcut(.return, modifiers: [])\n      }"))
    XCTAssertTrue(
      sheet.contains(
        ".disabled(\n        folderBlockedReason != nil || launchBlockedReason != nil || pick.holdsLaunch || ownCopyLaunch.isBusy\n"
          + "          || folderLaunch.isBusy)"))
    XCTAssertTrue(sheet.contains("private func launch() {\n    guard !pick.holdsLaunch, startableSubscription() != nil else { return }"))
  }
}
