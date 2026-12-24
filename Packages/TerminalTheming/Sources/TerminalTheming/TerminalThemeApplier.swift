import AppKit
import SwiftTerm
import TerminalCore
import ThemeCore
import ThemeCoreAppKit

/// A fresh `TerminalView`'s own colors, captured once, so System dark can put a themed view back exactly
/// (the caret stays the dynamic `selectedControlColor`, never a resolved RGB — A13).
@MainActor
public struct TerminalViewDefaults {
  let foreground: NSColor
  let background: NSColor
  let caret: NSColor
  let caretText: NSColor?
  let selectionBackground: NSColor
  let selectionForeground: NSColor

  public init(capturingFrom view: TerminalView) {
    foreground = view.nativeForegroundColor
    background = view.nativeBackgroundColor
    caret = view.caretColor
    caretText = view.caretTextColor
    selectionBackground = view.selectedTextBackgroundColor
    selectionForeground = view.selectedTextForegroundColor
  }

  /// Read from a throwaway view built the way the app builds its panes.
  public static func capture() -> TerminalViewDefaults {
    TerminalViewDefaults(capturingFrom: TerminalView(frame: .zero))
  }
}

/// Sets a pane's SwiftTerm colors. Never touches the font or the frame, so applying never resizes the
/// terminal (no SIGWINCH).
@MainActor
public enum TerminalThemeApplier {
  /// Applies `palette`; nil restores `defaults` (System dark: today's untouched view). SwiftTerm redraws
  /// every cell, scrollback included.
  public static func apply(_ palette: TerminalPalette?, to view: TerminalView, defaults: TerminalViewDefaults) {
    guard let palette else {
      view.nativeForegroundColor = defaults.foreground
      view.nativeBackgroundColor = defaults.background
      view.installColors(Color.terminalAppColors)
      view.caretColor = defaults.caret
      view.caretTextColor = defaults.caretText
      view.selectedTextBackgroundColor = defaults.selectionBackground
      view.selectedTextForegroundColor = defaults.selectionForeground
      return
    }
    view.nativeForegroundColor = nsColor(palette.foreground)
    view.nativeBackgroundColor = nsColor(palette.background)
    view.installColors(palette.ansi.map(terminalColor))
    view.caretColor = palette.caret.map(nsColor) ?? defaults.caret
    view.caretTextColor = palette.caretText.map(nsColor) ?? defaults.caretText
    view.selectedTextBackgroundColor = palette.selectionBackground.map(nsColor) ?? defaults.selectionBackground
    view.selectedTextForegroundColor = palette.selectionForeground.map(nsColor) ?? defaults.selectionForeground
  }

  /// The `OSC 10/11` colors a view shows after `apply(palette)` — what the read-loop responder must
  /// answer so a program asking before the view exists hears the same (see `TerminalColorQueryResponder`).
  /// SwiftTerm converts the view's colors to 16 bits by truncation; this uses the same conversion.
  public static func reportedColors(for palette: TerminalPalette?) -> TerminalColors {
    guard let palette else { return .swiftTermDefaults }
    return TerminalColors(foreground: reported(palette.foreground), background: reported(palette.background))
  }

  static func nsColor(_ color: ThemeColor) -> NSColor { color.nsColor }

  static func terminalColor(_ color: ThemeColor) -> Color {
    Color(red: channel16(color.red), green: channel16(color.green), blue: channel16(color.blue))
  }

  private static func channel16(_ unit: Double) -> UInt16 {
    UInt16((min(max(unit, 0), 1) * 65535).rounded())
  }

  /// SwiftTerm's `NSColor.getTerminalColor()`: sRGB components times 65535, truncated.
  private static func reported(_ color: ThemeColor) -> TerminalColors.RGB {
    var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
    nsColor(color).usingColorSpace(.sRGB)!.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
    func truncated(_ value: CGFloat) -> UInt16 { UInt16(min(max(value, 0), 1) * 65535) }
    return TerminalColors.RGB(red: truncated(red), green: truncated(green), blue: truncated(blue))
  }
}
