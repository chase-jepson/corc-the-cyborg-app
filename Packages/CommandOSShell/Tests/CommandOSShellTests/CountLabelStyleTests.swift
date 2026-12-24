import AppKit
import SwiftUI
import XCTest

@testable import CommandOSShell

/// QA F6 (2026-09-30): VoiceOver read the Worktrees toolbar button as "0". QA pass 4 LOW-1: the
/// overflow menu and Text Only still read "0". Hosted in a titled window that is never shown.
@MainActor
final class CountLabelStyleTests: XCTestCase {
  /// SwiftUI builds the toolbar's accessibility only in a launched app, so the test process finishes
  /// launching (it stays prohibited: no Dock icon, no menu bar, no window on screen).
  override func setUp() async throws {
    try await super.setUp()
    NSApplication.shared.setActivationPolicy(.prohibited)
    NSApplication.shared.finishLaunching()
  }

  private struct Toolbars: View {
    let count: Int

    var body: some View {
      NavigationSplitView {
        Text("Files")
      } detail: {
        Text("Sessions")
      }
      .toolbar {
        // Before F6: the label's title was the count, and the button's own label did not reach the item.
        ToolbarItem {
          Button {} label: {
            Label("\(count)", systemImage: "square.on.square")
              .labelStyle(.titleAndIcon)
              .monospacedDigit()
          }
          .accessibilityLabel("Old")
        }
        ToolbarItem {
          Button {} label: {
            CountLabel("Worktrees", systemImage: "square.on.square", count: count)
          }
          .accessibilityValue("\(count) own copies")
        }
      }
    }
  }

  /// The cause, pinned: a toolbar button is named by its label's title, whatever `.accessibilityLabel`
  /// says.
  func testAToolbarButtonIsNamedByItsLabelsTitle() {
    let harness = ToolbarHarness(Toolbars(count: 3))
    defer { harness.close() }

    XCTAssertNotNil(harness.item(labeled: "3"))
    XCTAssertNil(harness.item(labeled: "Old"))
  }

  /// F6: the item's name stays the title.
  func testTheCountStyleKeepsTheTitleAsTheName() {
    let harness = ToolbarHarness(Toolbars(count: 3))
    defer { harness.close() }

    XCTAssertNotNil(harness.item(labeled: "Worktrees"))
    XCTAssertEqual(harness.items.filter { $0.label == "3" }.count, 1, "only the old-style item is named by the count")
  }

  /// ⟲ LOW-1: the overflow menu (its menu form) and Text Only (the label it draws instead of the
  /// button) read the name and the count — never the count alone.
  func testTheOverflowMenuAndTextOnlyReadTheNameAndTheCount() throws {
    let harness = ToolbarHarness(Toolbars(count: 3))
    defer { harness.close() }

    let item = try XCTUnwrap(harness.item(labeled: "Worktrees"))
    XCTAssertEqual(item.menuFormRepresentation?.title, "Worktrees (3)")

    harness.window.toolbar?.displayMode = .labelOnly
    harness.settle()
    let textOnly = harness.views(named: "_NSToolbarItemViewerLabelView").map { AXTree.label(of: $0) }
    XCTAssertTrue(textOnly.contains("Worktrees (3)"), "\(textOnly)")
    XCTAssertTrue(textOnly.contains("3"), "the old-style item, for contrast: \(textOnly)")
  }

  @Observable
  final class Copies {
    var count = 3
  }

  private struct LiveToolbar: View {
    let copies: Copies

    var body: some View {
      Text("Sessions")
        .toolbar {
          ToolbarItem {
            Button {} label: {
              CountLabel("Worktrees", systemImage: "square.on.square", count: copies.count)
            }
          }
        }
    }
  }

  /// The overflow menu follows the count as copies come and go.
  func testTheOverflowMenuFollowsTheCount() throws {
    let copies = Copies()
    let harness = ToolbarHarness(LiveToolbar(copies: copies))
    defer { harness.close() }

    copies.count = 5
    harness.settle()
    let item = try XCTUnwrap(harness.item(labeled: "Worktrees"))
    XCTAssertEqual(item.menuFormRepresentation?.title, "Worktrees (5)")
  }

  /// ⟲ LOW-1, F6: VoiceOver reads the button as "Worktrees" with the value "3 own copies".
  func testVoiceOverReadsTheNameWithTheCountAsItsValue() throws {
    let harness = ToolbarHarness(Toolbars(count: 3))
    defer { harness.close() }

    let item = try XCTUnwrap(harness.item(labeled: "Worktrees"))
    let button = try XCTUnwrap(AXTree.elements(of: try XCTUnwrap(item.view)).first { $0.role == "AXButton" })
    XCTAssertEqual(button.label, "Worktrees")
    XCTAssertEqual(button.value, "3 own copies")
  }

  /// The count is drawn where the title was: the item is exactly as wide as the old icon-and-count one.
  func testTheCountStyleKeepsTheOldWidth() throws {
    for count in [0, 3, 12] {
      let harness = ToolbarHarness(Toolbars(count: count))
      defer { harness.close() }

      let old = try XCTUnwrap(harness.frameInToolbar(of: try XCTUnwrap(harness.item(labeled: "\(count)"))))
      let new = try XCTUnwrap(harness.frameInToolbar(of: try XCTUnwrap(harness.item(labeled: "Worktrees"))))
      XCTAssertEqual(new.width, old.width, accuracy: 0.5, "count \(count)")
    }
  }
}

/// An accessibility tree read the way VoiceOver reads it, through the NSAccessibility methods.
@MainActor
enum AXTree {
  struct Element: Equatable {
    var role: String
    var label: String
    var value: String
    var help = ""
  }

  /// `object` and its descendants, depth first.
  static func elements(of object: NSObject) -> [Element] {
    let element = Element(
      role: text(call(object, "accessibilityRole")), label: label(of: object), value: text(call(object, "accessibilityValue")),
      help: text(call(object, "accessibilityHelp")))
    return [element] + children(of: object).flatMap(elements(of:))
  }

  /// Its label, or its title when it has none.
  static func label(of object: NSObject) -> String {
    let label = text(call(object, "accessibilityLabel"))
    return label.isEmpty ? text(call(object, "accessibilityTitle")) : label
  }

  private static func children(of object: NSObject) -> [NSObject] {
    (call(object, "accessibilityChildren") as? [NSObject]) ?? []
  }

  private static func call(_ object: NSObject, _ name: String) -> Any? {
    let selector = NSSelectorFromString(name)
    guard object.responds(to: selector) else { return nil }
    return object.perform(selector)?.takeUnretainedValue()
  }

  private static func text(_ value: Any?) -> String {
    (value as? NSAttributedString)?.string ?? (value as? String) ?? ""
  }
}
