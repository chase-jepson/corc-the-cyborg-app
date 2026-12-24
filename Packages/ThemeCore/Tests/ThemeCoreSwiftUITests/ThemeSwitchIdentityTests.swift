import AppKit
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI
import XCTest

/// A theme switch recolors a window; it never rebuilds it. A modifier that wraps its content in an
/// `if`/`else` gives that content a new identity when the branch flips, so crossing System ↔ a named
/// theme would throw away every view and every `@State` model below it (the session grid, the file
/// workspace with its unsaved edits). A probe below each modifier counts how often SwiftUI makes it.
/// The content foreground must branch (`CockpitContentForeground`); a view that applies it inside its
/// own body keeps its `@State`.
@MainActor
final class ThemeSwitchIdentityTests: XCTestCase {
  @Observable
  final class Holder {
    var resolution = ThemeResolution.resolve(theme: .system, systemIsDark: false, editorOverride: .automatic)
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

  struct Root<Wrapped: View>: View {
    let holder: Holder
    let wrapped: Wrapped
    var body: some View { wrapped.themedRoot(holder.resolution) }
  }

  private var windows: [NSWindow] = []

  override func tearDown() async throws {
    windows.forEach { $0.close() }
    windows = []
    try await super.tearDown()
  }

  /// Hosts `wrap(probe)` under a themed root, switches System → Coral Dark → System → Aurora Dark →
  /// Harbor Light → System, and returns how often the probe was made.
  private func makesAcrossSwitches(_ wrap: @escaping (Probe) -> some View) -> Int {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 120, height: 60), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    windows.append(window)
    let holder = Holder()
    let counter = Counter()
    window.contentView = NSHostingView(rootView: Root(holder: holder, wrapped: wrap(Probe(counter: counter))))
    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    let steps: [(ThemeID, Bool)] = [
      (.claudeDark, false), (.system, false), (.auroraDark, false), (.corc, false), (.corc, true), (.harborLight, false),
      (.system, false),
    ]
    for (theme, systemIsDark) in steps {
      holder.resolution = ThemeResolution.resolve(theme: theme, systemIsDark: systemIsDark, editorOverride: .automatic)
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    return counter.makes
  }

  func testTheWindowRootKeepsItsViewsAcrossThemeSwitches() {
    XCTAssertEqual(makesAcrossSwitches { $0 }, 1)
  }

  func testAContentStripKeepsItsViewsAcrossThemeSwitches() {
    XCTAssertEqual(makesAcrossSwitches { $0.cockpitStrip() }, 1)
  }

  func testASettingsFormKeepsItsViewsAcrossThemeSwitches() {
    XCTAssertEqual(makesAcrossSwitches { $0.cockpitFormBackground() }, 1)
  }

  /// A sheet whose tabs apply the content foreground themselves (the Agents sheet's kept tabs) takes
  /// only the background at its root, which never rebuilds them.
  func testASheetBackgroundKeepsItsViewsAcrossThemeSwitches() {
    XCTAssertEqual(makesAcrossSwitches { $0.cockpitSheetBackground() }, 1)
  }

  /// The pattern's other half: a lifecycle modifier outside the content foreground runs once across
  /// theme switches (the Launch tab's sheet-open advice, A9); one inside it would run again on each
  /// System ↔ named flip.
  func testAnOnAppearOutsideTheContentForegroundRunsOnce() {
    let appears = Counter()
    _ = makesAcrossSwitches { _ in Text("x").cockpitContentForeground().onAppear { appears.makes += 1 } }
    XCTAssertEqual(appears.makes, 1)
  }

  final class Seen {
    var ids: Set<UUID> = []
  }

  /// The pane roots' pattern: the `@State` lives on the view, the content foreground inside its body.
  struct StateOwner: View {
    let seen: Seen
    @State private var id = UUID()
    var body: some View {
      seen.ids.insert(id)
      return Text("x").cockpitContentForeground()
    }
  }

  func testAViewThatAppliesTheContentForegroundInsideItsBodyKeepsItsState() {
    let seen = Seen()
    _ = makesAcrossSwitches { _ in StateOwner(seen: seen) }
    XCTAssertEqual(seen.ids.count, 1, "the owner's @State survived every switch")
  }
}
