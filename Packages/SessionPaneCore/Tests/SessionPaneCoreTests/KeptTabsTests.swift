import AppKit
import Observation
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// Review 2026-09-30: switching the Agents sheet Launch → Sessions → Launch rebuilt the Launch tab —
/// its pick and messages reset, and its sheet-open advice ran again. Hosted in a window that is never
/// shown, each tab must be built once across switches, and learn whether it is shown.
@MainActor
final class KeptTabsTests: XCTestCase {
  enum Tab: CaseIterable { case launch, sessions }

  @Observable
  final class Recorder {
    var selection = Tab.launch
    var appeared: [Tab] = []
    var disappeared: [Tab] = []
    var shown: [Tab: Bool] = [:]
    var enabled: [Tab: Bool] = [:]
  }

  private struct Probe: View {
    let tab: Tab
    let isShown: Bool
    let recorder: Recorder
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
      Text(String(describing: tab))
        .onAppear { recorder.appeared.append(tab) }
        .onDisappear { recorder.disappeared.append(tab) }
        .onChange(of: isShown, initial: true) { _, shown in recorder.shown[tab] = shown }
        .onChange(of: isEnabled, initial: true) { _, enabled in recorder.enabled[tab] = enabled }
    }
  }

  private struct Root: View {
    let recorder: Recorder

    var body: some View {
      KeptTabs(selection: recorder.selection) { tab, isShown in
        Probe(tab: tab, isShown: isShown, recorder: recorder)
      }
    }
  }

  private func settle(_ view: NSView) {
    for _ in 0..<5 {
      view.layoutSubtreeIfNeeded()
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
  }

  /// Hosts `content` in a borderless window that is never shown. The caller closes the window.
  private func hosted<Content: View>(_ content: Content) -> (window: NSWindow, host: NSView) {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 200), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: content)
    window.contentView = host
    settle(host)
    return (window, host)
  }

  func testEveryTabIsBuiltOnceAcrossSwitchesAndKnowsWhetherItIsShown() {
    let recorder = Recorder()
    let (window, host) = hosted(Root(recorder: recorder))
    defer { window.close() }
    XCTAssertEqual(recorder.shown, [.launch: true, .sessions: false])

    for selection in [Tab.sessions, .launch, .sessions, .launch] {
      recorder.selection = selection
      settle(host)
      XCTAssertEqual(recorder.shown, [.launch: selection == .launch, .sessions: selection == .sessions])
    }

    XCTAssertEqual(recorder.appeared.sorted { "\($0)" < "\($1)" }, [.launch, .sessions], "each tab appears once")
    XCTAssertEqual(recorder.disappeared, [], "no tab is torn down by a switch")
  }

  /// A hidden tab is disabled, so its keyboard shortcuts — the Launch tab's Return launches an agent —
  /// never fire from another tab. Hiding it from the mouse alone would not stop a shortcut.
  func testOnlyTheShownTabIsEnabled() {
    let recorder = Recorder()
    let (window, host) = hosted(Root(recorder: recorder))
    defer { window.close() }
    XCTAssertEqual(recorder.enabled, [.launch: true, .sessions: false])

    for selection in [Tab.sessions, .launch] {
      recorder.selection = selection
      settle(host)
      XCTAssertEqual(recorder.enabled, [.launch: selection == .launch, .sessions: selection == .sessions])
    }
  }

  /// Holds its pane's terminal while built and lets go when torn down, as the App's `PaneHostView`.
  final class HoldingHostView: NSView {
    weak var holds: TerminalHolds<HoldingHostView>?
  }

  private struct HoldingHost: NSViewRepresentable {
    let pane: UUID
    let holds: TerminalHolds<HoldingHostView>

    func makeNSView(context: Context) -> HoldingHostView { HoldingHostView() }

    func updateNSView(_ host: HoldingHostView, context: Context) {
      host.holds = holds
      holds.hold(pane, for: host)
    }

    static func dismantleNSView(_ host: HoldingHostView, coordinator: ()) {
      host.holds?.releaseAll(from: host)
    }
  }

  /// The Agents sheet's Launch tab: its agent's terminal while shown, nothing while hidden
  /// (`AgentLaunchView.content`).
  private struct LaunchTab: View {
    let isShown: Bool
    let pane: UUID
    let holds: TerminalHolds<HoldingHostView>

    var body: some View {
      if isShown {
        HoldingHost(pane: pane, holds: holds)
      } else {
        Color.clear
      }
    }
  }

  private struct SheetRoot: View {
    let recorder: Recorder
    let pane: UUID
    let holds: TerminalHolds<HoldingHostView>

    var body: some View {
      KeptTabs(selection: recorder.selection) { tab, isShown in
        switch tab {
        case .launch: LaunchTab(isShown: isShown, pane: pane, holds: holds)
        case .sessions: Text("sessions")
        }
      }
    }
  }

  /// QA 2026-09-30 (item 7): the grid behind the Agents sheet shows the agent the Launch tab launched,
  /// and a pane has one terminal. While the Launch tab is hidden the grid gets it back; when the tab
  /// shows again, the sheet takes it again.
  func testAHiddenLaunchTabGivesTheTerminalBackToTheGrid() {
    let recorder = Recorder()
    let (pane, holds, grid) = (UUID(), TerminalHolds<HoldingHostView>(), HoldingHostView())
    let (window, host) = hosted(SheetRoot(recorder: recorder, pane: pane, holds: holds))
    defer { window.close() }
    XCTAssertFalse(holds.mayShow(pane, in: grid), "the shown Launch tab holds the terminal")

    for selection in [Tab.sessions, .launch, .sessions] {
      recorder.selection = selection
      settle(host)
      XCTAssertEqual(holds.mayShow(pane, in: grid), selection == .sessions, "after switching to \(selection)")
    }
  }
}
