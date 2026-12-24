/// The tint system-drawn controls take (prominent and default buttons, checkboxes, switches). They draw
/// their labels and glyphs white, so the tint is the accent darkened just enough for white to reach the
/// 3:1 glyph bar. App-drawn accents (focus border, "Selected", selection fills) keep UseAI's exact accent.
///
/// Orchestrator call (c), 2026-09-30 (plan §17; Chase may flip it after the screenshots): only Aurora
/// Dark changes (ff7a1a → ed7118). Small white button text at 4.5:1 would need a very dark orange, so it
/// is a stated exception (`ThemeContrast.knownExceptions`). To accept UseAI's accent as is (option a),
/// set `controlTintWhiteContrast` to nil — the one line that decides it: the white-glyph pair then
/// becomes a stated exception, and every test covers both settings.
extension UseAIPalette {
  public static let controlTintWhiteContrast: Double? = 3.0

  /// How much the accent is darkened toward black (0...1), in 0.5 % steps: the least that brings white
  /// to `whiteContrast`; 0 when it is nil.
  public func accentDarkening(whiteContrast: Double? = controlTintWhiteContrast) -> Double {
    guard let minimum = whiteContrast else { return 0 }
    let white = ThemeColor(hex: "ffffff")
    for step in 0...200 {
      let fraction = Double(step) * 0.005
      if ThemeColor.contrast(white, accent.darkened(by: fraction)) >= minimum { return fraction }
    }
    return 1
  }

  public func controlTint(whiteContrast: Double? = controlTintWhiteContrast) -> ThemeColor {
    accent.darkened(by: accentDarkening(whiteContrast: whiteContrast))
  }

  /// The tint the app applies (the shipped setting).
  public var controlTint: ThemeColor { controlTint() }
}

extension ThemeColor {
  /// Mixed toward black by `fraction` (0...1), each channel rounded to 8 bits so it has an exact hex.
  public func darkened(by fraction: Double) -> ThemeColor {
    let keep = 1 - min(max(fraction, 0), 1)
    func channel(_ value: Double) -> Double { (value * keep * 255).rounded() / 255 }
    return ThemeColor(red: channel(red), green: channel(green), blue: channel(blue), alpha: alpha)
  }
}
