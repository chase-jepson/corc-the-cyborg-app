import AppKit
import CommandOSShell
import Observation
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// The workspace folds the editor away while no file is open (owner pick, 2026-09-30). Opening and
/// closing a file must never rebuild either pane: a rebuilt sessions pane would redraw every terminal
/// host, and a rebuilt editor would drop what its views hold. Hosted in a window that is never shown,
/// each pane is built once across every fold and unfold, and gets the space the fold gives it.
/// The workspace's own split: sessions over the editor.
private let foldSplit = PaneSplit(leadingMinimum: 220, trailingMinimum: 120)
private let foldFraction = 0.7

@MainActor
final class ResizableSplitCollapseTests: XCTestCase {
  enum Pane: Hashable { case leading, trailing }

  @Observable
  final class Fold {
    var isCollapsed = false
  }

  /// Not observed: the probes write here while SwiftUI updates the view.
  final class Recorder {
    var made: [Pane: Int] = [:]
    var dismantled: [Pane: Int] = [:]
    var appeared: [Pane: Int] = [:]
    var disappeared: [Pane: Int] = [:]
    var views: [Pane: NSView] = [:]
  }

  /// Counts how often SwiftUI builds and tears down its AppKit view: a new identity builds a new one.
  private struct Probe: NSViewRepresentable {
    let pane: Pane
    let recorder: Recorder

    final class Coordinator {
      let pane: Pane
      let recorder: Recorder

      init(pane: Pane, recorder: Recorder) {
        self.pane = pane
        self.recorder = recorder
      }
    }

    func makeCoordinator() -> Coordinator {
      Coordinator(pane: pane, recorder: recorder)
    }

    func makeNSView(context: Context) -> NSView {
      recorder.made[pane, default: 0] += 1
      let view = NSView()
      recorder.views[pane] = view
      return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
      coordinator.recorder.dismantled[coordinator.pane, default: 0] += 1
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
      proposal.replacingUnspecifiedDimensions(by: .zero)
    }
  }

  private struct Root: View {
    let fold: Fold
    let recorder: Recorder
    @State private var fraction = foldFraction

    var body: some View {
      ResizableSplit(
        axis: .vertical, split: foldSplit, fraction: $fraction,
        accessibilityLabel: "Sessions and editor divider", isTrailingCollapsed: fold.isCollapsed
      ) {
        pane(.leading)
      } trailing: {
        pane(.trailing)
      }
    }

    private func pane(_ pane: Pane) -> some View {
      Probe(pane: pane, recorder: recorder)
        .onAppear { recorder.appeared[pane, default: 0] += 1 }
        .onDisappear { recorder.disappeared[pane, default: 0] += 1 }
    }
  }

  private static let size = NSSize(width: 480, height: 600)

  private func settle(_ view: NSView) {
    for _ in 0..<5 {
      view.layoutSubtreeIfNeeded()
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
  }

  /// A pane's laid-out height; -1 if it was never built.
  private func height(of pane: Pane, in recorder: Recorder) -> CGFloat {
    recorder.views[pane]?.frame.height ?? -1
  }

  /// SwiftUI rounds a frame to whole points in this 1x window.
  private static let rounding: CGFloat = 1

  func testFoldingAndUnfoldingNeverRebuildsEitherPane() {
    _ = NSApplication.shared
    let fold = Fold()
    let recorder = Recorder()
    let window = NSWindow(
      contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: Self.size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: Root(fold: fold, recorder: recorder))
    window.contentView = host
    settle(host)
    XCTAssertEqual(recorder.made, [.leading: 1, .trailing: 1])

    // Open a file, close it, … — five folds and five unfolds.
    for isCollapsed in [true, false, true, false, true, false, true, false, true, false] {
      fold.isCollapsed = isCollapsed
      settle(host)
    }

    XCTAssertEqual(recorder.made, [.leading: 1, .trailing: 1], "each pane is built once")
    XCTAssertEqual(recorder.dismantled, [:], "no pane is torn down by a fold")
    XCTAssertEqual(recorder.appeared, [.leading: 1, .trailing: 1], "each pane appears once")
    XCTAssertEqual(recorder.disappeared, [:], "no pane disappears on a fold")
  }

  func testAFoldGivesTheLeadingPaneTheWholeHeight() {
    _ = NSApplication.shared
    let fold = Fold()
    let recorder = Recorder()
    let window = NSWindow(
      contentRect: NSRect(origin: NSPoint(x: -10_000, y: -10_000), size: Self.size), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: Root(fold: fold, recorder: recorder))
    window.contentView = host
    settle(host)
    let total = Self.size.height
    XCTAssertEqual(
      height(of: .leading, in: recorder), foldSplit.leadingLength(total: total, fraction: foldFraction),
      accuracy: Self.rounding)
    XCTAssertEqual(
      height(of: .trailing, in: recorder), foldSplit.trailingLength(total: total, fraction: foldFraction),
      accuracy: Self.rounding)

    fold.isCollapsed = true
    settle(host)
    XCTAssertEqual(height(of: .leading, in: recorder), total, accuracy: Self.rounding, "the sessions take it all")
    XCTAssertEqual(height(of: .trailing, in: recorder), 0, accuracy: Self.rounding, "the folded editor takes none")

    fold.isCollapsed = false
    settle(host)
    XCTAssertEqual(
      height(of: .leading, in: recorder), foldSplit.leadingLength(total: total, fraction: foldFraction),
      accuracy: Self.rounding, "unfolding restores the divider where it was")
  }
}
