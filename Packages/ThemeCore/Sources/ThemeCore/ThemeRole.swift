/// A color job in the content layer (plan §5 after amendments A4 and A14). The navigation layer —
/// toolbar, sidebars, Settings tab bar, popovers, menus, alerts, standard controls — has no role: the
/// system draws it in every theme, reached only by the forced appearance and the tint.
public enum ThemeRole: String, CaseIterable, Sendable {
  // Surfaces
  /// Window and content background (`CockpitStyle.surface`; the window background in named themes).
  case windowBackground
  /// The four content strips: pane titles, session cell headers, the editor tab strip, the find bar.
  case contentStrip
  case separator

  // Text
  case text
  /// `.secondary`.
  case secondaryText
  /// Text in the third level (`.tertiary` today); in a named theme the views name this role, because
  /// the content layer's third level is `controlFill`.
  case tertiaryText
  case placeholderText
  /// Labels on an app-drawn accent fill. (A selected list row is filled by macOS, so its labels take
  /// macOS's selected-text color instead.)
  case textOnAccent
  /// The content layer's third hierarchical level, which SwiftUI fills a bordered button's bezel (and
  /// other control backgrounds) with. Only a named theme sets it (System's content layer adds nothing).
  case controlFill
  /// The third level on a DISABLED control, which SwiftUI draws the label in (and the bezel at about
  /// half): a dimmed label, not the faint control fill.
  case disabledControl

  // Accent
  /// App-drawn accents: the focus border, "Selected", selection fills. UseAI's exact accent.
  case accent
  /// The root `.tint` system controls take: the accent darkened for white labels (`ControlTint`).
  /// System adds no tint at all.
  case controlTint
  /// The active editor tab's fill.
  case selectionTint

  // Status
  /// "Working", a running agent's dot.
  case success
  /// A usage bar under 75 % (P11: the theme's success color in named themes).
  case usageNormal
  /// "Waiting", warnings, a usage bar at 75 %.
  case warning
  case errorText
  /// A usage bar at 90 %.
  case criticalFill
  /// "Idle", "Exited", a stopped agent's dot.
  case idle

  // Tints and fills
  /// Behind the missing-folder banner.
  case missingFolderTint
  /// Behind the save-conflict banner.
  case saveConflictTint
  /// Behind the Git panel's error line.
  case gitErrorTint
  case barTrack
  /// The full `.quaternary` fill behind the read-only notice.
  case subtleFill
  /// Behind Help code blocks and callouts (`.quaternary` at 50 % today).
  case helpBlockFill
  /// A Help key cap's fill (`.quaternary` at 60 % today) and its outline (`.quaternary`).
  case keyCapFill
  case keyCapBorder
  /// The branch chip in a session header.
  case chipFill
  /// A diff hunk header.
  case hunkFill
  case diffAdded
  case diffRemoved
}

/// A system color exactly as the app draws it today. The app layer turns each into the same SwiftUI
/// or AppKit value it uses now, so System is today's look by construction (A4).
public enum SystemInk: String, Sendable {
  /// `NSColor.windowBackgroundColor`.
  case windowBackground
  /// The `.bar` material.
  case barMaterial
  /// `NSColor.separatorColor`.
  case separator
  /// The hierarchical styles (`.primary` … `.quaternary`): levels of the current foreground style.
  case primary
  case secondary
  case tertiary
  case quaternary
  /// `Color.secondary`, a fixed color — not the hierarchical `.secondary` (status dots, the chip).
  case secondaryColor
  /// `NSColor.placeholderTextColor`.
  case placeholderText
  /// `Color.accentColor`.
  case accent
  /// `NSColor.selectedContentBackgroundColor`.
  case selectedContentBackground
  /// SwiftUI's `.green`, `.orange`, `.red`, `.gray`.
  case green
  case orange
  case red
  case gray
  /// No color set at all: the system's own choice (for example a prominent button's label).
  case unmodified
}

/// What a role draws with: a system ink at an opacity (System, and the navigation layer), or a fixed
/// theme color (which carries its own alpha).
public enum ThemeInk: Sendable, Equatable {
  case system(SystemInk, opacity: Double)
  case color(ThemeColor)

  static func system(_ ink: SystemInk) -> ThemeInk { .system(ink, opacity: 1) }
}

/// Each role's ink for one theme.
public struct RoleTable: Sendable, Equatable {
  private let inks: [ThemeRole: ThemeInk]

  public func ink(_ role: ThemeRole) -> ThemeInk {
    guard let ink = inks[role] else { preconditionFailure("no ink for \(role)") }
    return ink
  }

  /// Named themes' fills that sit under muted text (read-only notice, chip, hunk header): track at 25 %,
  /// so muted text keeps 4.5:1 on a card (A6: at 50 % Coral Dark's muted drops to 4.27).
  public static let subtleFillOpacity = 0.25
  /// Named themes' save-conflict tint: 8 %, so the banner's muted caption keeps 4.5:1 (at today's 12 %
  /// Coral Dark's reads 4.34 — found by `ThemeContrastTests`). Its warning label stays ≥ 4.9.
  public static let namedSaveConflictTintOpacity = 0.08
  /// Named themes' diff tints: 10 %, so the muted +/- marker keeps 4.5:1 (A6: at 15 % Coral Dark's is
  /// 4.22). System keeps today's 15 %.
  public static let namedDiffTintOpacity = 0.10
  /// Named themes' control fill: the theme text at 5 % draws a bordered button's bezel within a level or
  /// two of macOS's own bezel on the theme background (measured in all three themes), so labels keep the
  /// system's contrast. A text color there (the muted color) drew a solid grey bezel (H1: 2.3–2.7:1).
  public static let namedControlFillOpacity = 0.05
  /// Named themes' disabled-control ink: the theme text at 35 % reads as a dimmed label as well as
  /// today's System button in the same appearance (about 2.5:1 dark, 1.7:1 light, measured), and draws
  /// the disabled bezel at about half of it, well short of a solid block. At the control fill's 5 % a
  /// disabled label vanished (review N1: about 1.1:1).
  public static let namedDisabledControlOpacity = 0.35

  /// Today's inks, one per role (A4). Tints keep their per-site opacities.
  public static let system = RoleTable(inks: [
    .windowBackground: .system(.windowBackground),
    .contentStrip: .system(.barMaterial),
    .separator: .system(.separator),
    .text: .system(.primary),
    .secondaryText: .system(.secondary),
    .tertiaryText: .system(.tertiary),
    .placeholderText: .system(.placeholderText),
    .textOnAccent: .system(.unmodified),
    .controlFill: .system(.tertiary),
    .disabledControl: .system(.tertiary),
    .accent: .system(.accent),
    .controlTint: .system(.unmodified),
    .selectionTint: .system(.selectedContentBackground, opacity: 0.25),
    .success: .system(.green),
    .usageNormal: .system(.accent),
    .warning: .system(.orange),
    .errorText: .system(.red),
    .criticalFill: .system(.red),
    .idle: .system(.secondaryColor),
    .missingFolderTint: .system(.orange, opacity: 0.15),
    .saveConflictTint: .system(.orange, opacity: 0.12),
    .gitErrorTint: .system(.red, opacity: 0.08),
    .barTrack: .system(.quaternary),
    .subtleFill: .system(.quaternary),
    .helpBlockFill: .system(.quaternary, opacity: 0.5),
    .keyCapFill: .system(.quaternary, opacity: 0.6),
    .keyCapBorder: .system(.quaternary),
    .chipFill: .system(.secondaryColor, opacity: 0.15),
    .hunkFill: .system(.gray, opacity: 0.1),
    .diffAdded: .system(.green, opacity: 0.15),
    .diffRemoved: .system(.red, opacity: 0.15),
  ])

  /// A named theme's inks: UseAI's roles, plus the derived fills above.
  public static func named(_ palette: UseAIPalette) -> RoleTable {
    let diff = DiffColors.forAppearance(palette.appearance)
    let subtle = palette.track.opacity(subtleFillOpacity)
    return RoleTable(inks: [
      .windowBackground: .color(palette.bg),
      .contentStrip: .color(palette.card),
      .separator: .color(palette.cardBorder),
      .text: .color(palette.text),
      .secondaryText: .color(palette.muted),
      .tertiaryText: .color(palette.muted),
      .placeholderText: .color(palette.muted),
      .textOnAccent: .color(palette.accentContrast),
      .controlFill: .color(palette.text.opacity(namedControlFillOpacity)),
      .disabledControl: .color(palette.text.opacity(namedDisabledControlOpacity)),
      .accent: .color(palette.accent),
      .controlTint: .color(palette.controlTint),
      .selectionTint: .color(palette.accent.opacity(0.25)),
      .success: .color(palette.ok),
      .usageNormal: .color(palette.ok),
      .warning: .color(palette.warning),
      .errorText: .color(palette.criticalText),
      .criticalFill: .color(palette.critical),
      .idle: .color(palette.muted),
      .missingFolderTint: .color(palette.warning.opacity(0.15)),
      .saveConflictTint: .color(palette.warning.opacity(namedSaveConflictTintOpacity)),
      .gitErrorTint: .color(palette.critical.opacity(0.08)),
      .barTrack: .color(palette.track),
      .subtleFill: .color(subtle),
      .helpBlockFill: .color(subtle),
      .keyCapFill: .color(subtle),
      .keyCapBorder: .color(palette.track),
      .chipFill: .color(subtle),
      .hunkFill: .color(subtle),
      .diffAdded: .color(diff.added.opacity(namedDiffTintOpacity)),
      .diffRemoved: .color(diff.removed.opacity(namedDiffTintOpacity)),
    ])
  }
}

/// Diff green and red: content colors, the same in every theme of one appearance (P8). The values are
/// the editor's diff text colors (`FileWorkspaceCore` `DiffTint`, GitHub's diff palette).
public struct DiffColors: Sendable, Equatable {
  public let added: ThemeColor
  public let removed: ThemeColor

  public static func forAppearance(_ appearance: ThemeAppearance) -> DiffColors {
    switch appearance {
    case .light: DiffColors(added: ThemeColor(hex: "1a7f37"), removed: ThemeColor(hex: "cf222e"))
    case .dark: DiffColors(added: ThemeColor(hex: "3fb950"), removed: ThemeColor(hex: "f85149"))
    }
  }
}
