import AppKit
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI
import XCTest

/// Follow-up to review N1: disabled content in named themes should dim where System dims, and only
/// there. Measured (2026-09-30): System dims disabled controls — a borderless button 6.6 → 2.6:1 in
/// dark mode — but not plain text, labels, list rows or form rows in a disabled container. So the
/// content layer's text levels never dim, and a borderless button opts in (`.cockpitBorderless`).
/// List and form rows were compared by ink color and contrast only (a probe, not pixels); the
/// pixel-exact pin below covers text, secondary text and a label.
@MainActor
final class DisabledContentTests: XCTestCase {
  private let system = ThemeResolution.resolve(theme: .system, systemIsDark: false, editorOverride: .automatic)
  private let named = ThemeID.namedVariants.map {
    (ThemeResolution.resolve(theme: $0.theme, systemIsDark: $0.systemIsDark, editorOverride: .automatic), $0.palette)
  }

  private func appearance(_ palette: UseAIPalette) -> NSAppearance.Name {
    palette.appearance == .dark ? .darkAqua : .aqua
  }

  private func hexes(_ view: some View, _ appearance: NSAppearance.Name) throws -> [[String]] {
    try OffscreenRender.srgbPixels(view, size: CGSize(width: 120, height: 44), appearance: appearance)
      .map { $0.map(\.hex) }
  }

  /// The ink with the most contrast to the background (the most common color): its ratio.
  private func inkContrast(_ view: some View, _ appearance: NSAppearance.Name) throws -> Double {
    let pixels = try OffscreenRender.srgbPixels(view, size: CGSize(width: 120, height: 44), appearance: appearance)
    let background = try XCTUnwrap(OffscreenRender.ranked(pixels).first)
    return pixels.joined().map { ThemeColor.contrast($0, background) }.max() ?? 1
  }

  private func refreshButton(disabled: Bool) -> some View {
    Button {} label: { Image(systemName: "arrow.clockwise").font(.system(size: 20)) }
      .buttonStyle(.cockpitBorderless)
      .disabled(disabled)
  }

  /// Text, secondary text and a label keep their colors in a disabled container, in every named theme,
  /// exactly as System keeps them (the reference, checked too).
  func testTextInADisabledContainerKeepsItsColorLikeSystem() throws {
    let sample = VStack(spacing: 0) {
      Text("Row")
      Text("Muted").foregroundStyle(.secondary)
      Label("File", systemImage: "doc")
    }
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      XCTAssertEqual(
        try hexes(sample.disabled(true).themedRoot(system), appearance), try hexes(sample.themedRoot(system), appearance),
        "System, \(appearance.rawValue)")
    }
    for (resolution, palette) in named {
      let enabled = sample.cockpitContentForeground().themedRoot(resolution)
      let disabled = sample.disabled(true).cockpitContentForeground().themedRoot(resolution)
      XCTAssertEqual(
        try hexes(disabled, appearance(palette)), try hexes(enabled, appearance(palette)), "\(resolution.theme)")
    }
  }

  /// A disabled borderless button that opts in reads dimmed in every named theme: at least as well as
  /// System's in the same appearance (0.15 slack), and well below its enabled label (≥ 13:1).
  func testADisabledBorderlessButtonThatOptsInDimsLikeSystems() throws {
    for (resolution, palette) in named {
      let today = try inkContrast(
        ZStack { Rectangle().fill(Color(nsColor: .windowBackgroundColor)); refreshButton(disabled: true) }
          .themedRoot(system), appearance(palette))
      let ratio = try inkContrast(
        ZStack { Rectangle().fill(palette.bg.swiftUIColor); refreshButton(disabled: true) }
          .cockpitContentForeground().themedRoot(resolution), appearance(palette))
      let detail = String(format: "%@: %.2f (System %.2f)", "\(resolution.theme)", ratio, today)
      XCTAssertGreaterThanOrEqual(ratio, today - 0.15, detail)
      XCTAssertLessThan(ratio, 4.5, detail)
    }
  }

  /// Enabled, and under System, the opt-in adds nothing (A7).
  func testTheOptInChangesNothingElse() throws {
    let plain = { (disabled: Bool) in
      Button {} label: { Image(systemName: "arrow.clockwise").font(.system(size: 20)) }
        .buttonStyle(.borderless)
        .disabled(disabled)
    }
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      for disabled in [false, true] {
        XCTAssertEqual(
          try hexes(refreshButton(disabled: disabled).themedRoot(system), appearance),
          try hexes(plain(disabled).themedRoot(system), appearance), "System, disabled \(disabled)")
      }
    }
    for (resolution, palette) in named {
      XCTAssertEqual(
        try hexes(refreshButton(disabled: false).cockpitContentForeground().themedRoot(resolution), appearance(palette)),
        try hexes(plain(false).cockpitContentForeground().themedRoot(resolution), appearance(palette)),
        "\(resolution.theme), enabled")
    }
  }
}
