import AppKit
import SwiftUI
import XCTest

@testable import FileWorkspaceCore

/// The editor's text view is rebuilt whenever the tab it shows belongs to another workspace or another
/// file — even the same file open in two projects — and only then. A probe keyed the way
/// `EditorPaneView` keys `CodeEditorView` counts how often SwiftUI makes it.
@MainActor
final class EditorTextViewIdentityTests: XCTestCase {
  final class Workspace {}

  @Observable
  final class Shown {
    var workspace: Workspace
    var url: URL
    var unrelated = 0

    init(workspace: Workspace, url: URL) {
      self.workspace = workspace
      self.url = url
    }
  }

  final class Counter {
    var makes = 0
  }

  struct Probe: NSViewRepresentable {
    let counter: Counter
    func makeNSView(context: Context) -> NSView {
      counter.makes += 1
      return NSView()
    }
    func updateNSView(_ view: NSView, context: Context) {}
  }

  struct Root: View {
    let shown: Shown
    let counter: Counter
    var body: some View {
      VStack {
        Text("\(shown.unrelated)")
        Probe(counter: counter)
          .id(EditorTextViewIdentity(workspace: shown.workspace, url: shown.url))
      }
    }
  }

  private var window: NSWindow?

  override func tearDown() async throws {
    window?.close()
    window = nil
    try await super.tearDown()
  }

  func testTheSameFileInAnotherProjectsWorkspaceGetsANewTextView() {
    let file = URL(fileURLWithPath: "/private/tmp/outer/inner/a.swift")
    let (shown, counter) = host(Shown(workspace: Workspace(), url: file))

    shown.workspace = Workspace()
    settle()

    XCTAssertEqual(counter.makes, 2)
  }

  func testAnotherFileInTheSameWorkspaceGetsANewTextView() {
    let (shown, counter) = host(Shown(workspace: Workspace(), url: URL(fileURLWithPath: "/private/tmp/p/a.swift")))

    shown.url = URL(fileURLWithPath: "/private/tmp/p/b.swift")
    settle()

    XCTAssertEqual(counter.makes, 2)
  }

  /// Typing, a theme or a font change re-render the pane: the text view, its caret and undo stay.
  func testTheSameTabKeepsItsTextViewAcrossOtherChanges() {
    let (shown, counter) = host(Shown(workspace: Workspace(), url: URL(fileURLWithPath: "/private/tmp/p/a.swift")))

    for _ in 0..<3 {
      shown.unrelated += 1
      settle()
    }

    XCTAssertEqual(counter.makes, 1)
  }

  private func host(_ shown: Shown) -> (Shown, Counter) {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 120, height: 60), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    self.window = window
    let counter = Counter()
    window.contentView = NSHostingView(rootView: Root(shown: shown, counter: counter))
    settle()
    return (shown, counter)
  }

  private func settle() {
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
  }
}
