import AppKit
import SwiftUI
import XCTest

@testable import GitPanelCore

/// The Git header must fit the Git rail whatever the branch or copy is called. Headed QA found a
/// 60-character own-copy name kept at full length: the whole Git column grew past its 260 pt rail and
/// slid over the Sessions pane. These tests measure the real header views with no window shown.
///
/// A long branch must also keep a gap before Refresh (polish wave 2, Q19), or its ▾ touches the button.
@MainActor
final class GitPanelHeaderLayoutTests: XCTestCase {
  /// The Git column's minimum width: the window sidebar's (`ContentView.sidebarMinimumWidth`).
  private static let rail: CGFloat = 260
  /// The least gap between the last leading item (the branch, or the counts) and Refresh.
  private static let minimumGapBeforeTrailing: CGFloat = 6
  private static let longCopy = "cos/very-long-task-name-for-chip-truncation-plus-more-word-9"
  private static let longBranch = "cos/very-long-task-name-for-chip-truncation-plus-more-word-9"

  private func fittedWidth(_ view: some View, offered width: CGFloat) -> CGFloat {
    _ = NSApplication.shared
    return NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 400)).width
  }

  /// Built like `GitPanelView`'s header: Showing: row, branch menu, counts, Refresh, and the ⋯ menu.
  /// The branch and Refresh report their bounds; the header reports the counts'.
  private func header(copy: String, branch: String, ahead: Int = 12, behind: Int = 3) -> some View {
    GitPanelHeader(ahead: ahead, behind: behind) {
      GitLocationRow(copy) { Button("Your folder") {} }
    } branch: {
      ShrinkingMenu(branch, systemImage: "arrow.triangle.branch") { Button("main") {} }
        .anchorPreference(key: GitPanelHeaderLeadingItems.self, value: .bounds) { [$0] }
    } trailing: {
      Button {} label: { Image(systemName: "arrow.clockwise") }
        .buttonStyle(.borderless)
        .anchorPreference(key: RefreshBounds.self, value: .bounds) { $0 }
      Menu { Button("Fetch") {} } label: { Image(systemName: "ellipsis.circle") }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
  }

  func testLongNamesFitTheRail() {
    XCTAssertEqual(Self.longCopy.count, 60)
    // The app's sizes (metadata .subheadline) and one step larger.
    for font in [Font.subheadline, .body] {
      let width = fittedWidth(
        header(copy: Self.longCopy, branch: Self.longBranch).font(font), offered: Self.rail)
      XCTAssertLessThanOrEqual(width, Self.rail, "header needs \(width) pt of a \(Self.rail) pt rail at \(font)")
    }
  }

  /// The guard is live: offered far less than the fixed parts need, the header reports more.
  func testTheMeasurementSeesAnOverflow() {
    let width = fittedWidth(header(copy: Self.longCopy, branch: Self.longBranch), offered: 40)
    XCTAssertGreaterThan(width, 40)
  }

  /// A4: with no counts the branch is the last leading item, and only the Spacer's minimum keeps it
  /// off Refresh (with counts, the Spacer is wide anyway). Both cases, at the rail's width.
  func testALongBranchKeepsAGapBeforeRefresh() throws {
    for (ahead, behind) in [(0, 0), (12, 3)] {
      for font in [Font.subheadline, .body] {
        let frames = try placedFrames(
          header(copy: Self.longCopy, branch: Self.longBranch, ahead: ahead, behind: behind).font(font))
        XCTAssertEqual(frames.leading.count, ahead > 0 ? 3 : 1, "the leading items did not all report")
        let lastLeading = try XCTUnwrap(frames.leading.max { $0.maxX < $1.maxX })
        let gap = frames.refresh.minX - lastLeading.maxX
        XCTAssertGreaterThanOrEqual(
          gap, Self.minimumGapBeforeTrailing,
          "counts \(ahead)/\(behind) at \(font): \(gap) pt between \(lastLeading) and Refresh \(frames.refresh)")
      }
    }
  }

  /// Lays `header` out in a rail-wide off-screen window and reads the reported frames.
  private func placedFrames(_ header: some View) throws -> (leading: [CGRect], refresh: CGRect) {
    _ = NSApplication.shared
    let recorder = FrameRecorder()
    let root = header
      // As `GitPanelView` places it.
      .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
      // Both overlays cover the header, so their frames share its space.
      .overlayPreferenceValue(GitPanelHeaderLeadingItems.self) { leading in
        GeometryReader { proxy in
          let _ = recorder.record(leading: leading.map { proxy[$0] })
          Color.clear
        }
      }
      .overlayPreferenceValue(RefreshBounds.self) { refresh in
        GeometryReader { proxy in
          let _ = recorder.record(refresh: refresh.map { proxy[$0] })
          Color.clear
        }
      }
    let frame = NSRect(x: 0, y: 0, width: Self.rail, height: 120)
    let window = NSWindow(
      contentRect: frame.offsetBy(dx: -10_000, dy: -10_000), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: root)
    host.sizingOptions = []
    host.frame = frame
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    return (recorder.leading, try XCTUnwrap(recorder.refresh, "Refresh did not report its frame"))
  }
}

/// Refresh's bounds, reported from the test's trailing buttons.
private struct RefreshBounds: PreferenceKey {
  static let defaultValue: Anchor<CGRect>? = nil
  static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
    value = value ?? nextValue()
  }
}

/// The frames the header's last layout pass placed, in the header's space.
@MainActor
private final class FrameRecorder {
  private(set) var leading: [CGRect] = []
  private(set) var refresh: CGRect?

  func record(leading: [CGRect]) {
    self.leading = leading
  }

  func record(refresh: CGRect?) {
    self.refresh = refresh
  }
}
