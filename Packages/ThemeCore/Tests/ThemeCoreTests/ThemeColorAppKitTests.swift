import AppKit
import ThemeCore
import ThemeCoreAppKit
import XCTest

final class ThemeColorAppKitTests: XCTestCase {
  func testTheNSColorIsTheSameSRGBColor() throws {
    let color = ThemeColor(hex: "d97757").opacity(0.35)
    let converted = try XCTUnwrap(color.nsColor.usingColorSpace(.sRGB))
    XCTAssertEqual(converted.redComponent, color.red, accuracy: 0.0001)
    XCTAssertEqual(converted.greenComponent, color.green, accuracy: 0.0001)
    XCTAssertEqual(converted.blueComponent, color.blue, accuracy: 0.0001)
    XCTAssertEqual(converted.alphaComponent, 0.35, accuracy: 0.0001)
    XCTAssertEqual(color.nsColor.colorSpace, .sRGB)
  }
}
