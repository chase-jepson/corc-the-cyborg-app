import Foundation

/// Which installed font family a pane's terminal draws with. Shell prompts (starship,
/// powerlevel10k) draw private-use Nerd Font icons — powerline arrows, the git branch glyph — that the
/// system monospaced font lacks, so they render as empty boxes. A pane therefore prefers an installed
/// Nerd Font, and keeps the system font only when none is installed.
public enum TerminalFontChoice {
  /// Well-known Nerd Fonts, most preferred first. "Mono" variants keep every icon one cell wide.
  public static let knownFamilies = [
    "MesloLGS Nerd Font Mono",
    "MesloLGS NF",
    "JetBrainsMono Nerd Font Mono",
    "Hack Nerd Font Mono",
    "FiraCode Nerd Font Mono",
  ]

  /// Installed families to try, best first; empty means the system monospaced font. The known list
  /// comes first in its own order, then any other "Nerd Font Mono" family, then plain "Nerd Font"
  /// ones. Never a "Propo" (proportional) family, which breaks the terminal's cell grid, and never an
  /// icon-only "Symbols" family, whose missing letters give SwiftTerm a wrong cell width.
  public static func preferredFamilies(installedFamilies: [String]) -> [String] {
    let installed = Set(installedFamilies)
    let known = knownFamilies.filter(installed.contains)
    let others = installed.subtracting(known).sorted().filter {
      $0.contains("Nerd Font") && !$0.hasSuffix("Propo") && !$0.hasPrefix("Symbols")
    }
    let mono = others.filter { $0.hasSuffix("Nerd Font Mono") }
    return known + mono + others.filter { !mono.contains($0) }
  }

  /// The first preferred family that `resolve` turns into a font (e.g. one with a regular face), so a
  /// family that fails to load falls through to the next installed Nerd Font, not to the system font.
  public static func firstResolvable<Font>(
    installedFamilies: [String], resolve: (String) -> Font?
  ) -> Font? {
    for family in preferredFamilies(installedFamilies: installedFamilies) {
      if let font = resolve(family) { return font }
    }
    return nil
  }
}
