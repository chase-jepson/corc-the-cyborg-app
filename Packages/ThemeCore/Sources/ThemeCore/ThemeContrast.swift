/// One foreground drawn on a stack of surfaces, and the WCAG ratio it must keep (plan §10, A6): 4.5:1
/// for text, 3:1 for graphics (bars, focus border, caret, dots).
public struct ContrastPair: Sendable {
  public static let text = 4.5
  public static let graphic = 3.0

  public let name: String
  public let foreground: ThemeColor
  /// Bottom first; the bottom layer is opaque.
  public let layers: [ThemeColor]
  public let minimum: Double

  public init(_ name: String, _ foreground: ThemeColor, on layers: [ThemeColor], minimum: Double) {
    precondition(layers.first?.alpha == 1, "\(name): the bottom surface must be opaque")
    self.name = name
    self.foreground = foreground
    self.layers = layers
    self.minimum = minimum
  }

  /// The surface the foreground lands on: every layer composited in order.
  public var surface: ThemeColor {
    layers.dropFirst().reduce(layers[0]) { $1.composited(over: $0) }
  }

  public var ratio: Double {
    let surface = surface
    return ThemeColor.contrast(foreground.composited(over: surface), surface)
  }

  public var passes: Bool { ratio >= minimum }
}

/// The pairs every named theme and every configured terminal palette must pass.
public enum ThemeContrast {
  /// Unfocused session panes draw at 90 % (`SessionCellView.unfocusedTerminalOpacity`). Their default
  /// text keeps 4.5:1; their ANSI colors keep only the graphics bar — a stated exemption (A13): the dim
  /// marks the pane that is not taking typing, and it lifts on focus.
  public static let unfocusedTerminalOpacity = 0.9

  /// Content-layer role pairs: (name, foreground role, surface roles bottom first, minimum). Sites are on
  /// `main` at plan time; TH1b re-measures each site's real surface and updates this list (A6).
  static let rolePairs: [(String, ThemeRole, [ThemeRole], Double)] = [
    ("body text", .text, [.windowBackground], ContrastPair.text),
    ("text on a content strip", .text, [.windowBackground, .contentStrip], ContrastPair.text),
    ("secondary text", .secondaryText, [.windowBackground], ContrastPair.text),
    ("pane title (WorkspaceView)", .secondaryText, [.windowBackground, .contentStrip], ContrastPair.text),
    ("tertiary text", .tertiaryText, [.windowBackground], ContrastPair.text),
    ("placeholder (GitPanelView)", .placeholderText, [.windowBackground], ContrastPair.text),
    ("label on an app-drawn accent fill", .textOnAccent, [.windowBackground, .accent], ContrastPair.text),
    ("button label on its bezel", .text, [.windowBackground, .controlFill], ContrastPair.text),
    ("button label on its bezel, on a content strip", .text, [.windowBackground, .contentStrip, .controlFill],
     ContrastPair.text),
    ("\"Selected\" (AgentSessionsView)", .accent, [.windowBackground], ContrastPair.text),
    ("Working (SessionCellHeader)", .success, [.windowBackground, .contentStrip], ContrastPair.text),
    ("Waiting (SessionCellHeader)", .warning, [.windowBackground, .contentStrip], ContrastPair.text),
    ("Idle / Exited (SessionCellHeader)", .idle, [.windowBackground, .contentStrip], ContrastPair.text),
    ("warning caption", .warning, [.windowBackground], ContrastPair.text),
    ("error text", .errorText, [.windowBackground], ContrastPair.text),
    ("save-conflict label (SaveConflictBanner)", .warning, [.windowBackground, .saveConflictTint],
     ContrastPair.text),
    ("save-conflict caption", .secondaryText, [.windowBackground, .saveConflictTint], ContrastPair.text),
    ("save-conflict note: Reload changed nothing", .errorText, [.windowBackground, .saveConflictTint],
     ContrastPair.text),
    ("missing-folder banner", .text, [.windowBackground, .missingFolderTint], ContrastPair.text),
    ("Git error line (GitPanelView)", .errorText, [.windowBackground, .gitErrorTint], ContrastPair.text),
    ("active editor tab", .text, [.windowBackground, .contentStrip, .selectionTint], ContrastPair.text),
    ("read-only notice (EditorPaneView)", .secondaryText, [.windowBackground, .subtleFill], ContrastPair.text),
    ("Help code block and callout text", .text, [.windowBackground, .helpBlockFill], ContrastPair.text),
    ("Help callout icon", .secondaryText, [.windowBackground, .helpBlockFill], ContrastPair.graphic),
    ("Help key cap", .text, [.windowBackground, .keyCapFill], ContrastPair.text),
    ("branch chip (SessionCellHeader)", .secondaryText, [.windowBackground, .contentStrip, .chipFill],
     ContrastPair.text),
    ("hunk header (GitDiffDetailView)", .tertiaryText, [.windowBackground, .hunkFill], ContrastPair.text),
    ("diff marker, added line", .secondaryText, [.windowBackground, .diffAdded], ContrastPair.text),
    ("diff marker, removed line", .secondaryText, [.windowBackground, .diffRemoved], ContrastPair.text),
    ("diff text, added line", .text, [.windowBackground, .diffAdded], ContrastPair.text),
    ("diff text, removed line", .text, [.windowBackground, .diffRemoved], ContrastPair.text),
    ("focus border on a strip", .accent, [.windowBackground, .contentStrip], ContrastPair.graphic),
    ("focus border on the background", .accent, [.windowBackground], ContrastPair.graphic),
    ("usage bar, normal", .usageNormal, [.windowBackground, .barTrack], ContrastPair.graphic),
    ("usage bar, 75 %", .warning, [.windowBackground, .barTrack], ContrastPair.graphic),
    ("usage bar, 90 %", .criticalFill, [.windowBackground, .barTrack], ContrastPair.graphic),
    ("status dot, working", .success, [.windowBackground, .contentStrip], ContrastPair.graphic),
    ("status dot, idle", .idle, [.windowBackground, .contentStrip], ContrastPair.graphic),
  ]

  /// A focused list fills its selected row with macOS's own selection color, whatever the theme and its
  /// tint, and a named theme's labels there take macOS's selected-text color, white (M1). Measured on
  /// the Graphite accent's selection and the default blue one.
  public static let macOSSelectionPairs: [ContrastPair] = [
    ContrastPair(
      "label on macOS's selection (Graphite #717171)", ThemeColor(hex: "ffffff"), on: [ThemeColor(hex: "717171")],
      minimum: ContrastPair.text),
    ContrastPair(
      "label on macOS's selection (blue #0058d0)", ThemeColor(hex: "ffffff"), on: [ThemeColor(hex: "0058d0")],
      minimum: ContrastPair.text),
  ]

  /// Pairs below the text bar that are accepted, and why. A test pins this list.
  public struct KnownException: Sendable, Equatable {
    public let theme: ThemeID
    /// The macOS appearance whose palette has it; nil for a fixed theme, which has one.
    public let systemIsDark: Bool?
    public let pair: String
    public let reason: String
  }

  static let whiteGlyphPair = "system control label/glyph (white) on the control tint"
  public static let newSessionLabelPair = "New Session label on the control tint (ProminentLabelStyle)"
  /// Disabled controls are exempt from WCAG; this keeps their label at about System's own (1.7:1 in
  /// light mode, the lower of the two appearances).
  public static let disabledButtonPair = "disabled button label on its bezel (exempt; at least System's light 1.7)"
  static let smallWhiteTextException = "small white button text on the control tint"
  static let acceptedAccentException = "system control label/glyph (white) on UseAI's accent"

  /// The shipped setting's exceptions.
  public static var knownExceptions: [KnownException] {
    knownExceptions(controlTintWhiteContrast: UseAIPalette.controlTintWhiteContrast)
  }

  /// Derived from the palettes and the control-tint setting, so flipping that one constant moves the
  /// white-glyph pair here instead of failing it.
  public static func knownExceptions(controlTintWhiteContrast: Double?) -> [KnownException] {
    return ThemeID.allCases.flatMap { theme in
      // Corc has a palette per appearance: each one adds its own exceptions, named for the theme.
      let variants: [(Bool?, UseAIPalette)] = theme == .corc
        ? [(false, .corcLight), (true, .corcDark)] : [theme.palette].compactMap { $0 }.map { (nil, $0) }
      return variants.flatMap {
        exceptions(theme, systemIsDark: $0.0, palette: $0.1, controlTintWhiteContrast: controlTintWhiteContrast)
      }
    }
  }

  private static func exceptions(
    _ theme: ThemeID, systemIsDark: Bool?, palette: UseAIPalette, controlTintWhiteContrast: Double?
  ) -> [KnownException] {
    let white = ThemeColor(hex: "ffffff")
    var exceptions: [KnownException] = []
    let tint = palette.controlTint(whiteContrast: controlTintWhiteContrast)
    if ThemeColor.contrast(white, tint) < ContrastPair.text {
      exceptions.append(KnownException(
        theme: theme, systemIsDark: systemIsDark, pair: smallWhiteTextException,
        reason: "4.5:1 would need a much darker tint (very dark orange, or a dark olive for Corc); glyphs and large labels keep 3:1 (orchestrator call (c))"))
    }
    if controlTintWhiteContrast == nil, ThemeColor.contrast(white, palette.accent) < ContrastPair.graphic {
      exceptions.append(KnownException(
        theme: theme, systemIsDark: systemIsDark, pair: acceptedAccentException,
        reason: "UseAI's accent accepted as the control tint (option a): white glyphs read below 3:1"))
    }
    return exceptions
  }

  /// Every pair a named theme must pass: roles, its terminal and its editor. Empty for System, whose
  /// chrome is macOS's own (its light terminal is checked through `terminalPairs`).
  public static func requiredPairs(
    for theme: ThemeID, systemIsDark: Bool,
    controlTintWhiteContrast: Double? = UseAIPalette.controlTintWhiteContrast,
    newSessionWhiteMinimum: Double = ProminentLabel.whiteMinimum
  ) -> [ContrastPair] {
    guard let palette = theme.palette(systemIsDark: systemIsDark) else { return [] }
    let resolution = ThemeResolution.resolve(theme: theme, systemIsDark: systemIsDark, editorOverride: .automatic)
    var pairs = rolePairs.map { name, foreground, surfaces, minimum in
      ContrastPair(
        name, color(resolution.roles.ink(foreground)), on: surfaces.map { color(resolution.roles.ink($0)) },
        minimum: minimum)
    }
    // System controls draw white on the tint: the glyph and large-label bar (small text: knownExceptions).
    // With the control tint turned off (option a) the pair is a known exception instead. The shipped
    // setting is measured on the `.controlTint` role the app's root applies, so the two cannot drift; a
    // test's other setting measures the tint that setting would ship.
    if controlTintWhiteContrast != nil {
      let tint = controlTintWhiteContrast == UseAIPalette.controlTintWhiteContrast
        ? color(resolution.roles.ink(.controlTint)) : palette.controlTint(whiteContrast: controlTintWhiteContrast)
      pairs.append(ContrastPair(whiteGlyphPair, ThemeColor(hex: "ffffff"), on: [tint], minimum: ContrastPair.graphic))
    }
    // The toolbar's New Session button fills with the control tint and picks its own label (QA F1):
    // white where it reaches `ProminentLabel.whiteMinimum`, else the text-on-accent at the text bar.
    let tint = color(resolution.roles.ink(.controlTint))
    let label = ProminentLabel.ink(
      on: tint, dark: color(resolution.roles.ink(.textOnAccent)), whiteMinimum: newSessionWhiteMinimum)
    pairs.append(ContrastPair(
      newSessionLabelPair, label, on: [tint],
      minimum: ProminentLabel.minimum(for: label, whiteMinimum: newSessionWhiteMinimum)))
    // A disabled button draws its label in the disabled-control ink and its bezel at about half of it.
    let disabled = color(resolution.roles.ink(.disabledControl))
    pairs.append(ContrastPair(
      disabledButtonPair, disabled, on: [color(resolution.roles.ink(.windowBackground)), disabled.opacity(0.5)],
      minimum: 1.7))
    if let terminal = resolution.terminal { pairs += terminalPairs(terminal) }
    pairs += editorPairs(EditorPalette.named(palette))
    return pairs
  }

  /// A configured terminal palette's pairs. ANSI 0 is exempt on a dark background (it is the empty-cell
  /// gray there); on a light one it is text and counts.
  public static func terminalPairs(_ palette: TerminalPalette) -> [ContrastPair] {
    let bg = palette.background
    let defaults = TerminalPalette.swiftTermDefaults
    let textIndices = palette.isDark ? Array(1...15) : Array(0...15)
    var pairs = [ContrastPair("terminal text", palette.foreground, on: [bg], minimum: ContrastPair.text)]
    pairs += textIndices.map {
      ContrastPair("terminal ANSI \($0)", palette.ansi[$0], on: [bg], minimum: ContrastPair.text)
    }
    pairs.append(ContrastPair(
      "terminal selection text",
      palette.selectionForeground ?? defaults.selectionForeground!,
      on: [palette.selectionBackground ?? defaults.selectionBackground!], minimum: ContrastPair.text))
    // Fail closed: a palette that leaves the caret to SwiftTerm is measured with SwiftTerm's own caret.
    if let caret = palette.caret {
      pairs.append(ContrastPair(
        "terminal block-caret text", palette.caretText ?? palette.foreground, on: [caret],
        minimum: ContrastPair.text))
      pairs.append(ContrastPair("terminal caret", caret, on: [bg], minimum: ContrastPair.graphic))
    } else {
      pairs.append(ContrastPair(
        "terminal caret (SwiftTerm's own)", TerminalPalette.swiftTermCaret(isDark: palette.isDark), on: [bg],
        minimum: ContrastPair.graphic))
    }
    let dim = unfocusedTerminalOpacity
    pairs.append(ContrastPair(
      "unfocused terminal text", palette.foreground.opacity(dim), on: [bg], minimum: ContrastPair.text))
    pairs += textIndices.map {
      ContrastPair(
        "unfocused terminal ANSI \($0) (exempt from 4.5)", palette.ansi[$0].opacity(dim), on: [bg],
        minimum: ContrastPair.graphic)
    }
    return pairs
  }

  /// A named editor palette's pairs.
  public static func editorPairs(_ palette: EditorPalette) -> [ContrastPair] {
    [
      ContrastPair("editor text", palette.text, on: [palette.background], minimum: ContrastPair.text),
      ContrastPair(
        "editor gutter numbers", palette.gutterText, on: [palette.gutterBackground], minimum: ContrastPair.text),
      ContrastPair(
        "editor caret-line number", palette.gutterCurrentText, on: [palette.gutterBackground],
        minimum: ContrastPair.text),
      ContrastPair(
        "editor caret-line text", palette.text, on: [palette.background, palette.currentLine],
        minimum: ContrastPair.text),
      ContrastPair("editor selected text", palette.text, on: [palette.selection], minimum: ContrastPair.text),
      ContrastPair("editor caret", palette.caret, on: [palette.background], minimum: ContrastPair.graphic),
    ]
  }

  private static func color(_ ink: ThemeInk) -> ThemeColor {
    guard case .color(let color) = ink else { preconditionFailure("a named theme's ink is a color") }
    return color
  }
}
