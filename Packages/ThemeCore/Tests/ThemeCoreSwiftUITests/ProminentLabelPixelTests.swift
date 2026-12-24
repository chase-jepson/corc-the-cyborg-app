import AppKit
import SwiftUI
import ThemeCore
import ThemeCoreSwiftUI
import XCTest

/// QA F1 (2026-09-30): the New Session button (prominent glass) drew its label white on the tint, 1.66:1
/// on Graphite in light mode. Glass does not draw off screen (the capture comes back blank), so these
/// render the same label style on `.borderedProminent`, which fills with the same tint, in a window that
/// draws as the key window. Measured in sRGB (`OffscreenRender`), on this Mac's accent under System, at
/// the shipped strict 4.5:1 setting and the 3:1 alternative.
@MainActor
final class ProminentLabelPixelTests: XCTestCase {
  private let system = ThemeResolution.resolve(theme: .system, systemIsDark: false, editorOverride: .automatic)

  /// A prominent button over `background`, in `resolution`'s root; its label and fill, in sRGB.
  private func colors(
    labelStyled: Bool, _ resolution: ThemeResolution, appearance: NSAppearance.Name, key: Bool = true,
    whiteMinimum: Double = ProminentLabel.whiteMinimum
  ) throws -> (label: ThemeColor, fill: ThemeColor) {
    let button = Button("New Session") {}
    let styled = ZStack {
      Rectangle().fill(Color(nsColor: .windowBackgroundColor))
      if labelStyled {
        button.buttonStyle(ProminentLabelButtonStyle(.borderedProminent, whiteMinimum: whiteMinimum))
      } else {
        button.buttonStyle(.borderedProminent)
      }
    }
    let pixels = try OffscreenRender.srgbPixels(
      styled.themedRoot(resolution), size: CGSize(width: 140, height: 44), appearance: appearance, key: key)
    // The background covers the most pixels; the fill is the most common color after it. The label is
    // the ink with the most contrast to the fill, inside it (clear of its rounded ends).
    let ranked = OffscreenRender.ranked(pixels)
    let fill = try XCTUnwrap(ranked.dropFirst().first)
    let rows = pixels.indices.filter { pixels[$0].contains { $0.hex == fill.hex } }
    let columns = pixels[0].indices.filter { x in rows.contains { pixels[$0][x].hex == fill.hex } }
    let inner = pixels[(rows.first! + 3)...(rows.last! - 3)].flatMap { $0[(columns.first! + 8)...(columns.last! - 8)] }
    let label = try XCTUnwrap(inner.max { ThemeColor.contrast($0, fill) < ThemeColor.contrast($1, fill) })
    return (label, fill)
  }

  private func describe(_ colors: (label: ThemeColor, fill: ThemeColor)) -> String {
    "\(colors.label.hex) on \(colors.fill.hex) \(String(format: "%.2f", ThemeColor.contrast(colors.label, colors.fill)))"
  }

  /// The bug, on the bordered stand-in: macOS's own white label misses the text bar on this Mac's
  /// accent (Graphite: 2.9:1 light, 3.4:1 dark; every macOS 27 accent is below 4.5:1 under white).
  func testMacOSsOwnLabelMissesTheTextBar() throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      let colors = try colors(labelStyled: false, system, appearance: appearance)
      XCTAssertLessThan(ThemeColor.contrast(colors.label, colors.fill), ContrastPair.text, describe(colors))
    }
  }

  /// The label the setting picks for the fill drawn (dark exactly where white misses the threshold, else
  /// macOS's own white), at its bar: the threshold for white, the text bar for dark.
  private func assertLabel(
    _ colors: (label: ThemeColor, fill: ThemeColor), whiteMinimum: Double, dark: ThemeColor, _ context: String,
    tint: ThemeColor? = nil, file: StaticString = #filePath, line: UInt = #line
  ) {
    // A named theme's tint sits exactly on the threshold (it is darkened just to reach it), so the pick and
    // the bar are measured on the tint role itself, in full. The drawn fill may be one 8-bit level off it
    // per channel (the sRGB round trip moves it one), and no more.
    let expected = ProminentLabel.ink(on: tint ?? colors.fill, dark: dark, whiteMinimum: whiteMinimum)
    if let tint {
      for (drawn, role) in [(colors.fill.red, tint.red), (colors.fill.green, tint.green), (colors.fill.blue, tint.blue)] {
        XCTAssertLessThanOrEqual(
          abs(drawn - role) * 255, 1.25, "\(context): drawn fill \(colors.fill.hex) vs role \(tint.hex)",
          file: file, line: line)
      }
    }
    // Within a level or two per channel of the expected ink (sRGB round trips move it by one).
    XCTAssertLessThan(
      ThemeColor.contrast(colors.label, expected), 1.05, "\(context): \(expected.hex) expected, \(describe(colors))",
      file: file, line: line)
    XCTAssertGreaterThanOrEqual(
      ThemeColor.contrast(colors.label, tint ?? colors.fill),
      ProminentLabel.minimum(for: expected, whiteMinimum: whiteMinimum),
      "\(context) \(describe(colors))", file: file, line: line)
  }

  func testTheLabelKeepsItsBarOnTheAccentUnderSystem() throws {
    for whiteMinimum in [ContrastPair.graphic, ContrastPair.text] {
      for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        let colors = try colors(labelStyled: true, system, appearance: appearance, whiteMinimum: whiteMinimum)
        assertLabel(colors, whiteMinimum: whiteMinimum, dark: ProminentLabel.dark, "\(appearance.rawValue) at \(whiteMinimum)")
      }
    }
  }

  /// This Mac's accent is Graphite: its light tint (2.89:1 under white) turns dark even at 3:1.
  func testGraphiteLightTurnsDarkAtBothSettings() throws {
    let accent = try colors(labelStyled: false, system, appearance: .aqua).fill
    try XCTSkipUnless(accent.hex == "#989898", "needs the Graphite accent; this Mac's is \(accent.hex)")
    for whiteMinimum in [ContrastPair.graphic, ContrastPair.text] {
      let colors = try colors(labelStyled: true, system, appearance: .aqua, whiteMinimum: whiteMinimum)
      XCTAssertEqual(colors.label.hex, ProminentLabel.dark.hex, "at \(whiteMinimum): \(describe(colors))")
    }
  }

  func testTheLabelKeepsItsBarOnTheControlTintInEveryNamedTheme() throws {
    for whiteMinimum in [ContrastPair.graphic, ContrastPair.text] {
      for variant in ThemeID.namedVariants {
        let theme = variant.name
        let resolution = ThemeResolution.resolve(
          theme: variant.theme, systemIsDark: variant.systemIsDark, editorOverride: .automatic)
        let palette = variant.palette
        let appearance: NSAppearance.Name = palette.appearance == .dark ? .darkAqua : .aqua
        let colors = try colors(labelStyled: true, resolution, appearance: appearance, whiteMinimum: whiteMinimum)
        guard case .color(let tint) = resolution.roles.ink(.controlTint) else { return XCTFail("tint is a color") }
        assertLabel(
          colors, whiteMinimum: whiteMinimum, dark: palette.accentContrast, "\(theme) at \(whiteMinimum)", tint: tint)
      }
    }
  }

  /// An inactive window fills the button grey and keeps its own label: the style changes nothing there.
  func testAnInactiveWindowKeepsTheSystemsLabel() throws {
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
      let styled = try colors(labelStyled: true, system, appearance: appearance, key: false)
      let plain = try colors(labelStyled: false, system, appearance: appearance, key: false)
      XCTAssertEqual(styled.label.hex, plain.label.hex, appearance.rawValue)
      XCTAssertEqual(styled.fill.hex, plain.fill.hex, appearance.rawValue)
    }
  }
}
