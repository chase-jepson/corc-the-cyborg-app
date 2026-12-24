import AppKit
import Observation
import SettingsCore
import ThemeCore

/// The app's one theme owner (unpublished plan "themes" §3, §17 A1/A7/A8). It resolves the theme
/// setting, the editor theme and the macOS appearance into one `ThemeResolution`, forces a named
/// theme's appearance on every Corc window, and hands each new resolution to the consumers that
/// are not SwiftUI views (terminals, the editor, running programs). Views read `resolution` through
/// `ThemedWindowRoot`.
///
/// The macOS appearance is an INPUT (A7b): on a normal launch it follows macOS; a snapshot run and a
/// headed check set it with `setSystemAppearance(isDark:)` — never by changing macOS.
@MainActor
@Observable
final class ThemeController {
  private(set) var resolution: ThemeResolution

  @ObservationIgnored private let settings: SettingsStore
  @ObservationIgnored private var systemIsDark: Bool
  /// False on a snapshot run: the harness sets `NSApp.appearance` for each shot itself.
  @ObservationIgnored private let drivesAppAppearance: Bool
  @ObservationIgnored private var consumers: [(ThemeResolution) -> Void] = []
  @ObservationIgnored private var macOSAppearanceObserver: (any NSObjectProtocol)?

  init(settings: SettingsStore, systemIsDark: Bool = ThemeController.macOSIsDark(), drivesAppAppearance: Bool) {
    self.settings = settings
    self.systemIsDark = systemIsDark
    self.drivesAppAppearance = drivesAppAppearance
    resolution = Self.resolve(settings: settings, systemIsDark: systemIsDark)
    settings.onChange(of: [.appTheme, .editorTheme]) { [weak self] _ in self?.refresh() }
    guard drivesAppAppearance else { return }
    // Before any window exists (the model is built first): the first frame is already in the theme's
    // appearance (A8), read through the app's own settings store.
    NSApplication.shared.appearance = Self.nsAppearance(resolution.forcedAppearance)
    macOSAppearanceObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("AppleInterfaceThemeChangedNotification"), object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.setSystemAppearance(isDark: Self.macOSIsDark()) }
    }
  }

  /// The macOS light/dark input changed (macOS itself, a snapshot shot, a headed check).
  func setSystemAppearance(isDark: Bool) {
    systemIsDark = isDark
    refresh()
  }

  /// Runs `perform` now with the current resolution and again after every change. For the consumers
  /// that are not views: they live as long as the app.
  func onChange(_ perform: @escaping (ThemeResolution) -> Void) {
    consumers.append(perform)
    perform(resolution)
  }

  /// The appearance a window of this theme shows: the named theme's, or `system` (the snapshot's shot
  /// appearance, or nil to follow macOS).
  func windowAppearance(system: NSAppearance?) -> NSAppearance? {
    Self.nsAppearance(resolution.forcedAppearance) ?? system
  }

  private func refresh() {
    let next = Self.resolve(settings: settings, systemIsDark: systemIsDark)
    guard next != resolution else { return }
    resolution = next
    if drivesAppAppearance {
      NSApplication.shared.appearance = Self.nsAppearance(next.forcedAppearance)
    }
    for consumer in consumers { consumer(next) }
  }

  private static func resolve(settings: SettingsStore, systemIsDark: Bool) -> ThemeResolution {
    ThemeResolution.resolve(
      theme: settings.appTheme, systemIsDark: systemIsDark, editorOverride: settings.editorTheme.override)
  }

  static func nsAppearance(_ appearance: ThemeAppearance?) -> NSAppearance? {
    switch appearance {
    case .dark: NSAppearance(named: .darkAqua)
    case .light: NSAppearance(named: .aqua)
    case nil: nil
    }
  }

  /// macOS's own light/dark, whatever Corc forces on its windows (the global `AppleInterfaceStyle`
  /// says "Dark" while dark mode is on, including in Auto).
  static func macOSIsDark() -> Bool {
    UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
  }
}
