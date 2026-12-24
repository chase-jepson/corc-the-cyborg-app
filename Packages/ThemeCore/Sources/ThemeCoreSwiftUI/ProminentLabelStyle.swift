import AppKit
import SwiftUI
import ThemeCore

/// The label color of a window's one prominent (tinted) primary action, the toolbar's New Session
/// button (`ProminentLabel`, QA F1). It keeps macOS's own white where white reaches `whiteMinimum` on
/// the tint the button fills with: the Mac's accent under System, the control tint in a named theme.
/// Below that it is dark: a named theme's text-on-accent, black under System. An inactive window or a
/// disabled button fills it grey, and there the label stays the system's too. Set it on the label
/// itself (inside the button), where it wins over the button style's white.
public struct ProminentLabelStyle: ShapeStyle {
  private let whiteMinimum: Double

  public init(whiteMinimum: Double = ProminentLabel.whiteMinimum) {
    self.whiteMinimum = whiteMinimum
  }

  public func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
    guard environment.appearsActive, environment.isEnabled else { return AnyShapeStyle(.foreground) }
    let roles = environment.cockpitTheme.roles
    // A named theme's control tint; under System the Mac's accent (dark if it cannot be read).
    guard let tint = roles.ink(.controlTint).themeColor ?? Self.accent(in: environment) else {
      return AnyShapeStyle(ProminentLabel.dark.swiftUIColor)
    }
    let dark = roles.ink(.textOnAccent).themeColor ?? ProminentLabel.dark
    let ink = ProminentLabel.ink(on: tint, dark: dark, whiteMinimum: whiteMinimum)
    return ink == ProminentLabel.light ? AnyShapeStyle(.foreground) : AnyShapeStyle(ink.swiftUIColor)
  }

  /// The Mac's accent color in `environment`'s appearance, in sRGB.
  static func accent(in environment: EnvironmentValues) -> ThemeColor? {
    let resolved = Color.accentColor.resolve(in: environment)
    guard let srgb = NSColor(cgColor: resolved.cgColor)?.usingColorSpace(.sRGB) else { return nil }
    return ThemeColor(
      red: Double(srgb.redComponent), green: Double(srgb.greenComponent), blue: Double(srgb.blueComponent))
  }
}

/// `base` (a prominent style) with its label in `ProminentLabelStyle`. The label color is set inside
/// the button, on the label, where it wins over the style's own white.
public struct ProminentLabelButtonStyle<Base: PrimitiveButtonStyle>: PrimitiveButtonStyle {
  private let base: Base
  private let whiteMinimum: Double

  public init(_ base: Base, whiteMinimum: Double = ProminentLabel.whiteMinimum) {
    self.base = base
    self.whiteMinimum = whiteMinimum
  }

  public func makeBody(configuration: Configuration) -> some View {
    Button(role: configuration.role, action: configuration.trigger) {
      configuration.label.foregroundStyle(ProminentLabelStyle(whiteMinimum: whiteMinimum))
    }
    .buttonStyle(base)
  }
}
