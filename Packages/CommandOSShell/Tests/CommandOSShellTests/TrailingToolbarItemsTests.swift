import AppKit
import Observation
import SwiftUI
import XCTest

@testable import CommandOSShell

/// QA B3 (2026-09-30): after ⌘W and Window ▸ CommandOS, the trailing items sat beside the title. A close
/// takes the split view's columns out of the toolbar and leaves the root's items; on the reopen,
/// SwiftUI took a flexible space the root still held for the sidebar's own, and none was left after the
/// title. The reopen itself needs the real window scene shown (the lane's probe drove the app's scene
/// with the Window Server's ordering calls dropped). This never-shown window cannot show B3: main's
/// structure (both spacers and Playbooks at the root) comes back right after the split view goes away
/// and back. So these tests pin the structure that keeps B3 away instead: the title menu brings no
/// flexible space, the root holds none while the columns are away, and the one flexible space comes
/// back right after the title. (The old title-menu spacers next to the detail column's fail here from
/// the first build: they sit in front of the sidebar button.)
@available(macOS 26, *)
@MainActor
final class TrailingToolbarItemsTests: XCTestCase {
  @Observable
  final class Stage {
    var hasColumns = true
  }

  private struct Sessions: View {
    var body: some View {
      Text("Sessions")
        .toolbar {
          ToolbarItem { Button("Agents", systemImage: "person.2") {} }
          ToolbarItem(placement: .primaryAction) { Button("New Session", systemImage: "plus") {} }
        }
    }
  }

  /// The app's window, reduced (`ContentView`): the title from the root, Playbooks from the detail's
  /// root, then Agents and New Session from a view inside the detail.
  private struct AppWindow: View {
    let stage: Stage

    var body: some View {
      Group {
        if stage.hasColumns {
          NavigationSplitView {
            Text("Files")
          } detail: {
            Sessions()
              .toolbar {
                TrailingToolbarItems {
                  ToolbarItem { Button("Playbooks", systemImage: "checklist") {} }
                }
              }
          }
        } else {
          // The window closed: the columns' items have left the toolbar.
          Color.clear
        }
      }
      .navigationTitle("qa-pb")
      .navigationSubtitle("/private/tmp/qa-scratch/qa-pb")
      .windowTitleMenuReplacesTitle()
      .toolbar {
        WindowTitleMenu(title: "qa-pb", subtitle: "/private/tmp/qa-scratch/qa-pb", help: "Switch project") {
          Button("qa-alpha") {}
        }
      }
    }
  }

  /// The toolbar in order: "FLEX", "SEP" (the sidebar's tracking separator), else the item's name.
  private func layout(_ harness: ToolbarHarness) -> [String] {
    harness.items.map { item in
      if item.itemIdentifier == .flexibleSpace { return "FLEX" }
      if item is NSTrackingSeparatorToolbarItem { return "SEP" }
      return item.label
    }
  }

  /// The sidebar's own flexible space and button, the title, ONE flexible space, then every trailing
  /// item, the last at the window's trailing edge.
  private func assertTrailingItemsPinned(_ harness: ToolbarHarness, _ moment: String) throws {
    XCTAssertEqual(
      layout(harness), ["FLEX", "Hide Sidebar", "SEP", "qa-pb", "FLEX", "Playbooks", "Agents", "New Session"],
      moment)
    let newSession = try XCTUnwrap(harness.item(labeled: "New Session"))
    let frame = try XCTUnwrap(harness.frameInToolbar(of: newSession), moment)
    XCTAssertGreaterThan(frame.maxX, harness.window.frame.width - 40, "\(moment): at the trailing edge")
  }

  func testTheTitleMenuBringsNoFlexibleSpace() {
    let harness = ToolbarHarness(
      Color.clear
        .windowTitleMenuReplacesTitle()
        .toolbar {
          WindowTitleMenu(title: "qa-pb", subtitle: "/private/tmp/qa-scratch/qa-pb", help: "Switch project") {
            Button("qa-alpha") {}
          }
        })
    defer { harness.close() }

    XCTAssertEqual(layout(harness), ["qa-pb"], "the title alone: no flexible space, no spacer item")
  }

  func testTheFlexibleSpaceLeavesAndComesBackWithTheDetailColumn() throws {
    let stage = Stage()
    let harness = ToolbarHarness(AppWindow(stage: stage))
    defer { harness.close() }
    try assertTrailingItemsPinned(harness, "first build")

    stage.hasColumns = false
    harness.settle()
    XCTAssertEqual(
      layout(harness), ["qa-pb"],
      "while the columns are away, the root holds no flexible space that the sidebar's could take")

    stage.hasColumns = true
    harness.settle()
    try assertTrailingItemsPinned(harness, "columns back")
  }
}

/// The app has no test target, so `ContentView`'s toolbar structure is pinned in its source
/// (`ToolbarSourcePin`). Every root-level `.toolbar` (the modifiers after the split view's two columns)
/// may build only the title and the waiting-elsewhere item, both beside the title: any other root item
/// or space ends up beside the title after a reopen (B3). A new one fails here; put it in
/// `TrailingToolbarItems` instead.
final class TrailingToolbarItemsSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CommandOSShellTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CommandOSShell
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  private func source(_ path: String) throws -> String {
    try String(contentsOf: Self.appSources.appendingPathComponent(path), encoding: .utf8)
  }

  private func trailingItems(ofContentView source: String) throws -> String {
    let code = ToolbarSourcePin.withoutComments(source)
    return try ToolbarSourcePin.block(
      after: "TrailingToolbarItems", in: try ToolbarSourcePin.block(after: "} detail: {", in: code))
  }

  func testTheTrailingItemsComeFromTheDetailColumn() throws {
    let trailing = try trailingItems(ofContentView: try source("ContentView.swift"))
    XCTAssertTrue(trailing.contains("PlaybooksToolbarButton("))
    XCTAssertTrue(trailing.contains("UsageToolbarButton("))
  }

  func testTheWindowsRootToolbarBuildsOnlyTheTitleItems() throws {
    XCTAssertEqual(
      try ToolbarSourcePin.rootToolbarProblems(ofContentView: try source("ContentView.swift")), [],
      "root toolbar content would sit beside the title after a reopen (B3); use TrailingToolbarItems")
  }

  /// MED-1 of B3's review: the Playbooks button is rebuilt on every project switch, so it keeps no state
  /// of its own. And it brings nothing forward for a notification click: the app does
  /// (`PlaybookNotificationRoute`). A reveal here too opened the window again on each switch while a
  /// click's request was pending, and again when a sheet went down.
  func testThePlaybooksButtonKeepsNoStateAndRevealsNothing() throws {
    XCTAssertTrue(try trailingItems(ofContentView: try source("ContentView.swift")).contains("PlaybooksToolbarButton()"))

    let button = try source("Playbooks/PlaybooksToolbarButton.swift")
    XCTAssertEqual(
      try ToolbarSourcePin.stateDeclarations(in: button), [],
      "the button is rebuilt on every project switch; its state would reset")
    XCTAssertFalse(
      ToolbarSourcePin.withoutComments(button).contains("runToReveal"),
      "a second reveal path: the app-level route already opens the window once per click")
  }
}

/// The pins' reading of the source, on a reduced `ContentView` (review 2 of B3: M1–M6). Harmless edits
/// pass; root content the pin cannot see as a title item fails.
final class ToolbarSourcePinTests: XCTestCase {
  private static let rootAnchor = "    .windowTitleMenuReplacesTitle()\n"
  private static let titleItems = "        WindowTitleMenu(title: title, subtitle: subtitle, help: \"Switch project\") {\n"

  private static let contentView = """
    struct ContentView: View {
      var body: some View {
        NavigationSplitView {
          sidebar
        } detail: {
          detail
            .toolbar {
              TrailingToolbarItems {
                ToolbarItem { PlaybooksToolbarButton() }
              }
            }
        }
        .windowTitleMenuReplacesTitle()
        .toolbar {
          if !waitingElsewhere.isEmpty {
            RemeasuredToolbarItem(key: waitingElsewhere.map(\\.id), placement: .navigation) {
              WaitingElsewhereMenu(projects: waitingElsewhere, waitingAgents: waitingAgents)
            }
          }
          if #available(macOS 26, *) {
            WindowTitleMenu(title: title, subtitle: subtitle, help: "Switch project") {
              ProjectMenu(waitingAgents: waitingAgents)
            }
          }
        }
      }
    }
    """

  private func problems(_ source: String) throws -> [String] {
    try ToolbarSourcePin.rootToolbarProblems(ofContentView: source)
  }

  private func replacing(_ target: String, with replacement: String) throws -> String {
    guard Self.contentView.contains(target) else { throw ToolbarSourcePin.SourceError(message: "no \(target) in the fixture") }
    return Self.contentView.replacingOccurrences(of: target, with: replacement)
  }

  func testTheReducedContentViewPasses() throws {
    XCTAssertEqual(try problems(Self.contentView), [])
  }

  func testOtherToolbarModifiersAtTheRootPass() throws {
    let source = try replacing(
      Self.rootAnchor,
      with: Self.rootAnchor + "    .toolbarBackgroundVisibility(.automatic, for: .windowToolbar)\n"
        + "    .toolbar(removing: .sidebarToggle)\n")  // M1
    XCTAssertEqual(try problems(source), [])
  }

  func testCommentsNamingToolbarsOrTypesPass() throws {
    let source = try replacing(
      Self.rootAnchor,
      with: "    // The `.toolbar` below holds only the title items, never a ToolbarItem { … }.\n"  // M2
        + "    /* .toolbar { ToolbarItem { Button(\"x\") {} } } */\n" + Self.rootAnchor)
    XCTAssertEqual(try problems(source), [])
  }

  func testTheFullPlacementSpellingPasses() throws {
    let source = try replacing("placement: .navigation)", with: "placement: ToolbarItemPlacement.navigation)")  // M6
    XCTAssertEqual(try problems(source), [])
  }

  func testRootContentBuiltElsewhereFails() throws {
    for reference in ["rootExtras", "self.rootExtras", "extras()"] {  // M4
      let source = try replacing("      if #available(macOS 26, *) {\n", with: "      \(reference)\n      if #available(macOS 26, *) {\n")
      XCTAssertEqual(try problems(source), ["holds \(reference), content built elsewhere"], reference)
    }
  }

  func testRootItemsFail() throws {
    XCTAssertEqual(
      try problems(try replacing(Self.titleItems, with: "        ToolbarItem { Button(\"Extra\") {} }\n" + Self.titleItems)),  // M5
      ["builds [\"Button\", \"ToolbarItem\"]"])
    XCTAssertEqual(
      try problems(try replacing(Self.rootAnchor, with: Self.rootAnchor + "    .toolbar { ToolbarSpacer(.flexible) }\n")),
      ["builds [\"ToolbarSpacer\"]"], "a second root .toolbar")
    XCTAssertEqual(
      try problems(try replacing("placement: .navigation)", with: ")")).count, 1, "a keyed item away from the title")
  }

  func testStateIsADeclarationNotAWord() throws {
    let documented = "/// No @State here: the item is rebuilt.\nstruct Button: View {\n  let title = \"@State\"\n}\n"  // M3
    XCTAssertEqual(try ToolbarSourcePin.stateDeclarations(in: documented), [])
    let declared = "struct Button: View {\n  @State private var reveal = 0\n  @StateObject var model = Model()\n}\n"
    XCTAssertEqual(
      try ToolbarSourcePin.stateDeclarations(in: declared), ["@State private var reveal", "@StateObject var model"])
  }
}
