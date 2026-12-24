import Foundation
import ThemeCore
import XCTest

/// A13: every Corc token comes from a color in the vendored avatar SVG, through the step recorded next
/// to it. The test reads the SVG itself (CorcAvatarCore's `Runtime/`, by path from this file) and redoes
/// each step, so the palette is not compared with a copy of itself.
final class CorcPaletteSourceTests: XCTestCase {
  private static let svgText: String = {
    let url = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("CorcAvatarCore/Sources/CorcAvatarHost/Runtime/corc-vector.svg")
    return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
  }()

  private static let svgColors: Set<String> = {
    let text = svgText.lowercased()
    let matches = (try? NSRegularExpression(pattern: "#[0-9a-f]{6}\\b"))?
      .matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
    return Set(matches.compactMap { Range($0.range, in: text).map { String(text[$0].dropFirst()) } })
  }()

  func testTheVendoredSVGWasRead() {
    XCTAssertGreaterThan(Self.svgColors.count, 300, "the SVG has about 390 distinct colors")
  }

  func testEveryTokenIsAnSVGColorOrARecordedStepOfOne() {
    for appearance in [ThemeAppearance.light, .dark] {
      let tokens = CorcPaletteSource.tokens(appearance)
      XCTAssertEqual(tokens.count, 13 + 16, "\(appearance): 13 roles and 16 ANSI colors")
      for token in tokens {
        let label = "\(appearance) \(token.name) \(token.hex)"
        XCTAssertTrue(Self.svgColors.contains(token.source), "\(label): source \(token.source) is not in the SVG")
        XCTAssertFalse(token.reason.isEmpty, "\(label): a step needs its reason")
        let derived = token.step.apply(to: ThemeColor(hex: token.source))
        XCTAssertEqual(derived.hex, "#" + token.hex, "\(label): \(token.step) of \(token.source)")
      }
    }
  }

  func testTheTokensAreWhatThePalettesUse() {
    XCTAssertEqual(UseAIPalette.corcDark.bg.hex, "#" + token("bg", .dark).hex)
    XCTAssertEqual(UseAIPalette.corcLight.text.hex, "#" + token("text", .light).hex)
    XCTAssertEqual(TerminalPalette.corcDark.ansi.map(\.hex), (0..<16).map { "#" + token("ansi\($0)", .dark).hex })
    XCTAssertEqual(TerminalPalette.corcLight.ansi.map(\.hex), (0..<16).map { "#" + token("ansi\($0)", .light).hex })
  }

  func testEverySourceHasANoteAndItsSVGIDExists() {
    let svg = Self.svgText
    var sources: Set<String> = []
    for appearance in [ThemeAppearance.light, .dark] {
      sources.formUnion(CorcPaletteSource.tokens(appearance).map(\.source))
    }
    XCTAssertEqual(sources, Set(CorcPaletteSource.sourceNotes.keys), "a note for each source, none left over")
    for source in sources {
      guard let note = CorcPaletteSource.sourceNotes[source] else { XCTFail("\(source): no note"); continue }
      if let id = note.svgID {
        guard let found = svg.range(of: "id=\"\(id)\"") else { XCTFail("\(source): id \(id) is not in the SVG"); continue }
        // The element or gradient holds its color within the next stretch of the file (a gradient's stops).
        let after = svg[found.upperBound...].prefix(400).lowercased()
        XCTAssertTrue(after.contains("#" + source), "\(source): \(id) does not hold it")
      }
    }
  }

  /// The terminal's six hues must differ enough to tell apart (CIEDE2000 >= 5). Review found dark
  /// ANSI 4 / 5 at 1.04, light 2 / 3 at 2.01 and dark 12 / 13 at 2.38 (contrast does not measure this).
  func testTheSixTerminalHuesCanBeToldApart() {
    let minimum = 5.0
    let sets: [(String, TerminalPalette, [Int])] = [
      ("dark normal", .corcDark, Array(1...6)), ("dark bright", .corcDark, Array(9...14)),
      ("light normal", .corcLight, Array(1...6)), ("light bright", .corcLight, Array(9...14)),
    ]
    for (label, palette, indices) in sets {
      for (offset, first) in indices.enumerated() {
        for second in indices[(offset + 1)...] {
          let distance = ColorDifference.deltaE2000(palette.ansi[first], palette.ansi[second])
          XCTAssertGreaterThanOrEqual(
            distance, minimum, "\(label): ANSI \(first) \(palette.ansi[first].hex) vs \(second) \(palette.ansi[second].hex)")
        }
      }
    }
  }

  func testDeltaE2000MatchesPublishedValues() {
    // The review's own measurements (ΔE00 1.04 and 2.01) of the pairs it flagged.
    let distance = ColorDifference.deltaE2000(ThemeColor(hex: "81808a"), ThemeColor(hex: "82818d"))
    XCTAssertEqual(distance, 1.04, accuracy: 0.05)
    XCTAssertEqual(ColorDifference.deltaE2000(ThemeColor(hex: "6f713c"), ThemeColor(hex: "6f6d36")), 2.01, accuracy: 0.05)
  }

  func testAnUnrecordedStepIsCaught() {
    let bad = CorcToken("x", "123456", from: "1b0f0a", .none, "not the ink")
    XCTAssertNotEqual(bad.step.apply(to: ThemeColor(hex: bad.source)).hex, "#" + bad.hex)
  }

  private func token(_ name: String, _ appearance: ThemeAppearance) -> CorcToken {
    CorcPaletteSource.tokens(appearance).first { $0.name == name }!
  }
}
