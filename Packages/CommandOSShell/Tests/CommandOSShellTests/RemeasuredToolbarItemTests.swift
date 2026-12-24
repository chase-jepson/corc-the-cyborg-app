import AppKit
import Observation
import SwiftUI
import XCTest

@testable import CommandOSShell

/// QA F7 (2026-09-30): on screen, the waiting item kept the width of the first name it showed, so
/// "qa-alpha" read "qa-al…". The toolbar measures an item when it is added, so the fix gives each label
/// its own item. (Off screen the toolbar re-measured a changed label, so the stale width itself could
/// not be reproduced here; this pins the new item, which a headed check then shows at its full width.)
@MainActor
final class RemeasuredToolbarItemTests: XCTestCase {
  @Observable
  final class Waiting {
    var name = "qa-beta"
  }

  private struct Toolbars: View {
    let waiting: Waiting

    var body: some View {
      NavigationSplitView {
        Text("Files")
      } detail: {
        Text("Sessions")
      }
      .toolbar {
        ToolbarItem(placement: .navigation) {
          Button("Plain \(waiting.name)", systemImage: "circle.fill") {}
        }
        RemeasuredToolbarItem(key: waiting.name, placement: .navigation) {
          Button("Keyed \(waiting.name)", systemImage: "circle.fill") {}
        }
        ToolbarItem {
          Button("After", systemImage: "circle.fill") {}
        }
      }
    }
  }

  func testANewKeyIsANewItemWhileAPlainItemKeepsItsOwn() throws {
    let waiting = Waiting()
    let harness = ToolbarHarness(Toolbars(waiting: waiting))
    defer { harness.close() }
    let keyed = try XCTUnwrap(harness.item(labeled: "Keyed qa-beta")).itemIdentifier
    let plain = try XCTUnwrap(harness.item(labeled: "Plain qa-beta")).itemIdentifier
    let after = try XCTUnwrap(harness.item(labeled: "After")).itemIdentifier

    waiting.name = "qa-alpha"
    harness.settle()

    XCTAssertNotEqual(try XCTUnwrap(harness.item(labeled: "Keyed qa-alpha")).itemIdentifier, keyed)
    XCTAssertEqual(try XCTUnwrap(harness.item(labeled: "Plain qa-alpha")).itemIdentifier, plain)
    XCTAssertEqual(try XCTUnwrap(harness.item(labeled: "After")).itemIdentifier, after, "items after it stay")
    XCTAssertEqual(harness.items.filter { $0.label.hasPrefix("Keyed") }.count, 1, "the old item is gone")
  }
}
