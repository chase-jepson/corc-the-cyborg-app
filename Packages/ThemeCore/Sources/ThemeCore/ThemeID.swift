/// The five themes. Corc is the default (owner ruling 2026-10-26): the avatar's colors, in a light and a
/// dark palette that follow macOS. System is macOS light/dark and the system accent, the look before
/// Corc. The others are UseAI's palettes (owner ruling 2026-09-30).
public enum ThemeID: String, CaseIterable, Identifiable, Sendable {
  case corc
  case system
  /// Shown as "Coral Dark". The raw value is what settings already store, so it keeps its first name.
  case claudeDark
  case auroraDark
  case harborLight

  public var id: String { rawValue }

  /// The Theme menu's label: Corc first, then System, then UseAI's order.
  public var displayName: String {
    switch self {
    case .corc: "Corc (default)"
    case .system: "System"
    case .claudeDark: "Coral Dark"
    case .auroraDark: "Aurora Dark"
    case .harborLight: "Harbor Light"
    }
  }

  /// The one palette a fixed named theme forces; nil for System, and for Corc, which has one palette per
  /// appearance (`palette(systemIsDark:)`).
  public var palette: UseAIPalette? {
    switch self {
    case .system, .corc: nil
    case .claudeDark: .claudeDark
    case .auroraDark: .auroraDark
    case .harborLight: .harborLight
    }
  }
}

extension ThemeID {
  /// The palette the theme shows now: a fixed theme's own; Corc's light or dark one by the macOS
  /// appearance; nil for System.
  public func palette(systemIsDark: Bool) -> UseAIPalette? {
    self == .corc ? (systemIsDark ? .corcDark : .corcLight) : palette
  }
}

/// One look a named theme can show: a fixed theme, or one of Corc's two palettes. Tests loop over
/// `ThemeID.namedVariants` so a new theme or palette cannot be left out of a list.
public struct ThemeVariant: Sendable {
  public let theme: ThemeID
  /// The macOS appearance that selects this look (ignored by the fixed themes).
  public let systemIsDark: Bool
  public let palette: UseAIPalette
  public let name: String
}

extension ThemeID {
  /// Every fixed UseAI theme (a new `ThemeID` case joins it), Corc light and Corc dark.
  public static let namedVariants: [ThemeVariant] =
    ThemeID.allCases.filter { $0 != .system && $0 != .corc }.map {
      ThemeVariant(theme: $0, systemIsDark: false, palette: $0.palette!, name: $0.displayName)
    } + [
      ThemeVariant(theme: .corc, systemIsDark: false, palette: .corcLight, name: "Corc light"),
      ThemeVariant(theme: .corc, systemIsDark: true, palette: .corcDark, name: "Corc dark"),
    ]
}

/// Light or dark: an appearance a named theme forces, or the effective one.
public enum ThemeAppearance: String, Sendable, Equatable {
  case light
  case dark
}
