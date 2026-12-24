import AppKit
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// F1 re-check LOW 1 — the compact banner's "…" menu: the buttons after the first, in order, each off with
/// its reason while it can't run, and a click reports the button's index among all of the banner's. Built
/// through `NSHostingMenu`, as AppKit builds the open menu's items.
@MainActor
final class SessionCellBannerMoreItemsTests: XCTestCase {
  private static let off = "Not available yet."
  private static let buttons: [SessionCellBannerButton] = [
    SessionCellBannerButton("Hand Off to Codex Now", unavailableReason: off), "Do Nothing", "Show Pane",
    SessionCellBannerButton("Turn On Usage", unavailableReason: "Usage is on."),
  ]

  private func items(onButton: @escaping (Int) -> Void = { _ in }) throws -> [NSMenuItem] {
    guard #available(macOS 14.4, *) else { throw XCTSkip("NSHostingMenu needs macOS 14.4") }
    _ = NSApplication.shared
    let menu = NSHostingMenu(rootView: SessionCellBannerMoreItems(Self.buttons, onButton: onButton))
    menu.update()
    return menu.items
  }

  /// ⟲ The menu holds every button but the first (the compact banner shows that one), in order; a button
  /// that can't run is off, and its tooltip says why.
  func testTheMenuHoldsTheOtherButtonsEachOffWithItsReason() throws {
    let menu = try items()
    XCTAssertEqual(menu.map(\.title), ["Do Nothing", "Show Pane", "Turn On Usage"])
    XCTAssertEqual(menu.map(\.isEnabled), [true, true, false])
    XCTAssertEqual(menu.map { $0.toolTip.flatMap { $0.isEmpty ? nil : $0 } }, [nil, nil, "Usage is on."])
  }

  /// ⟲ A click reports the button's index among ALL the banner's buttons, so the cell runs that button's
  /// action, never its neighbor's.
  func testAClickReportsTheButtonsIndexInTheBanner() throws {
    var clicked: [Int] = []
    for item in try items(onButton: { clicked.append($0) }) where item.isEnabled {
      _ = item.target.map { NSApp.sendAction(item.action!, to: $0, from: item) }
    }
    XCTAssertEqual(clicked, [1, 2])
  }
}
