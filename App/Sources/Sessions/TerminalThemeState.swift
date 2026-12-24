import SessionPaneCore
import TerminalCore
import TerminalTheming
import ThemeCore

/// The terminals' side of the app theme (unpublished plan "themes" §7, TH2): what every pane's
/// terminal shows, and what running programs are told about it.
enum TerminalThemeState {
  /// The colors every pane's terminal shows now. Read-loop color answers (Codex and shell panes) and
  /// `COLORFGBG` for each launch come from here, so a pane started after a switch hears the new colors.
  static let liveColors = LiveTerminalColors(.swiftTermDefaults)

  /// Variables for each launch: `COLORFGBG` from the terminal colors of that moment (the TH4a probe:
  /// Claude draws its first frame in the right theme with it). `SessionLauncher.environmentAtLaunch`.
  @Sendable static func launchEnvironment() -> [String: String] {
    let background = liveColors.colors.background
    let isDark = !ThemeColor(
      red: Double(background.red) / 65535, green: Double(background.green) / 65535,
      blue: Double(background.blue) / 65535
    ).isLight
    return ["COLORFGBG": isDark ? "15;0" : "0;15"]
  }

  /// Follows the app theme: re-colors every terminal view, updates the colors programs are answered
  /// with, then — when the terminals turn between dark and light — tells each program that asked
  /// (mode 2031; Claude Code re-reads the background and re-themes live).
  @MainActor
  static func follow(_ theme: ThemeController) {
    var wasDark: Bool?
    theme.onChange { resolution in
      TerminalViewStore.shared.apply(resolution.terminal)
      liveColors.colors = TerminalThemeApplier.reportedColors(for: resolution.terminal)
      let isDark = resolution.terminalIsDark
      if let wasDark, wasDark != isDark {
        LiveSessionRegistries.shared.reportColorScheme(isDark: isDark)
      }
      wasDark = isDark
    }
  }
}
