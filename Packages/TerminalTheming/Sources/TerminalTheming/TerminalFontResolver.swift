import AppKit
import SettingsCore
import TerminalCore

/// The pane font for Settings ▸ Terminal's font and size (settings plan §4, SH2).
@MainActor
public enum TerminalFontResolver {
  /// `setting`'s family when it is installed; otherwise the automatic choice — the first installed Nerd
  /// Font (so prompt icons render, `TerminalFontChoice`), else the system monospaced font. Automatic at
  /// 13 pt is the terminal font from before Settings. `make` turns a family into a font at `size`.
  public static func font(
    for setting: TerminalFontSetting, size: CGFloat, installedFamilies: [String], make: (String) -> NSFont?
  ) -> NSFont {
    if case .family(let family) = setting, installedFamilies.contains(family), let font = make(family) {
      return font
    }
    return TerminalFontChoice.firstResolvable(installedFamilies: installedFamilies, resolve: make)
      ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
  }

  /// `font(for:size:installedFamilies:make:)` with the fonts installed on this Mac.
  public static func installedFont(for setting: TerminalFontSetting, size: CGFloat) -> NSFont {
    let fonts = NSFontManager.shared
    return font(for: setting, size: size, installedFamilies: fonts.availableFontFamilies) {
      fonts.font(withFamily: $0, traits: [], weight: 5, size: size)
    }
  }

  /// The installed monospaced families, for the Font picker. Hidden system families (named with a
  /// leading ".") and icon-only "Symbols" Nerd Font families (no letters) are left out.
  public static func monospacedFamilies() -> [String] {
    let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
    let families = Set(names.compactMap { NSFont(name: $0, size: NSFont.systemFontSize)?.familyName })
    return families.filter { !$0.hasPrefix(".") && !$0.hasPrefix("Symbols") }
      .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
  }

  /// One character cell of `font`, rounded up: the layout rules that must hold whole terminal rows
  /// (a grid cell's minimum height, a pane's smallest usable size) measure with it.
  public static func cellSize(of font: NSFont) -> CGSize {
    let width = ("M" as NSString).size(withAttributes: [.font: font]).width
    return CGSize(width: ceil(width), height: ceil(font.ascender - font.descender + font.leading))
  }
}
