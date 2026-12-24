import ThemeCore
import XCTest

/// A4: one System ink per role, each exactly what the app draws today. A change detector — the proof
/// that System looks like today is the pixel comparison with `main` (A7, A13).
final class RoleTableTests: XCTestCase {
  func testSystemInksAreTodaysValues() {
    let expected: [ThemeRole: ThemeInk] = [
      .windowBackground: .system(.windowBackground, opacity: 1),
      .contentStrip: .system(.barMaterial, opacity: 1),
      .separator: .system(.separator, opacity: 1),
      .text: .system(.primary, opacity: 1),
      .secondaryText: .system(.secondary, opacity: 1),
      .tertiaryText: .system(.tertiary, opacity: 1),
      .controlFill: .system(.tertiary, opacity: 1),
      .disabledControl: .system(.tertiary, opacity: 1),
      .placeholderText: .system(.placeholderText, opacity: 1),
      .textOnAccent: .system(.unmodified, opacity: 1),
      .accent: .system(.accent, opacity: 1),
      .controlTint: .system(.unmodified, opacity: 1),
      .selectionTint: .system(.selectedContentBackground, opacity: 0.25),
      .success: .system(.green, opacity: 1),
      .usageNormal: .system(.accent, opacity: 1),
      .warning: .system(.orange, opacity: 1),
      .errorText: .system(.red, opacity: 1),
      .criticalFill: .system(.red, opacity: 1),
      .idle: .system(.secondaryColor, opacity: 1),
      .missingFolderTint: .system(.orange, opacity: 0.15),
      .saveConflictTint: .system(.orange, opacity: 0.12),
      .gitErrorTint: .system(.red, opacity: 0.08),
      .barTrack: .system(.quaternary, opacity: 1),
      .subtleFill: .system(.quaternary, opacity: 1),
      .helpBlockFill: .system(.quaternary, opacity: 0.5),
      .keyCapFill: .system(.quaternary, opacity: 0.6),
      .keyCapBorder: .system(.quaternary, opacity: 1),
      .chipFill: .system(.secondaryColor, opacity: 0.15),
      .hunkFill: .system(.gray, opacity: 0.1),
      .diffAdded: .system(.green, opacity: 0.15),
      .diffRemoved: .system(.red, opacity: 0.15),
    ]
    XCTAssertEqual(Set(expected.keys), Set(ThemeRole.allCases), "every role has a System ink")
    for role in ThemeRole.allCases {
      XCTAssertEqual(RoleTable.system.ink(role), expected[role], "\(role)")
    }
  }

  /// A role added without a named ink would crash at draw time (`RoleTable.ink` preconditions).
  func testEveryRoleHasAColorInEveryNamedTheme() {
    for palette in ThemeID.namedVariants.map(\.palette) {
      let table = RoleTable.named(palette)
      for role in ThemeRole.allCases {
        guard case .color = table.ink(role) else { return XCTFail("\(role) has no color") }
      }
    }
  }

  func testNamedThemesUseUseAIRoles() {
    let palette = UseAIPalette.auroraDark
    let table = RoleTable.named(palette)
    XCTAssertEqual(table.ink(.windowBackground), .color(palette.bg))
    XCTAssertEqual(table.ink(.contentStrip), .color(palette.card))
    XCTAssertEqual(table.ink(.separator), .color(palette.cardBorder))
    XCTAssertEqual(table.ink(.secondaryText), .color(palette.muted))
    XCTAssertEqual(table.ink(.textOnAccent), .color(palette.accentContrast))
    XCTAssertEqual(table.ink(.success), .color(palette.ok))
    XCTAssertEqual(table.ink(.usageNormal), .color(palette.ok), "P11: the success color fills the bars")
    XCTAssertEqual(table.ink(.errorText), .color(palette.criticalText))
    XCTAssertEqual(table.ink(.criticalFill), .color(palette.critical))
    XCTAssertEqual(table.ink(.barTrack), .color(palette.track))
    XCTAssertEqual(table.ink(.helpBlockFill), .color(palette.track.opacity(RoleTable.subtleFillOpacity)))
    XCTAssertEqual(table.ink(.keyCapBorder), .color(palette.track))
    XCTAssertEqual(table.ink(.missingFolderTint), .color(palette.warning.opacity(0.15)))
    XCTAssertEqual(table.ink(.saveConflictTint), .color(palette.warning.opacity(0.08)), "lighter than System's 12 %")
    XCTAssertEqual(table.ink(.diffAdded), .color(ThemeColor(hex: "3fb950").opacity(0.10)))
    XCTAssertEqual(RoleTable.named(.harborLight).ink(.diffRemoved), .color(ThemeColor(hex: "cf222e").opacity(0.10)))
  }

  /// H1: the content layer's third level fills control bezels, so it is the theme text at the weight of
  /// macOS's own bezel (5 %), never a text color.
  func testANamedControlFillIsTheTextAtTheBezelsWeight() {
    XCTAssertEqual(RoleTable.namedControlFillOpacity, 0.05)
    for palette in ThemeID.namedVariants.map(\.palette) {
      XCTAssertEqual(RoleTable.named(palette).ink(.controlFill), .color(palette.text.opacity(0.05)))
    }
  }

  /// N1: a disabled control's third level (its label; its bezel at about half) is the theme text at 35 %.
  func testANamedDisabledControlIsTheTextAtADimmedLabelsWeight() {
    XCTAssertEqual(RoleTable.namedDisabledControlOpacity, 0.35)
    for palette in ThemeID.namedVariants.map(\.palette) {
      XCTAssertEqual(RoleTable.named(palette).ink(.disabledControl), .color(palette.text.opacity(0.35)))
    }
  }
}
