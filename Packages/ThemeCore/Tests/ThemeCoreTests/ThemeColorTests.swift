import ThemeCore
import XCTest

/// The color math every contrast claim rests on (WCAG 2.x).
final class ThemeColorTests: XCTestCase {
  func testHexAndCSSParse() {
    XCTAssertEqual(ThemeColor(hex: "#16161a").hex, "#16161a")
    XCTAssertEqual(ThemeColor(hex: "e8e6e3").hex, "#e8e6e3")
    XCTAssertEqual(ThemeColor(css: "#fff")?.hex, "#ffffff")
    let border = ThemeColor(css: "rgba(16,28,56,0.12)")
    XCTAssertEqual(border?.hex, "#101c38")
    XCTAssertEqual(border?.alpha, 0.12)
    XCTAssertEqual(ThemeColor(css: "rgba(10, 10, 12, 0.92)")?.alpha, 0.92)
    XCTAssertNil(ThemeColor(css: "rgba(300,0,0,1)"))
    XCTAssertNil(ThemeColor(css: "hsl(0,0%,0%)"))
    XCTAssertNil(ThemeColor(css: "#12345"))
  }

  func testContrastMatchesKnownWCAGValues() {
    let white = ThemeColor(hex: "ffffff")
    let black = ThemeColor(hex: "000000")
    XCTAssertEqual(ThemeColor.contrast(white, black), 21, accuracy: 0.001)
    XCTAssertEqual(ThemeColor.contrast(black, white), 21, accuracy: 0.001)
    XCTAssertEqual(ThemeColor.contrast(white, white), 1, accuracy: 0.001)
    // #767676 is the classic lightest gray that passes 4.5:1 on white.
    XCTAssertEqual(ThemeColor.contrast(ThemeColor(hex: "767676"), white), 4.54, accuracy: 0.01)
  }

  func testCompositingOverAnOpaqueSurfaceIsOpaqueAndBlends() {
    let result = ThemeColor(hex: "ffffff").opacity(0.5).composited(over: ThemeColor(hex: "000000"))
    XCTAssertEqual(result.alpha, 1)
    XCTAssertEqual(result.red, 0.5, accuracy: 0.0001)
    // The plan's selection hex: Coral Dark accent at 35 % on its background.
    XCTAssertEqual(ThemeColor(hex: "d97757").opacity(0.35).composited(over: ThemeColor(hex: "16161a")).hex, "#5a382f")
  }

  func testLightAndDarkFollowClaudesLumaRule() {
    XCTAssertTrue(ThemeColor(hex: "f7f8fb").isLight)
    XCTAssertTrue(ThemeColor(hex: "ffffff").isLight)
    XCTAssertFalse(ThemeColor(hex: "16161a").isLight)
    XCTAssertFalse(ThemeColor(hex: "000000").isLight)
    // Claude weighs green by Rec. 709 (0.7152), not Rec. 601 (0.587): #00c000 is light to Claude
    // (0.539) though Rec. 601 would call it dark (0.442).
    XCTAssertTrue(ThemeColor(hex: "00c000").isLight)
    // And the other way: #ff5a5a is dark to Claude (0.491), light by Rec. 601 (0.546).
    XCTAssertFalse(ThemeColor(hex: "ff5a5a").isLight)
  }
}
