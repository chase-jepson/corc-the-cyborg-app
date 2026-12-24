import AppKit
import SwiftUI

/// Reports the window a view is in: when it first lands in one, and on every update after.
struct HostWindowReader: NSViewRepresentable {
  let onWindow: @MainActor (NSWindow) -> Void

  func makeNSView(context: Context) -> ReaderView {
    let view = ReaderView()
    view.onWindow = onWindow
    return view
  }

  func updateNSView(_ view: ReaderView, context: Context) {
    view.onWindow = onWindow
    view.report()
  }

  final class ReaderView: NSView {
    var onWindow: (@MainActor (NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      report()
    }

    /// After the current SwiftUI update, since the callback may change the window's delegate.
    func report() {
      Task { @MainActor [weak self] in
        guard let self, let window = self.window else { return }
        self.onWindow?(window)
      }
    }
  }
}
