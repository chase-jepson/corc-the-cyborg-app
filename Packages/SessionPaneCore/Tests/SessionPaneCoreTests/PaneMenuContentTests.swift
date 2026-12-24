import AppKit
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// F1 #4 — an agent pane's menu (core-three §4 "Pane menu"): the five items in their order, each off
/// with its reason while it can't run, and Don't Rotate This Session checked when it is set. Built
/// through `NSHostingMenu`, as AppKit builds the open menu's items.
@MainActor
final class PaneMenuContentTests: XCTestCase {
  private struct Item: Equatable {
    let title: String
    let isEnabled: Bool
    let subtitle: String?
    let toolTip: String?
    let isChecked: Bool
  }

  private func items(
    _ entries: [PaneMenuEntry], onChoose: @escaping (PaneMenuCommand) -> Void = { _ in },
    onRotationOptOut: @escaping (Bool) -> Void = { _ in }
  ) throws -> [NSMenuItem] {
    guard #available(macOS 14.4, *) else { throw XCTSkip("NSHostingMenu needs macOS 14.4") }
    _ = NSApplication.shared
    let menu = NSHostingMenu(
      rootView: PaneMenuContent(entries, onChoose: onChoose, onRotationOptOut: onRotationOptOut))
    menu.update()
    return menu.items
  }

  @available(macOS 14.4, *)
  private func described(_ items: [NSMenuItem]) -> [Item?] {
    items.map { item in
      item.isSeparatorItem
        ? nil
        : Item(
          title: item.title, isEnabled: item.isEnabled, subtitle: item.subtitle,
          toolTip: item.toolTip.flatMap { $0.isEmpty ? nil : $0 }, isChecked: item.state == .on)
    }
  }

  private static let off = "Not available yet."

  /// ⟲ Every item, in the plan's order and groups; an item that can't run is off and says why — under
  /// its title and in its tooltip — and Don't Rotate This Session carries its check mark.
  func testTheMenuListsEachItemWithItsStateAndWhyItIsOff() throws {
    guard #available(macOS 14.4, *) else { throw XCTSkip("NSMenuItem.subtitle needs macOS 14.4") }
    let entries = [
      PaneMenuEntry(.rotateNow, unavailableReason: Self.off),
      PaneMenuEntry(.rotateTo, unavailableReason: "Claude has no other account on this Mac."),
      PaneMenuEntry(.showHandoff, unavailableReason: "No handoff yet."),
      PaneMenuEntry(.history),
      PaneMenuEntry(.rotationOptOut, isChecked: true),
    ]
    XCTAssertEqual(
      described(try items(entries)),
      [
        Item(title: "Rotate Now", isEnabled: false, subtitle: Self.off, toolTip: Self.off, isChecked: false),
        Item(
          title: "Rotate To…", isEnabled: false, subtitle: "Claude has no other account on this Mac.",
          toolTip: "Claude has no other account on this Mac.", isChecked: false),
        nil,
        Item(
          title: "Show Handoff", isEnabled: false, subtitle: "No handoff yet.", toolTip: "No handoff yet.",
          isChecked: false),
        Item(title: "History", isEnabled: true, subtitle: nil, toolTip: nil, isChecked: false),
        nil,
        Item(title: "Don't Rotate This Session", isEnabled: true, subtitle: nil, toolTip: nil, isChecked: true),
      ])
  }

  /// An item that can run has no subtitle and is on; the opt-out unchecked reads unchecked.
  func testAvailableItemsAreOnWithNoReason() throws {
    guard #available(macOS 14.4, *) else { throw XCTSkip("NSMenuItem.subtitle needs macOS 14.4") }
    let all = described(try items(PaneMenuCommand.allCases.map { PaneMenuEntry($0) })).compactMap { $0 }
    XCTAssertEqual(all.map(\.title), PaneMenuCommand.allCases.map(\.title))
    XCTAssertTrue(all.allSatisfy { $0.isEnabled && $0.subtitle == nil && $0.toolTip == nil && !$0.isChecked })
  }

  private func click(_ item: NSMenuItem) {
    _ = item.target.map { NSApp.sendAction(item.action!, to: $0, from: item) }
  }

  /// A click reports its command; the opt-out reports through its own call.
  func testAClickReportsItsCommand() throws {
    var chosen: [PaneMenuCommand] = []
    let menu = try items(PaneMenuCommand.allCases.map { PaneMenuEntry($0) }, onChoose: { chosen.append($0) })
    for item in menu where !item.isSeparatorItem { click(item) }
    XCTAssertEqual(chosen, PaneMenuCommand.allCases.filter { $0 != .rotationOptOut })
  }

  /// ⟲ (review-f1 B12) Don't Rotate This Session sets the value its check mark showed it would turn to:
  /// checked → off, unchecked → on — never a flip of whatever the state is by the time the click lands.
  func testTheOptOutReportsTheValueItsCheckMarkTurnsTo() throws {
    for isChecked in [true, false] {
      var reported: [Bool] = []
      let menu = try items([PaneMenuEntry(.rotationOptOut, isChecked: isChecked)], onRotationOptOut: { reported.append($0) })
      let item = try XCTUnwrap(menu.first { $0.title == PaneMenuCommand.rotationOptOut.title })
      click(item)
      XCTAssertEqual(reported, [!isChecked], "shown \(isChecked ? "checked" : "unchecked")")
    }
  }

  /// ⟲ (review-f1 m8) Don't Rotate This Session is off while it can't run, checked or not, and its tooltip
  /// says why: the menu never offers a click that does nothing.
  func testTheOptOutIsOffWhileItCannotRun() throws {
    guard #available(macOS 14.4, *) else { throw XCTSkip("NSHostingMenu needs macOS 14.4") }
    let reason = "This pane runs no agent Corc launched."
    for isChecked in [true, false] {
      let menu = try items([PaneMenuEntry(.rotationOptOut, unavailableReason: reason, isChecked: isChecked)])
      XCTAssertEqual(
        described(menu).compactMap { $0 },
        [
          Item(
            title: "Don't Rotate This Session", isEnabled: false, subtitle: nil, toolTip: reason, isChecked: isChecked)
        ], "shown \(isChecked ? "checked" : "unchecked")")
    }
  }

  // MARK: Read only when it opens (review-f1 B8)

  private final class Reads {
    var count = 0
  }

  /// ⟲ A cell that draws its header — the pane menu among its buttons, the same menu on a right click —
  /// never reads the items: each read asks the services. The menu reads them when it builds its items.
  func testTheItemsAreReadOnlyWhenTheMenuBuildsThem() throws {
    guard #available(macOS 14.4, *) else { throw XCTSkip("NSHostingMenu needs macOS 14.4") }
    _ = NSApplication.shared
    let reads = Reads()
    let entries = {
      reads.count += 1
      return PaneMenuCommand.allCases.map { PaneMenuEntry($0) }
    }
    let header = SessionCellHeader(
      label: "claude·personal·opus", elapsed: "12m", status: .working, statusColor: .green, isComposing: false,
      branch: nil, branchHelp: "", hasBranchMenu: false, showsPaneButtons: true, isMaximized: false,
      relaunchHelp: "Resume this conversation", hasPaneMenu: true, onRelaunch: {}, onToggleMaximize: {}, onClose: {}
    ) {
      EmptyView()
    } paneMenuItems: {
      PaneMenuContent(entries: entries, onChoose: { _ in }, onRotationOptOut: { _ in })
    }
    .contextMenu { PaneMenuContent(entries: entries, onChoose: { _ in }, onRotationOptOut: { _ in }) }
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 400, height: SessionCellHeaderMetrics.height),
      styleMask: .borderless, backing: .buffered, defer: false)
    let host = NSHostingView(rootView: header)
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: 400, height: SessionCellHeaderMetrics.height)
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    host.layoutSubtreeIfNeeded()
    XCTAssertEqual(reads.count, 0, "drawing the header read the menu's items")
    let menu = NSHostingMenu(rootView: PaneMenuContent(entries: entries, onChoose: { _ in }, onRotationOptOut: { _ in }))
    menu.update()
    XCTAssertGreaterThan(reads.count, 0, "building the menu did not read its items")
    XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), PaneMenuCommand.allCases.map(\.title))
  }
}
