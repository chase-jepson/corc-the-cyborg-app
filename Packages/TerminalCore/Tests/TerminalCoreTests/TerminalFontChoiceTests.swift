import TerminalCore
import XCTest

/// Shell prompts (starship, powerlevel10k) draw private-use Nerd Font icons. A pane whose font has no
/// such glyphs shows empty boxes, so a pane uses an installed Nerd Font — and the system monospaced
/// font (`nil`) only when none is installed.
final class TerminalFontChoiceTests: XCTestCase {
  /// The Nerd Font families installed on the owner's Mac (NSFontManager, 2026-09-28).
  private let ownerFamilies = [
    "Helvetica", "JetBrainsMono Nerd Font", "JetBrainsMono Nerd Font Mono",
    "JetBrainsMono Nerd Font Propo", "JetBrainsMonoNL Nerd Font", "JetBrainsMonoNL Nerd Font Mono",
    "JetBrainsMonoNL Nerd Font Propo", "Menlo",
  ]

  func testPicksTheMonoVariantOfTheOwnersInstalledNerdFont() {
    XCTAssertEqual(
      TerminalFontChoice.preferredFamilies(installedFamilies: ownerFamilies),
      ["JetBrainsMono Nerd Font Mono", "JetBrainsMonoNL Nerd Font Mono", "JetBrainsMono Nerd Font",
       "JetBrainsMonoNL Nerd Font"])
  }

  func testNoNerdFontInstalledKeepsTheSystemFont() {
    XCTAssertEqual(TerminalFontChoice.preferredFamilies(installedFamilies: ["Helvetica", "Menlo", "SF Mono"]), [])
  }

  func testKnownFamiliesWinInPreferenceOrderRegardlessOfInstallOrder() {
    XCTAssertEqual(
      TerminalFontChoice.preferredFamilies(installedFamilies: [
        "Hack Nerd Font Mono", "JetBrainsMono Nerd Font Mono", "MesloLGS Nerd Font Mono",
      ]),
      ["MesloLGS Nerd Font Mono", "JetBrainsMono Nerd Font Mono", "Hack Nerd Font Mono"])
  }

  func testAnUnlistedNerdFontPrefersItsMonoVariantAndNeverAProportionalOne() {
    XCTAssertEqual(
      TerminalFontChoice.preferredFamilies(installedFamilies: [
        "Iosevka Nerd Font Propo", "Iosevka Nerd Font", "Iosevka Nerd Font Mono",
      ]),
      ["Iosevka Nerd Font Mono", "Iosevka Nerd Font"])
    XCTAssertEqual(TerminalFontChoice.preferredFamilies(installedFamilies: ["Iosevka Nerd Font Propo"]), [])
  }

  func testLegacyNerdFontFamilyNamesAreRecognized() {
    // powerlevel10k's recommended font is a patched Meslo whose family name has no "Nerd Font".
    XCTAssertEqual(TerminalFontChoice.preferredFamilies(installedFamilies: ["Menlo", "MesloLGS NF"]), ["MesloLGS NF"])
  }

  /// "Symbols Nerd Font" carries only icons — no letters — so SwiftTerm would measure the cell from a
  /// missing "W" and draw on the wrong grid.
  func testIconOnlySymbolsFamiliesAreNeverPicked() {
    XCTAssertEqual(
      TerminalFontChoice.preferredFamilies(installedFamilies: [
        "Menlo", "Symbols Nerd Font Mono", "Symbols Nerd Font", "UbuntuMono Nerd Font Mono",
      ]),
      ["UbuntuMono Nerd Font Mono"])
  }

  /// A family with no regular face does not end the search: the next installed Nerd Font is tried.
  func testFirstResolvableSkipsAFamilyThatHasNoRegularFace() {
    let resolved = TerminalFontChoice.firstResolvable(
      installedFamilies: ["Hack Nerd Font Mono", "MesloLGS Nerd Font Mono"],
      resolve: { $0 == "MesloLGS Nerd Font Mono" ? nil : "font:\($0)" })
    XCTAssertEqual(resolved, "font:Hack Nerd Font Mono")
    XCTAssertNil(
      TerminalFontChoice.firstResolvable(installedFamilies: ["Hack Nerd Font Mono"], resolve: { _ -> String? in nil }))
  }
}
