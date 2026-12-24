import Foundation

/// Task 7b — the view boundary. Persisted edit offsets are UTF-8 byte offsets into the source
/// revision (P-2). TextKit / AppKit works in UTF-16 (`NSString`) units. This bridge is the ONLY
/// place a UTF-8 byte offset converts to a UTF-16 offset, and it does so by decoding the exact
/// source-byte prefix — never by assuming a 1:1 unit mapping. A byte offset that lands in the middle
/// of a UTF-8 scalar is rejected (`nil`), so a split emoji or combining mark can never produce a
/// bogus range.
public enum TextKitOffsetBridge {

  /// The UTF-16 offset (NSString index) corresponding to a UTF-8 byte offset into `source`.
  /// Returns `nil` if the offset is out of range or falls inside a UTF-8 scalar.
  public static func utf16Offset(ofUTF8 byteOffset: Int, in source: [UInt8]) -> Int? {
    guard byteOffset >= 0, byteOffset <= source.count else { return nil }
    guard let prefix = String(bytes: source[0..<byteOffset], encoding: .utf8) else {
      return nil
    }
    return prefix.utf16.count
  }

  /// The TextKit `NSRange` (UTF-16 units) for a `SourceRange` (UTF-8 byte offsets) into `source`.
  /// Returns `nil` if either endpoint is out of range, falls inside a scalar, or is inverted.
  public static func nsRange(for range: SourceRange, in source: [UInt8]) -> NSRange? {
    guard let lower = utf16Offset(ofUTF8: range.startUTF8Offset, in: source),
      let upper = utf16Offset(ofUTF8: range.endUTF8Offset, in: source),
      upper >= lower
    else {
      return nil
    }
    return NSRange(location: lower, length: upper - lower)
  }

  /// Reverse conversion: the UTF-8 byte offset for a UTF-16 (NSString) offset into `source`.
  /// Returns `nil` if the offset is out of range or splits a UTF-16 surrogate pair.
  public static func utf8Offset(ofUTF16 utf16Offset: Int, in source: [UInt8]) -> Int? {
    guard utf16Offset >= 0 else { return nil }
    let text = String(decoding: source, as: UTF8.self)
    let utf16 = text.utf16
    guard utf16Offset <= utf16.count else { return nil }
    let utf16Index = utf16.index(utf16.startIndex, offsetBy: utf16Offset)
    guard let scalarIndex = utf16Index.samePosition(in: text.unicodeScalars) else {
      return nil  // split a surrogate pair
    }
    let stringIndex = scalarIndex.samePosition(in: text)!
    return text.utf8.distance(from: text.utf8.startIndex, to: stringIndex.samePosition(in: text.utf8)!)
  }
}
