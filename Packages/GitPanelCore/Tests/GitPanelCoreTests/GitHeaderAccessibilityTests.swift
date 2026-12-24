import AppKit
import SwiftUI
import XCTest

@testable import GitPanelCore

/// QA P2-2 (2026-09-30): VoiceOver read the Git header's branch menu as three buttons: "Divide" (the
/// branch icon), "main", and "Go Down" (the chevron); the Showing: menu's chevron was "Go Down" too.
/// Each menu must be one element, named for what it picks, with its current pick as the value.
///
/// SwiftUI builds its accessibility tree only in a launched app, so the test process finishes launching
/// first (it stays prohibited: no Dock icon, no menu bar, no window on screen).
@MainActor
final class GitHeaderAccessibilityTests: XCTestCase {
  struct Element: Equatable {
    var role: String
    var label: String
    var value: String
  }

  override func setUp() async throws {
    try await super.setUp()
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    app.finishLaunching()
  }

  /// Run-loop turns before the first read, as before: SwiftUI builds the tree on these turns.
  private static let minimumTurns = 10
  /// The longest a read waits for the tree to show a menu. A read before SwiftUI has built the tree finds
  /// no menu (`[]`, as one full gate under load did). The process's first host takes longest: up
  /// to 15 turns (about 0.3 s) with 28 test processes starting at once.
  private static let readDeadline: TimeInterval = 2

  /// The accessibility elements of `view`'s content, hosted in a window that is never shown. Read once
  /// the tree shows a menu — every test here looks for one — or at the deadline, so the assertions see
  /// the tree SwiftUI built, never one it has not reached yet.
  private func elements(_ view: some View) throws -> [Element] {
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 60), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: view.frame(width: 300, height: 60))
    window.contentView = host
    let deadline = Date().addingTimeInterval(Self.readDeadline)
    for _ in 0..<Self.minimumTurns { Self.turn(host) }
    var found = Self.children(of: host).flatMap(Self.flattened)
    while !found.contains(where: isMenu), Date() < deadline {
      Self.turn(host)
      found = Self.children(of: host).flatMap(Self.flattened)
    }
    return found
  }

  /// A layout pass, then one run-loop turn of at most 20 ms.
  private static func turn(_ host: NSView) {
    host.layoutSubtreeIfNeeded()
    RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
  }

  private static func call(_ object: NSObject, _ name: String) -> Any? {
    let selector = NSSelectorFromString(name)
    guard object.responds(to: selector) else { return nil }
    return object.perform(selector)?.takeUnretainedValue()
  }

  private static func text(_ value: Any?) -> String {
    (value as? NSAttributedString)?.string ?? (value as? String) ?? ""
  }

  private static func children(of object: Any) -> [NSObject] {
    guard let object = object as? NSObject else { return [] }
    return (call(object, "accessibilityChildren") as? [NSObject]) ?? []
  }

  /// An element and its descendants, except a menu's own items (they show only while it is open).
  private static func flattened(_ object: NSObject) -> [Element] {
    let role = text(call(object, "accessibilityRole"))
    let label = text(call(object, "accessibilityLabel")).isEmpty
      ? text(call(object, "accessibilityTitle")) : text(call(object, "accessibilityLabel"))
    let element = Element(role: role, label: label, value: text(call(object, "accessibilityValue")))
    let isMenu = role == NSAccessibility.Role.popUpButton.rawValue || role == NSAccessibility.Role.menuButton.rawValue
    return [element] + (isMenu ? [] : children(of: object).flatMap(flattened))
  }

  private func isMenu(_ element: Element) -> Bool {
    [NSAccessibility.Role.popUpButton.rawValue, NSAccessibility.Role.menuButton.rawValue].contains(element.role)
  }

  func testTheBranchMenuIsOneElementNamedBranch() throws {
    let found = try elements(ShrinkingMenu("main", systemImage: "arrow.triangle.branch", accessibilityName: "Branch") {
      Button("dev") {}
    })
    XCTAssertEqual(found.filter(isMenu).map { [$0.label, $0.value] }, [["Branch", "main"]], "\(found)")
    XCTAssertFalse(found.contains { ["Divide", "Go Down"].contains($0.label) }, "\(found)")
  }

  func testTheShowingRowIsOneMenuNamedShowing() throws {
    let found = try elements(GitLocationRow("cos/fix-login") { Button("Your folder") {} })
    XCTAssertEqual(found.filter(isMenu).map { [$0.label, $0.value] }, [["Showing", "cos/fix-login"]], "\(found)")
    XCTAssertFalse(found.contains { ["Go Down", "Showing:"].contains($0.label) || $0.value == "Showing:" }, "\(found)")
  }

  /// A menu with no name is named by its title.
  func testAMenuWithoutANameIsNamedByItsTitle() throws {
    let found = try elements(ShrinkingMenu("main") { Button("dev") {} })
    XCTAssertEqual(found.filter(isMenu).map(\.label), ["main"], "\(found)")
    XCTAssertFalse(found.contains { $0.label == "Go Down" }, "\(found)")
  }
}
