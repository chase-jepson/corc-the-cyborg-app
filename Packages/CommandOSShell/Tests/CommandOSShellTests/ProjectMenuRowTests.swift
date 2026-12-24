import AppKit
import SwiftUI
import XCTest

@testable import CommandOSShell

/// QA pass 5 B2: a recent project with a dot read as "Unsaved changes" or "An agent is waiting on you"
/// in the open title menu, and the project's name was lost: the dot's accessibility label became the
/// item's title. The row is named by the project; the mark's words are its help.
///
/// Off screen, SwiftUI builds the same items two ways this reads: as an AppKit menu (`NSHostingMenu`,
/// the bridge a SwiftUI menu goes through) and as the title menu's accessibility tree. The live popup
/// itself opens only on screen, so the lost name is a headed check; these pin that the name is the
/// title and the mark's words are the help, in both.
@available(macOS 26, *)
@MainActor
final class ProjectMenuRowTests: XCTestCase {
  /// SwiftUI builds a toolbar's accessibility only in a launched app (`CountLabelStyleTests`).
  override func setUp() async throws {
    try await super.setUp()
    NSApplication.shared.setActivationPolicy(.prohibited)
    NSApplication.shared.finishLaunching()
  }

  private static let unsaved = ProjectMenuMark(waitingAgents: 0, hasUnsavedEdits: true)
  private static let waiting = ProjectMenuMark(waitingAgents: 2, hasUnsavedEdits: true)

  private struct Rows: View {
    var body: some View {
      ProjectMenuRow(title: "qa-alpha", mark: ProjectMenuRowTests.unsaved, isOn: .constant(false))
      ProjectMenuRow(title: "qa-beta", mark: ProjectMenuRowTests.waiting, isOn: .constant(true))
      ProjectMenuRow(title: "qa-gamma", mark: nil, isOn: .constant(false))
    }
  }

  func testEachMenuItemIsNamedByItsProjectWithTheMarkAsItsHelp() {
    let menu = NSHostingMenu(rootView: Rows())
    menu.update()

    XCTAssertEqual(menu.items.map(\.title), ["qa-alpha", "qa-beta", "qa-gamma"])
    XCTAssertEqual(
      menu.items.map { $0.accessibilityAttributeValue(.title) as? String }, ["qa-alpha", "qa-beta", "qa-gamma"])
    XCTAssertEqual(
      menu.items.map(\.toolTip),
      [
        "This project's tabs have unsaved changes.",
        "2 agents are waiting on you. This project's tabs have unsaved changes.", "",
      ])
    XCTAssertEqual(menu.items.map(\.state), [.off, .on, .off])
    XCTAssertEqual(menu.items.map { $0.image != nil }, [true, true, false], "the dots still show")
    XCTAssertEqual(menu.items.compactMap { $0.image?.accessibilityDescription }, [], "the dots have no words of their own")
  }

  private struct Window: View {
    var body: some View {
      NavigationSplitView { Text("Files") } detail: { Text("Sessions") }
        .navigationTitle("qa-beta")
        .windowTitleMenuReplacesTitle()
        .toolbar {
          WindowTitleMenu(title: "qa-beta", subtitle: "/private/tmp/qa-beta", help: "Switch project") { Rows() }
        }
    }
  }

  /// VoiceOver on the title menu: each project is a checkbox named by the project, with the mark's
  /// words as its help.
  func testVoiceOverReadsTheProjectThenWhatTheMarkMeans() throws {
    let harness = ToolbarHarness(Window())
    defer { harness.close() }

    let item = try XCTUnwrap(harness.item(labeled: "qa-beta"))
    let rows = AXTree.elements(of: try XCTUnwrap(item.view)).filter { $0.role == "AXCheckBox" }
    XCTAssertEqual(rows.map(\.label), ["qa-alpha", "qa-beta", "qa-gamma"])
    XCTAssertEqual(
      rows.map(\.help),
      [
        "This project's tabs have unsaved changes.",
        "2 agents are waiting on you. This project's tabs have unsaved changes.", "",
      ])
  }
}
