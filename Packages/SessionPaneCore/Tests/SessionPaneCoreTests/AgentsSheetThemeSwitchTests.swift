import AppKit
import Observation
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI
import XCTest

@testable import SessionPaneCore

/// The Agents sheet's pattern across theme switches (rebase review, b35ecc7): the sheet background at
/// the root, `KeptTabs`, and each tab applying the content foreground inside its own body, before its
/// `onAppear`. The content foreground changes structure between System and a named theme, so above
/// the tabs it would rebuild them, and the Launch tab's sheet-open advice (A9) would run again.
///
/// Below the content foreground things are still rebuilt on a System ↔ named switch — the terminal host
/// too, as in the session grid (themes' known limit) — so the sheet must keep holding the terminal
/// through each rebuild: the new host holds it before the old one lets go of its own.
///
/// This is a stand-in built from the same parts (`KeptTabs`, `TerminalHolds`, the theme modifiers). It
/// cannot pin `AgentLaunchView` or `AgentsSheet` themselves: they live in the app, which has no test
/// target. Those two keep this order by their comments.
@MainActor
final class AgentsSheetThemeSwitchTests: XCTestCase {
  enum Tab: CaseIterable { case launch, sessions }

  @Observable
  final class State {
    var resolution = ThemeResolution.resolve(theme: .system, systemIsDark: false, editorOverride: .automatic)
  }

  final class Recorder {
    var launchAppears = 0
  }

  /// Holds the pane's terminal while it is on screen, like the app's `SessionTerminalView`: it holds on
  /// every update and lets go when it is taken down.
  struct TerminalHost: NSViewRepresentable {
    let pane: UUID
    let holds: TerminalHolds<NSView>

    func makeCoordinator() -> TerminalHolds<NSView> { holds }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
      holds.hold(pane, for: view)
    }

    static func dismantleNSView(_ view: NSView, coordinator: TerminalHolds<NSView>) {
      coordinator.releaseAll(from: view)
    }
  }

  /// `AgentLaunchView`'s shape: no host while hidden, the content foreground inside, then `onAppear`.
  struct LaunchTab: View {
    let isShown: Bool
    let pane: UUID
    let holds: TerminalHolds<NSView>
    let recorder: Recorder
    let foregroundInside: Bool

    var body: some View {
      VStack {
        if isShown {
          TerminalHost(pane: pane, holds: holds)
        } else {
          Color.clear
        }
      }
      .modifier(ContentForeground(isApplied: foregroundInside))
      .onAppear { recorder.launchAppears += 1 }
    }
  }

  struct SessionsTab: View {
    let foregroundInside: Bool

    var body: some View {
      Text("Sessions").modifier(ContentForeground(isApplied: foregroundInside))
    }
  }

  /// The content foreground, or nothing: lets the revert-check move it to the sheet's root.
  struct ContentForeground: ViewModifier {
    let isApplied: Bool

    func body(content: Content) -> some View {
      if isApplied { content.cockpitContentForeground() } else { content }
    }
  }

  /// `AgentsSheet`'s shape.
  struct Sheet: View {
    let state: State
    let pane: UUID
    let holds: TerminalHolds<NSView>
    let recorder: Recorder
    /// Where the content foreground goes: inside each tab (the app), or at the sheet's root.
    let foregroundAtRoot: Bool

    var body: some View {
      VStack {
        KeptTabs(selection: Tab.launch) { tab, isShown in
          switch tab {
          case .launch:
            LaunchTab(isShown: isShown, pane: pane, holds: holds, recorder: recorder, foregroundInside: !foregroundAtRoot)
          case .sessions:
            SessionsTab(foregroundInside: !foregroundAtRoot)
          }
        }
        // Applies the content foreground inside itself (review L3); its switch must not reach the tabs.
        SheetDoneBar(help: "Close") {}
      }
      .modifier(ContentForeground(isApplied: foregroundAtRoot))
      .cockpitSheetBackground()
      .themedRoot(state.resolution)
    }
  }

  private func settle(_ view: NSView) {
    for _ in 0..<5 {
      view.layoutSubtreeIfNeeded()
      RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.02))
    }
  }

  /// Switches System ↔ named themes with the sheet open; returns the recorder and whether the sheet
  /// held the pane's terminal after every switch.
  private func switchThemes(foregroundAtRoot: Bool) -> (Recorder, Bool) {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 300, height: 200), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let state = State()
    let pane = UUID()
    let holds = TerminalHolds<NSView>()
    let recorder = Recorder()
    let grid = NSView()  // the grid behind the sheet, which wants the same terminal
    let host = NSHostingView(
      rootView: Sheet(state: state, pane: pane, holds: holds, recorder: recorder, foregroundAtRoot: foregroundAtRoot))
    window.contentView = host
    settle(host)
    var sheetKeptTheHold = !holds.mayShow(pane, in: grid)
    for theme in [ThemeID.claudeDark, .system, .auroraDark, .system, .harborLight, .system] {
      state.resolution = ThemeResolution.resolve(theme: theme, systemIsDark: false, editorOverride: .automatic)
      settle(host)
      sheetKeptTheHold = sheetKeptTheHold && !holds.mayShow(pane, in: grid)
    }
    return (recorder, sheetKeptTheHold)
  }

  func testTheLaunchTabAppearsOnceAndKeepsItsTerminalAcrossThemeSwitches() {
    let (recorder, sheetKeptTheHold) = switchThemes(foregroundAtRoot: false)
    XCTAssertEqual(recorder.launchAppears, 1, "the sheet-open advice runs once")
    XCTAssertTrue(sheetKeptTheHold, "the grid never gets the sheet's terminal")
  }
}
