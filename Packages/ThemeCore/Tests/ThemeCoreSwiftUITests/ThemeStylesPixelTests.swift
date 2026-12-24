import AppKit
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI
import XCTest

/// Themes plan A4 ("System = today, by construction"), proven per role by pixels: each role's style,
/// drawn under System, renders exactly like the literal style the app used before themes, in light and
/// dark. Named themes draw their exact colors; selected rows switch text to text-on-accent (A5).
/// Rendered off screen (a borderless window far from any display, never ordered in) at 1x.
@MainActor
final class ThemeStylesPixelTests: XCTestCase {
  private let system = ThemeResolution.resolve(theme: .system, systemIsDark: false, editorOverride: .automatic)
  private let claudeDark = ThemeResolution.resolve(theme: .claudeDark, systemIsDark: false, editorOverride: .automatic)
  private let auroraDark = ThemeResolution.resolve(theme: .auroraDark, systemIsDark: false, editorOverride: .automatic)
  private let harborLight = ThemeResolution.resolve(theme: .harborLight, systemIsDark: false, editorOverride: .automatic)
  /// Every named look: the three fixed themes, Corc light and Corc dark.
  private let namedResolutions = ThemeID.namedVariants.map {
    (ThemeResolution.resolve(theme: $0.theme, systemIsDark: $0.systemIsDark, editorOverride: .automatic), $0.palette)
  }
  private var windows: [NSWindow] = []

  override func tearDown() async throws {
    windows.forEach { $0.close() }
    windows = []
    try await super.tearDown()
  }

  /// The pixels of `view` at 60 × 24 pt in `appearance`.
  private func pixels(_ view: some View, _ appearance: NSAppearance.Name) throws -> [UInt8] {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 60, height: 24)
    let window = NSWindow(
      contentRect: frame.offsetBy(dx: -10_000, dy: -10_000), styleMask: [.borderless], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: appearance)
    windows.append(window)
    let host = NSHostingView(rootView: view.frame(width: frame.width, height: frame.height))
    host.frame = frame
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: frame))
    host.cacheDisplay(in: frame, to: rep)
    let data = try XCTUnwrap(rep.bitmapData)
    return Array(UnsafeBufferPointer(start: data, count: rep.bytesPerRow * rep.pixelsHigh))
  }

  private func assertSame(
    _ themed: some View, _ literal: some View, _ label: String, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      XCTAssertEqual(
        try pixels(themed, appearance), try pixels(literal, appearance), "\(label) in \(appearance.rawValue)",
        file: file, line: line)
    }
  }

  // MARK: System = today

  /// Every role except the content strip (a modifier, below) and the control tint (never drawn as a fill).
  func testEveryRoleDrawsTodaysStyleUnderSystem() throws {
    let today: [ThemeRole: AnyShapeStyle] = [
      .windowBackground: AnyShapeStyle(Color(nsColor: .windowBackgroundColor)),
      .separator: AnyShapeStyle(Color(nsColor: .separatorColor)),
      .text: AnyShapeStyle(.primary),
      .secondaryText: AnyShapeStyle(.secondary),
      .tertiaryText: AnyShapeStyle(.tertiary),
      .controlFill: AnyShapeStyle(.tertiary),
      .disabledControl: AnyShapeStyle(.tertiary),
      .placeholderText: AnyShapeStyle(Color(nsColor: .placeholderTextColor)),
      .textOnAccent: AnyShapeStyle(.foreground),
      .accent: AnyShapeStyle(Color.accentColor),
      .selectionTint: AnyShapeStyle(Color(nsColor: .selectedContentBackgroundColor).opacity(0.25)),
      .success: AnyShapeStyle(Color.green),
      .usageNormal: AnyShapeStyle(Color.accentColor),
      .warning: AnyShapeStyle(Color.orange),
      .errorText: AnyShapeStyle(Color.red),
      .criticalFill: AnyShapeStyle(Color.red),
      .idle: AnyShapeStyle(Color.secondary),
      .missingFolderTint: AnyShapeStyle(Color.orange.opacity(0.15)),
      .saveConflictTint: AnyShapeStyle(Color.orange.opacity(0.12)),
      .gitErrorTint: AnyShapeStyle(Color.red.opacity(0.08)),
      .barTrack: AnyShapeStyle(.quaternary),
      .subtleFill: AnyShapeStyle(.quaternary),
      .helpBlockFill: AnyShapeStyle(.quaternary.opacity(0.5)),
      .keyCapFill: AnyShapeStyle(.quaternary.opacity(0.6)),
      .keyCapBorder: AnyShapeStyle(.quaternary),
      .chipFill: AnyShapeStyle(Color.secondary.opacity(0.15)),
      .hunkFill: AnyShapeStyle(Color.gray.opacity(0.1)),
      .diffAdded: AnyShapeStyle(Color.green.opacity(0.15)),
      .diffRemoved: AnyShapeStyle(Color.red.opacity(0.15)),
    ]
    XCTAssertEqual(Set(today.keys), Set(ThemeRole.allCases).subtracting([.contentStrip, .controlTint]))
    for (role, literal) in today {
      try assertSame(
        Rectangle().fill(ThemeRoleStyle(role)).environment(\.cockpitTheme, system), Rectangle().fill(literal),
        "\(role)")
    }
  }

  func testAContentStripUnderSystemIsTodaysBarMaterial() throws {
    try assertSame(
      Text("Git").cockpitStrip().environment(\.cockpitTheme, system), Text("Git").background(.bar), "strip")
  }

  /// Under System the root, content foreground, sheet and form draw nothing new: text levels,
  /// multi-layer symbols (three foreground styles would switch them to palette rendering) and the tint
  /// stay exactly today's.
  func testTheSystemRootAndContentForegroundAddNothing() throws {
    let sample = HStack(spacing: 0) {
      VStack(spacing: 0) {
        Rectangle().fill(.tint)
        Rectangle().fill(.secondary)
        Rectangle().fill(.tertiary)
      }
      Image(systemName: "exclamationmark.triangle.fill")
      Image(systemName: "folder.badge.questionmark")
      Text("Ag").foregroundStyle(.secondary)
    }
    try assertSame(sample.cockpitContentForeground().themedRoot(system), sample, "System root")
    try assertSame(sample.cockpitSheet().themedRoot(system), sample, "System sheet")
    let form = Form { Text("Row") }.formStyle(.grouped)
    try assertSame(form.cockpitFormBackground().themedRoot(system), form, "System form")
  }

  /// Why the content foreground branches: applied under System as `.primary`, `.secondary`,
  /// `.tertiary`, it still changed a bordered button's bezel (found by the A7 comparison), because
  /// any three-level style replaces a control's own. Each modifier is checked alone.
  func testSystemControlsAddNothing() throws {
    let controls = HStack(spacing: 2) {
      Button("Go") {}.buttonStyle(.bordered)
      Image(systemName: "folder")
    }
    try assertSame(controls.themedRoot(system), controls, "System root, controls")
    try assertSame(controls.cockpitContentForeground().environment(\.cockpitTheme, system), controls, "System content foreground, controls")
  }

  /// A9: three foreground styles would switch a multi-layer symbol to palette rendering; the content
  /// layer keeps it monochrome in the theme's text color.
  func testSymbolsStayMonochromeInTheContentLayer() throws {
    let symbol = Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 18))
    try assertSame(
      symbol.cockpitContentForeground().environment(\.cockpitTheme, claudeDark),
      symbol.foregroundStyle(UseAIPalette.claudeDark.text.swiftUIColor).symbolRenderingMode(.monochrome), "symbol")
  }

  func testANamedFormHidesItsOwnBackground() throws {
    let form = Form { Text("Row") }.formStyle(.grouped)
    let themed = try pixels(form.cockpitFormBackground().environment(\.cockpitTheme, claudeDark), .darkAqua)
    XCTAssertNotEqual(themed, try pixels(form.environment(\.cockpitTheme, claudeDark), .darkAqua))
  }

  /// `ThemeContrast.macOSSelectionPairs` measures white: macOS's selected-text color in both appearances.
  func testMacOSsSelectedTextColorIsWhite() throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      var hex = ""
      try XCTUnwrap(NSAppearance(named: appearance)).performAsCurrentDrawingAppearance {
        let white = NSColor.alternateSelectedControlTextColor.usingColorSpace(.sRGB)
        hex = white.map { ThemeColor(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent).hex } ?? ""
      }
      XCTAssertEqual(hex, "#ffffff", appearance.rawValue)
    }
  }

  // MARK: Named themes

  /// H1: the content layer's third level is the control fill — SwiftUI fills a bordered button's bezel
  /// with it — never a text color (three text colors drew a solid grey bezel under text-colored labels).
  func testTheContentForegroundsThirdLevelIsTheControlFill() throws {
    let palette = UseAIPalette.claudeDark
    try assertSame(
      Rectangle().fill(.tertiary).cockpitContentForeground().environment(\.cockpitTheme, claudeDark),
      Rectangle().fill(palette.text.opacity(RoleTable.namedControlFillOpacity).swiftUIColor), "tertiary")
  }

  /// A default-style button over the theme background, under the content foreground, drawn in the
  /// theme's forced appearance; returns its label ink, its bezel and the background, in sRGB.
  private func buttonColors(
    _ resolution: ThemeResolution, palette: UseAIPalette, key: Bool, disabled: Bool = false
  ) throws -> (label: ThemeColor, bezel: ThemeColor, background: ThemeColor) {
    let button = ZStack {
      Rectangle().fill(palette.bg.swiftUIColor)
      Button("Launch Agent") {}.disabled(disabled)
    }
    return try buttonColors(
      button.cockpitContentForeground().themedRoot(resolution),
      appearance: palette.appearance == .dark ? .darkAqua : .aqua, key: key)
  }

  /// Today's System button, disabled or not, on the window background of `appearance`.
  private func systemButtonColors(
    _ appearance: NSAppearance.Name, disabled: Bool
  ) throws -> (label: ThemeColor, bezel: ThemeColor, background: ThemeColor) {
    let button = ZStack {
      Rectangle().fill(Color(nsColor: .windowBackgroundColor))
      Button("Launch Agent") {}.disabled(disabled)
    }
    return try buttonColors(button.themedRoot(system), appearance: appearance, key: false)
  }

  private func buttonColors(
    _ view: some View, appearance: NSAppearance.Name, key: Bool
  ) throws -> (label: ThemeColor, bezel: ThemeColor, background: ThemeColor) {
    let colors = try OffscreenRender.srgbPixels(view, size: CGSize(width: 140, height: 44), appearance: appearance, key: key)
    // The background covers the most pixels; the bezel is the most common color after it.
    let ranked = OffscreenRender.ranked(colors)
    let background = try XCTUnwrap(ranked.first)
    let bezel = try XCTUnwrap(ranked.dropFirst().first)
    // The label: the ink with the most contrast to the bezel, inside the bezel (clear of its rounded
    // corners, where the background shows).
    let rows = colors.indices.filter { colors[$0].contains { $0.hex == bezel.hex } }
    let columns = colors[0].indices.filter { x in rows.contains { colors[$0][x].hex == bezel.hex } }
    let inner = colors[(rows.first! + 3)...(rows.last! - 3)].flatMap { $0[(columns.first! + 6)...(columns.last! - 6)] }
    let label = try XCTUnwrap(inner.max { ThemeColor.contrast($0, bezel) < ThemeColor.contrast($1, bezel) })
    return (label, bezel, background)
  }

  /// H1: a button's label reads on its own bezel in every named theme — in an inactive window, where the
  /// bezel is the content layer's third level, and in the key window, where the root tint reaches it.
  func testAButtonLabelReadsOnItsBezelInEveryNamedTheme() throws {
    let themes = namedResolutions
    for (resolution, palette) in themes {
      for key in [false, true] {
        let (label, bezel, _) = try buttonColors(resolution, palette: palette, key: key)
        let ratio = ThemeColor.contrast(label, bezel)
        XCTAssertGreaterThanOrEqual(
          ratio, ContrastPair.text,
          "\(resolution.theme) \(key ? "key" : "inactive"): \(label.hex) on \(bezel.hex) \(String(format: "%.2f", ratio))")
      }
    }
  }

  /// Review N1: a disabled button draws its label AND its bezel in the third level (the bezel at about
  /// half of it). So its label must still read as a dimmed label — at least as well as today's System
  /// button in the same appearance (disabled controls are exempt from WCAG) — without the bezel turning
  /// into a solid block (a muted third level drew one at 2.2–2.7:1 on the background).
  func testADisabledButtonsLabelReadsAsWellAsSystemsInEveryNamedTheme() throws {
    let themes = namedResolutions
    for (resolution, palette) in themes {
      let appearance: NSAppearance.Name = palette.appearance == .dark ? .darkAqua : .aqua
      let today = try systemButtonColors(appearance, disabled: true)
      let todayRatio = ThemeColor.contrast(today.label, today.bezel)
      let (label, bezel, background) = try buttonColors(resolution, palette: palette, key: false, disabled: true)
      let ratio = ThemeColor.contrast(label, bezel)
      let detail = String(
        format: "%@: %@ on %@ %.2f (System %.2f); bezel on background %.2f", "\(resolution.theme)", label.hex,
        bezel.hex, ratio, todayRatio, ThemeColor.contrast(bezel, background))
      XCTAssertGreaterThanOrEqual(ratio, todayRatio - 0.15, detail)
      XCTAssertLessThan(ThemeColor.contrast(bezel, background), 2.1, detail)
    }
  }

  func testANamedThemeDrawsItsColors() throws {
    let palette = UseAIPalette.claudeDark
    try assertSame(
      Rectangle().fill(ThemeRoleStyle(.windowBackground)).environment(\.cockpitTheme, claudeDark),
      Rectangle().fill(palette.bg.swiftUIColor), "background")
    try assertSame(
      Text("Git").cockpitStrip().environment(\.cockpitTheme, claudeDark),
      Text("Git").background(palette.card.swiftUIColor), "strip")
  }

  /// A14.4 / §18: the root tint a named theme gives system controls is its control tint, not the accent.
  func testANamedRootTintsWithTheControlTint() throws {
    try assertSame(
      Rectangle().fill(.tint).themedRoot(auroraDark),
      Rectangle().fill(UseAIPalette.auroraDark.controlTint.swiftUIColor), "tint")
  }

  /// A14.2: the content layer's hierarchical styles are the theme's text and muted colors.
  func testTheContentForegroundUsesTheThemeText() throws {
    let palette = UseAIPalette.claudeDark
    try assertSame(
      Rectangle().fill(.secondary).cockpitContentForeground().environment(\.cockpitTheme, claudeDark),
      Rectangle().fill(palette.muted.swiftUIColor), "secondary")
    try assertSame(
      Rectangle().fill(.primary).cockpitContentForeground().environment(\.cockpitTheme, claudeDark),
      Rectangle().fill(palette.text.swiftUIColor), "primary")
  }

  /// A5 and M1: a focused list fills its selected row with macOS's own selection color (the root tint
  /// does not change it), so a named theme's text there turns macOS's selected-text color, like System.
  func testTextOnASelectedRowTakesMacOSsSelectedTextColor() throws {
    for (theme, _) in namedResolutions {
      try assertSame(
        Rectangle().fill(ThemeRoleStyle(.secondaryText))
          .environment(\.backgroundProminence, .increased).environment(\.cockpitTheme, theme),
        Rectangle().fill(Color(nsColor: .alternateSelectedControlTextColor)), "selected, \(theme.theme)")
    }
    // System keeps SwiftUI's own behavior.
    try assertSame(
      Rectangle().fill(ThemeRoleStyle(.secondaryText))
        .environment(\.backgroundProminence, .increased).environment(\.cockpitTheme, system),
      Rectangle().fill(.secondary).environment(\.backgroundProminence, .increased), "System selected")
  }
}

/// The themed root also colors an AppKit-hosted window's own background (the snapshot harness's
/// windows; `containerBackground` reaches only SwiftUI-managed ones), and puts it back for System.
@MainActor
final class HostWindowBackgroundTests: XCTestCase {
  @Observable
  final class Holder {
    var resolution = ThemeResolution.resolve(theme: .claudeDark, systemIsDark: false, editorOverride: .automatic)
  }

  struct Root: View {
    let holder: Holder
    var body: some View { Text("x").themedRoot(holder.resolution) }
  }

  func testANamedThemeColorsTheWindowAndSystemPutsItBack() throws {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 80, height: 40), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let original = window.backgroundColor
    let holder = Holder()
    window.contentView = NSHostingView(rootView: Root(holder: holder))
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    let named = try XCTUnwrap(window.backgroundColor.usingColorSpace(.sRGB))
    XCTAssertEqual(ThemeColor(red: named.redComponent, green: named.greenComponent, blue: named.blueComponent).hex, "#16161a")

    holder.resolution = ThemeResolution.resolve(theme: .system, systemIsDark: false, editorOverride: .automatic)
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(window.backgroundColor, original, "System puts the window's own color back")
  }

  /// L1: a named theme's root rebuilt on the same window (a new host view) must not take the theme's
  /// color for the window's own, or System would put the theme's color "back".
  func testARebuiltRootStillPutsTheWindowsOwnColorBack() {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 80, height: 40), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.backgroundColor = .systemPurple
    window.contentView = NSHostingView(rootView: Root(holder: Holder()))
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    XCTAssertNotEqual(window.backgroundColor, .systemPurple, "the named theme colored the window")

    // The content is rebuilt: a new root, still in the named theme, on the same window.
    let holder = Holder()
    window.contentView = NSHostingView(rootView: Root(holder: holder))
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    holder.resolution = ThemeResolution.resolve(theme: .system, systemIsDark: false, editorOverride: .automatic)
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(window.backgroundColor, .systemPurple, "System puts the window's own color back")
  }

  func testSystemNeverTouchesTheWindow() {
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 80, height: 40), styleMask: [.borderless],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.backgroundColor = .systemPurple
    window.contentView = NSHostingView(
      rootView: Text("x").themedRoot(ThemeResolution.resolve(theme: .system, systemIsDark: true, editorOverride: .automatic)))
    RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    XCTAssertEqual(window.backgroundColor, .systemPurple)
  }
}
