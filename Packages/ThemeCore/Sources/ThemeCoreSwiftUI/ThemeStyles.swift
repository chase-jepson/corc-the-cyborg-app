import AppKit
import SwiftUI
import ThemeCore
import ThemeCoreAppKit

// The SwiftUI side of themes (plan §3, §5, §17 A4/A5/A14): the resolved theme in the environment, one
// ShapeStyle per role that draws today's exact system style under System, and the modifiers the app's
// roots and content strips use.

private struct CockpitThemeKey: EnvironmentKey {
  static let defaultValue = ThemeResolution.resolve(theme: .system, systemIsDark: false, editorOverride: .automatic)
}

extension EnvironmentValues {
  /// The theme the views below draw in. Set once, at each window's root (`themedRoot`).
  public var cockpitTheme: ThemeResolution {
    get { self[CockpitThemeKey.self] }
    set { self[CockpitThemeKey.self] = newValue }
  }
}

extension ThemeColor {
  /// This color in SwiftUI, sRGB.
  public var swiftUIColor: Color {
    Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
  }
}

extension SystemInk {
  /// Exactly the style the app drew before themes existed.
  var shapeStyle: AnyShapeStyle {
    switch self {
    case .windowBackground: AnyShapeStyle(Color(nsColor: .windowBackgroundColor))
    // Only for completeness: content strips switch through `CockpitStripBackground`, never a ShapeStyle
    // that resolves to a material (A4: a material cannot be told apart from its absence in a picture).
    case .barMaterial: AnyShapeStyle(.bar)
    case .separator: AnyShapeStyle(Color(nsColor: .separatorColor))
    case .primary: AnyShapeStyle(.primary)
    case .secondary: AnyShapeStyle(.secondary)
    case .tertiary: AnyShapeStyle(.tertiary)
    case .quaternary: AnyShapeStyle(.quaternary)
    case .secondaryColor: AnyShapeStyle(Color.secondary)
    case .placeholderText: AnyShapeStyle(Color(nsColor: .placeholderTextColor))
    case .accent: AnyShapeStyle(Color.accentColor)
    case .selectedContentBackground: AnyShapeStyle(Color(nsColor: .selectedContentBackgroundColor))
    case .green: AnyShapeStyle(Color.green)
    case .orange: AnyShapeStyle(Color.orange)
    case .red: AnyShapeStyle(Color.red)
    case .gray: AnyShapeStyle(Color.gray)
    case .unmodified: AnyShapeStyle(.foreground)
    }
  }
}

extension ThemeInk {
  /// The style this ink draws with: a system style (at its opacity) or a fixed theme color.
  public var shapeStyle: AnyShapeStyle {
    switch self {
    case .system(let ink, let opacity):
      opacity == 1 ? ink.shapeStyle : AnyShapeStyle(ink.shapeStyle.opacity(opacity))
    case .color(let color):
      AnyShapeStyle(color.swiftUIColor)
    }
  }

  /// A named theme's fixed color; nil for a system ink.
  var themeColor: ThemeColor? {
    if case .color(let color) = self { color } else { nil }
  }

  /// The ink as a `Color`, for the APIs that take one (a status dot's color, a stroke). A system ink
  /// maps to the same `Color` the app used; the hierarchical and material inks have no single color.
  public var color: Color? {
    switch self {
    case .color(let color): color.swiftUIColor
    case .system(let ink, let opacity):
      Self.color(of: ink).map { opacity == 1 ? $0 : $0.opacity(opacity) }
    }
  }

  private static func color(of ink: SystemInk) -> Color? {
    switch ink {
    case .windowBackground: Color(nsColor: .windowBackgroundColor)
    case .separator: Color(nsColor: .separatorColor)
    case .secondaryColor: .secondary
    case .placeholderText: Color(nsColor: .placeholderTextColor)
    case .accent: .accentColor
    case .selectedContentBackground: Color(nsColor: .selectedContentBackgroundColor)
    case .green: .green
    case .orange: .orange
    case .red: .red
    case .gray: .gray
    case .barMaterial, .primary, .secondary, .tertiary, .quaternary, .unmodified: nil
    }
  }
}

/// A role's style in the theme of the view drawing it. On a selected row of a named theme
/// (`backgroundProminence == .increased`) text roles switch to macOS's selected-text color: a focused
/// list fills that row with macOS's own selection color (the Mac's accent, not the theme's — the root
/// tint does not reach it), so the theme's text-on-accent could be near-black on it (M1). System keeps
/// SwiftUI's own switch, which draws the same color.
public struct ThemeRoleStyle: ShapeStyle {
  public let role: ThemeRole

  public init(_ role: ThemeRole) {
    self.role = role
  }

  static let textRoles: Set<ThemeRole> = [.text, .secondaryText, .tertiaryText, .placeholderText, .idle]

  public func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
    let theme = environment.cockpitTheme
    if theme.theme != .system, environment.backgroundProminence == .increased, Self.textRoles.contains(role) {
      return AnyShapeStyle(Color(nsColor: .alternateSelectedControlTextColor))
    }
    return theme.roles.ink(role).shapeStyle
  }
}

/// A role exactly as System draws it, whatever the window's theme: for the navigation layer — the
/// toolbar, both sidebars, popovers — which the system owns in every theme (A14.1). Only the forced
/// appearance and the tint reach it, so its status colors (an error line, a Waiting dot) are System's.
public struct SystemRoleStyle: ShapeStyle {
  public let role: ThemeRole

  public init(_ role: ThemeRole) {
    self.role = role
  }

  public func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
    RoleTable.system.ink(role).shapeStyle
  }
}

// The modifiers below keep ONE view structure for every theme: an `if`/`else` around `content` gives
// it a new identity when System ↔ a named theme flips, and SwiftUI then rebuilds every view and `@State`
// model below it (the session grid, the file workspace and its unsaved edits). A style that must be
// absent under System goes on a leaf in `.background`, where a branch rebuilds nothing but the leaf.
// The one exception is `CockpitContentForeground` (see there).

/// Behind a content strip (pane titles, session cell headers, the editor tab strip, the find bar):
/// today's `.bar` material under System, exactly as before (A4), the theme's card color otherwise.
public struct CockpitStripBackground: ViewModifier {
  @Environment(\.cockpitTheme) private var theme

  public init() {}

  public func body(content: Content) -> some View {
    let card = theme.roles.ink(.contentStrip).themeColor
    content.background(card.map { AnyShapeStyle($0.swiftUIColor) } ?? AnyShapeStyle(.bar))
  }
}

/// A window's root: the theme in the environment and, for a named theme, the control tint (A14.4) and
/// the window background the glass samples (A14.1). System adds nothing: today's windows.
public struct ThemedRoot: ViewModifier {
  let resolution: ThemeResolution

  public init(_ resolution: ThemeResolution) {
    self.resolution = resolution
  }

  public func body(content: Content) -> some View {
    let isSystem = resolution.theme == .system
    content
      .environment(\.cockpitTheme, resolution)
      .tint(isSystem ? nil : resolution.roles.ink(.controlTint).color)
      .background(WindowBackground(color: isSystem ? nil : resolution.roles.ink(.windowBackground).themeColor))
  }
}

/// The content layer's text colors for a named theme (A14.2): applied below the view that carries the
/// toolbar, at Help's detail and at each sheet's root — never at the window root, so toolbar items and
/// sidebars keep the system's. Three styles would switch SF Symbols to palette rendering (A9), so
/// symbols stay monochrome. System adds nothing.
///
/// The three levels are text, muted text and the control level (`ControlLevelStyle`) — not a third text
/// color: SwiftUI fills a bordered button's bezel with the third level and draws its label in the first,
/// so a text-strength third level made every content button unreadable (H1). Text in the third level
/// names its role (`ThemeRoleStyle(.tertiaryText)`).
///
/// This one MUST branch: any three-level foreground style, even `.primary`, `.secondary`, `.tertiary`,
/// replaces a control's own (a bordered button's bezel, a symbol), so System could not draw today's
/// pixels (`testSystemControlsAddNothing`), and SwiftUI has no "no style" value for three levels. So
/// a System ↔ named switch rebuilds what is below it: apply it INSIDE the view that owns `@State`
/// worth keeping (the pane roots), never above it.
public struct CockpitContentForeground: ViewModifier {
  @Environment(\.cockpitTheme) private var theme

  public init() {}

  public func body(content: Content) -> some View {
    if theme.theme == .system {
      content
    } else {
      content
        .foregroundStyle(ThemeRoleStyle(.text), ThemeRoleStyle(.secondaryText), ControlLevelStyle())
        .symbolRenderingMode(.monochrome)
    }
  }
}

/// The content layer's third level in a named theme. An enabled control fills its bezel with it: the
/// faint control fill. A disabled one draws its LABEL in it (and its bezel at about half), so there it
/// is the dimmed disabled-control ink instead (review N1: at the control fill a disabled label read
/// 1.1:1 and the button looked like an empty capsule).
struct ControlLevelStyle: ShapeStyle {
  func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
    environment.cockpitTheme.roles.ink(environment.isEnabled ? .controlFill : .disabledControl).shapeStyle
  }
}

/// `.borderless`, and in a named theme a disabled button's label dims the way macOS dims it under
/// System. A borderless button draws its label in the content layer's first level, the theme text, and
/// that level never dims: System does not dim text, labels or rows in a disabled container (measured),
/// so the text levels must not either. So a disabled borderless button read at full strength (about 14:1
/// where System draws about 2.6). Enabled, or under System, it is exactly `.borderless`.
/// Content-layer icon buttons that can be disabled use `.cockpitBorderless`.
public struct CockpitBorderlessButtonStyle: PrimitiveButtonStyle {
  public init() {}

  public func makeBody(configuration: Configuration) -> some View {
    Button(configuration).buttonStyle(.borderless).modifier(NamedDisabledDimming())
  }
}

extension PrimitiveButtonStyle where Self == CockpitBorderlessButtonStyle {
  /// `.borderless` that dims when disabled in a named theme (`CockpitBorderlessButtonStyle`).
  public static var cockpitBorderless: CockpitBorderlessButtonStyle { CockpitBorderlessButtonStyle() }
}

/// The disabled-control weight (35 %) as opacity, on a disabled control in a named theme; full opacity
/// otherwise. One structure in every state: only the value changes.
struct NamedDisabledDimming: ViewModifier {
  @Environment(\.cockpitTheme) private var theme
  @Environment(\.isEnabled) private var isEnabled

  func body(content: Content) -> some View {
    content.opacity(theme.theme != .system && !isEnabled ? RoleTable.namedDisabledControlOpacity : 1)
  }
}

/// A sheet's root: the content layer's text colors and, for a named theme, the theme background behind
/// the sheet (A14.1: sheet content is themed). System adds nothing.
public struct CockpitSheet: ViewModifier {
  public init() {}

  public func body(content: Content) -> some View {
    content.cockpitContentForeground().cockpitSheetBackground()
  }
}

/// Only the sheet's background, for a sheet whose views apply the content foreground inside their own
/// bodies, below the `@State` they keep across a theme switch (the Agents sheet's kept tabs). One
/// structure in every theme; System adds nothing.
public struct CockpitSheetBackground: ViewModifier {
  @Environment(\.cockpitTheme) private var theme

  public init() {}

  public func body(content: Content) -> some View {
    content.background(SheetBackground(color: theme.roles.ink(.windowBackground).themeColor))
  }
}

/// Settings forms (A14.3): the standard grouped Form with system rows; a named theme hides the form's
/// own background so the themed window background shows around the rows. System adds nothing.
public struct CockpitFormBackground: ViewModifier {
  @Environment(\.cockpitTheme) private var theme

  public init() {}

  public func body(content: Content) -> some View {
    content.scrollContentBackground(theme.theme == .system ? .automatic : .hidden)
  }
}

/// Sets the hosting `NSWindow`'s background color; nil puts back the color the window had before a
/// theme first changed it (and changes nothing if none did).
struct HostWindowBackground: NSViewRepresentable {
  let color: NSColor?

  func makeNSView(context: Context) -> WindowView { WindowView() }

  func updateNSView(_ view: WindowView, context: Context) {
    view.color = color
    view.apply()
  }

  final class WindowView: NSView {
    var color: NSColor?
    /// Each window's own color, kept per window rather than per view: a root rebuilt on the same
    /// window (a new view) would otherwise take the theme's color for the window's own (review L1).
    private static let originals = NSMapTable<NSWindow, NSColor>.weakToStrongObjects()

    // Never takes a click from the window content in front of it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      apply()
    }

    func apply() {
      guard let window else { return }
      let originals = Self.originals
      if let color {
        if originals.object(forKey: window) == nil { originals.setObject(window.backgroundColor, forKey: window) }
        window.backgroundColor = color
      } else if let original = originals.object(forKey: window) {
        window.backgroundColor = original
        originals.removeObject(forKey: window)
      }
    }
  }
}

/// A named theme's window background, from a leaf behind the root: the window container background the
/// glass samples (SwiftUI-managed windows) and the hosting window's own color (which also covers
/// AppKit-hosted windows, like the snapshot harness's). Nil (System) sets nothing, or puts back the
/// window color a named theme replaced.
private struct WindowBackground: View {
  let color: ThemeColor?

  var body: some View {
    // The host view stays put across switches (it remembers the color to put back); only the
    // container-background leaf behind it comes and goes.
    HostWindowBackground(color: color?.nsColor).background {
      if let color, #available(macOS 15, *) {
        Color.clear.containerBackground(color.swiftUIColor, for: .window)
      }
    }
  }
}

/// A named theme's sheet background, from a leaf behind the sheet's root. Nil (System) sets nothing.
private struct SheetBackground: View {
  let color: ThemeColor?

  var body: some View {
    if let color {
      Color.clear.presentationBackground(color.swiftUIColor)
    } else {
      Color.clear
    }
  }
}

extension View {
  /// A window root in `resolution`'s theme (`ThemedRoot`).
  public func themedRoot(_ resolution: ThemeResolution) -> some View {
    modifier(ThemedRoot(resolution))
  }

  /// A content strip's background (`CockpitStripBackground`).
  public func cockpitStrip() -> some View {
    modifier(CockpitStripBackground())
  }

  /// The content layer's text colors (`CockpitContentForeground`).
  public func cockpitContentForeground() -> some View {
    modifier(CockpitContentForeground())
  }

  /// A sheet's root (`CockpitSheet`).
  public func cockpitSheet() -> some View {
    modifier(CockpitSheet())
  }

  /// A sheet's background alone (`CockpitSheetBackground`).
  public func cockpitSheetBackground() -> some View {
    modifier(CockpitSheetBackground())
  }

  /// A Settings form's background (`CockpitFormBackground`).
  public func cockpitFormBackground() -> some View {
    modifier(CockpitFormBackground())
  }
}
