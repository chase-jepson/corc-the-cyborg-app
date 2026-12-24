import AppKit
import Observation
import SwiftUI
import XCTest

@testable import CommandOSShell

/// QA F5 (2026-09-30): clicking the window title (the project name) never opened the project menu.
/// Hosted in a titled window that is never shown, with SwiftUI filling its toolbar and title.
@available(macOS 26, *)
@MainActor
final class WindowTitleMenuTests: XCTestCase {
  @Observable
  final class Project {
    var name = "qa-beta"
    var folder = "/private/tmp/qa-scratch/qa-beta"
  }

  private struct Projects: View {
    var body: some View {
      Button("qa-alpha") {}
      Button("qa-beta") {}
      Divider()
      Button("Open Project…") {}
    }
  }

  /// The app's window, reduced: a split view titled by the project, a title menu, a trailing item from
  /// the detail column (`TrailingToolbarItems`).
  private struct ProjectWindow: View {
    let project: Project

    var body: some View {
      NavigationSplitView {
        Text("Files")
      } detail: {
        Text("Sessions")
          .toolbar {
            TrailingToolbarItems {
              ToolbarItem { Button("New Session", systemImage: "plus") {} }
            }
          }
      }
      .navigationTitle(project.name)
      .navigationSubtitle(project.folder)
      .windowTitleMenuReplacesTitle()
      .toolbar {
        WindowTitleMenu(title: project.name, subtitle: project.folder, help: "Switch project") {
          Projects()
        }
      }
    }
  }

  /// The platform fact behind F5, pinned: `toolbarTitleMenu` builds no menu in a macOS window that is
  /// not a document's. If a later macOS builds one, this fails and the stand-in can go.
  func testMacOSBuildsNoMenuForToolbarTitleMenu() {
    let harness = ToolbarHarness(
      NavigationSplitView { Text("Files") } detail: { Text("Sessions") }
        .navigationTitle("qa-alpha")
        .toolbarTitleMenu { Projects() })
    defer { harness.close() }

    XCTAssertFalse(harness.views(named: "NSToolbarTitleView").isEmpty, "the system title shows")
    XCTAssertTrue(harness.views(named: "NSPopUpButton").isEmpty)
    XCTAssertFalse(
      harness.items.contains { harness.submenuTitles(of: $0).contains("Open Project…") },
      "no toolbar item holds the menu")
  }

  func testTheTitleIsAMenuOfTheProjects() throws {
    let harness = ToolbarHarness(ProjectWindow(project: Project()))
    defer { harness.close() }

    let title = try XCTUnwrap(harness.item(labeled: "qa-beta"), "an item named by the project")
    XCTAssertEqual(harness.submenuTitles(of: title), ["qa-alpha", "qa-beta", "", "Open Project…"])
  }

  /// The item replaces the system title, and the window keeps its title for the Window menu, Mission
  /// Control and VoiceOver.
  func testTheSystemTitleIsHiddenAndTheWindowKeepsItsTitle() {
    let harness = ToolbarHarness(ProjectWindow(project: Project()))
    defer { harness.close() }

    XCTAssertEqual(harness.window.title, "qa-beta")
    XCTAssertEqual(harness.window.subtitle, "/private/tmp/qa-scratch/qa-beta")
    XCTAssertTrue(harness.views(named: "NSToolbarTitleView").allSatisfy(\.isHiddenOrHasHiddenAncestor))
  }

  /// The system title filled the width between the leading and trailing items; without it (and without
  /// `TrailingToolbarItems`), the trailing items would sit beside the title.
  func testTrailingItemsStayAtTheWindowsTrailingEdge() throws {
    let harness = ToolbarHarness(ProjectWindow(project: Project()))
    defer { harness.close() }

    let trailing = try XCTUnwrap(harness.frameInToolbar(of: try XCTUnwrap(harness.item(labeled: "New Session"))))
    XCTAssertGreaterThan(trailing.maxX, harness.window.frame.width - 40)
  }

  /// A switch shows the new name in a new item, which the toolbar measures afresh (F7's stale width).
  func testANewTitleIsANewItem() throws {
    let project = Project()
    let harness = ToolbarHarness(ProjectWindow(project: project))
    defer { harness.close() }
    let before = try XCTUnwrap(harness.item(labeled: "qa-beta")).itemIdentifier

    project.name = "a-much-longer-project-name"
    project.folder = "/private/tmp/qa-scratch/a-much-longer-project-name"
    harness.settle()

    let after = try XCTUnwrap(harness.item(labeled: "a-much-longer-project-name"))
    XCTAssertNotEqual(after.itemIdentifier, before)
    XCTAssertNil(harness.item(labeled: "qa-beta"))
  }

  /// With no project open there is no folder: the title stands alone, one line tall.
  func testNoSubtitleDrawsTheTitleAlone() throws {
    let project = Project()
    let harness = ToolbarHarness(ProjectWindow(project: project))
    defer { harness.close() }
    let twoLines = try XCTUnwrap(harness.item(labeled: "qa-beta")?.view).fittingSize.height

    project.name = "CommandOS"
    project.folder = ""
    harness.settle()

    let oneLine = try XCTUnwrap(harness.item(labeled: "CommandOS")?.view).fittingSize.height
    XCTAssertLessThan(oneLine, twoLines)
  }

  /// A very long folder is cut in the middle instead of widening the item past the cap. (Uncapped, the
  /// item is too wide for the toolbar, which then moves it into the overflow menu: width 0.)
  func testALongFolderDoesNotWidenTheTitlePastItsCap() throws {
    let project = Project()
    project.folder = "/private/tmp/" + String(repeating: "very-long-folder-name/", count: 12) + "qa-beta"
    let harness = ToolbarHarness(ProjectWindow(project: project))
    defer { harness.close() }

    let frame = try XCTUnwrap(harness.frameInToolbar(of: try XCTUnwrap(harness.item(labeled: "qa-beta"))))
    XCTAssertGreaterThan(frame.width, 0, "the title still shows")
    XCTAssertLessThanOrEqual(frame.width, WindowTitleLabelStyle.maximumWidth + 40)
  }
}
