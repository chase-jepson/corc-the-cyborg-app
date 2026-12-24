import AppKit
import ThemeCore

// AppKit bridges for ThemeCore, in their own target so ThemeCore stays Foundation-only (SettingsCore
// depends on it; plan gate advisory).

extension ThemeColor {
  /// This color as an sRGB `NSColor`: drawn in an sRGB context it lands on exactly its hex.
  public var nsColor: NSColor {
    NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
  }
}
