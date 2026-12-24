import Foundation
import XCTest

/// review-f1 B11 — the scan for "72 %" reads whole string literals: nested interpolations, literals split
/// with `+` or joined as `Text + Text`, multi-line and raw literals, escaped spaces, any Unicode space and
/// a format's `%%` are caught; a `%` modulo inside an interpolation or in code after a string, a format
/// specifier, a regex literal and a comment are not.
final class SwiftStringLiteralsTests: XCTestCase {
  /// Built at run time: a typed escape could land decoded in the file.
  private static let backslash = "\\"
  private static let noBreakSpace = String(Unicode.Scalar(0x00A0)!)
  private static let placeholder = String(SwiftStringLiterals.placeholder)

  private func spaced(_ source: String) -> Bool {
    !PercentSpacing.spacedPercents(in: source).isEmpty
  }

  /// ⟲ Each way of writing a space before % in a literal is caught.
  func testASpaceBeforeAPercentIsCaughtHoweverTheLiteralIsWritten() {
    let bs = Self.backslash
    let cases: [(String, String)] = [
      ("a digit", "text: \"Context 72 % — a fresh session\""),
      ("an interpolation", "text: \"Context \(bs)(percent) % used\""),
      ("a no-break space", "text: \"Context 72\(Self.noBreakSpace)% used\""),
      ("nested parentheses", "text: \"Context \(bs)(Int(x.rounded())) % used\""),
      ("a string in the interpolation", "text: \"Context \(bs)(f(\"a)\")) % used\""),
      ("a split literal", "text: \"Context \(bs)(p)\" + \" %\""),
      ("a literal split over lines", "text: \"Context 72\"\n      + \" % used\""),
      ("a multi-line literal", "let text = \"\"\"\n  Context 72 % used\n  \"\"\""),
      ("an escaped no-break space", "text: \"72\(bs)u{00A0}%\""),
      ("a raw literal", "text: #\"Context 72 % used\"#"),
    ]
    for (name, source) in cases {
      XCTAssertTrue(spaced(source), "missed: \(name) — \(source)")
    }
  }

  /// ⟲ A percent with no space, a format specifier, a `%` modulo in an interpolation or in code, a
  /// division and a comment are not.
  func testAModuloAFormatStringAndACommentAreNotText() {
    let bs = Self.backslash
    let cases: [(String, String)] = [
      ("no space", "text: \"Context 72% used\""),
      ("a format with no space", "String(format: \"%d%%\", n)"),
      ("positional formats", "String(format: \"%1$d %2$d\", a, b)"),
      ("a format fragment after a space", "s += \" %d items\""),
      ("a modulo in an interpolation", "\"row \(bs)((index + 10) % 7)\""),
      ("a digit modulo in an interpolation", "\"row \(bs)(index + 1 % count)\""),
      ("a modulo after a string", "let a = \"x\"; let b = 10 % 3"),
      ("a modulo argument", "foo(\"x 1\", count % 2)"),
      ("a modulo after a joined string", "let a = \"x 1\" + b % 2"),
      ("a line comment", "let a = 1 // Context 72 % used"),
      ("a block comment", "let a = 1 /* 72 % */"),
    ]
    for (name, source) in cases {
      XCTAssertFalse(spaced(source), "false positive: \(name) — \(source)")
    }
  }

  /// ⟲ (review-hyg8, the B11 remainder) Other spaces, a format's `%%`, a literal that starts with the
  /// space, `Text + Text`, and a string after a regex literal that holds a quote are caught too.
  func testTheB11RemainderIsCaught() {
    let bs = Self.backslash
    let space = { (scalar: UInt32) in String(Unicode.Scalar(scalar)!) }
    let cases: [(String, String)] = [
      ("a thin space", "text: \"Context 72\(space(0x2009))% used\""),
      ("a figure space", "text: \"Context 72\(space(0x2007))% used\""),
      ("an ideographic space", "text: \"Context 72\(space(0x3000))% used\""),
      ("a tab", "text: \"Context 72\(bs)t% used\""),
      ("a format", "String(format: \"%d %%\", n)"),
      ("a decimal format", "String(format: \"%.0f %%\", v)"),
      ("an appended percent", "s += \" %\""),
      ("a Text that starts with the space", "Text(\"Context \(bs)(p)\") + Text(\" %\")"),
      ("Text + Text", "Text(\"Context \(bs)(p) \") + Text(\"%\")"),
      ("Text + Text over lines", "Text(\"Context 72 \")\n      + Text(verbatim: \"%\")"),
      ("after a regex with a quote", "let r = /\"/; let t = \"Context 72 % used\""),
      ("after an extended regex with a quote", "let r = #/a\"b/#; let t = \"Context 72 % used\""),
      ("a string between two divisions", "let q = a /b + \"Context 72 % used\".count / 2"),
    ]
    for (name, source) in cases {
      XCTAssertTrue(spaced(source), "missed: \(name) — \(source)")
    }
  }

  /// The texts as read: escapes decoded, each interpolation one placeholder, joined literals one text.
  func testTheTextsAreReadWhole() {
    let bs = Self.backslash
    let source = "let a = \"x \(bs)(f(\"y\")) z\" + \"!\"; let b = #\"r\(bs)n\"#; let c = \"q\(bs)\"\(bs)u{41}\""
    XCTAssertEqual(SwiftStringLiterals.texts(in: source), ["x \(Self.placeholder) z!", "r\(bs)n", "q\"A"])
  }
}
