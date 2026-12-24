import CryptoKit
import Foundation

// EXTRACTION NOTE (DocumentCore, Option B — command-orc ruling 2026-09-08). This is the Task 7a
// DocumentSnapshot with its PROOF-ONLY scaffolding removed so DocumentCore depends on Foundation +
// CryptoKit only. Removed relative to the source
// (Prototypes/FoundationProofs/Markdown/RenderedEditorPrototype/DocumentSnapshot.swift):
//   • `import Markdown`
//   • `func reserializedSource() -> [UInt8]`  (parsed-and-reserialized the source via swift-markdown)
//   • the free function `parseOptions(for:) -> ParseOptions`
// Those existed ONLY to make the Task 7 "reserialize-on-save" mutation (MUTATION POINT 1) a compilable
// one-line swap; the source's own docs state production never calls them. ALL production code paths are
// preserved character-for-character: `save()` returns the source bytes, the SHA-256 `revision`, and
// `lineEndingNormalizedSave()`. The sibling files in this package (DocumentReconciler,
// TextKitOffsetBridge) are byte-identical to the Task 7 source.

/// Task 7a — the immutable document core for the lossless rendered-Markdown proof.
///
/// A `DocumentSnapshot` is the exact bytes of a Markdown source revision at open time, plus the
/// per-document `flavor` (OD-2) and a stable content `revision` (a CryptoKit SHA-256 digest of the
/// exact bytes). Its central invariant is byte-losslessness: a no-edit open→save returns the source
/// bytes verbatim, so `SHA-256(source) == SHA-256(saved)` for every document regardless of flavor
/// (P-1). The document is NEVER parsed-and-reserialized on the round trip.
///
/// Every behavioral guard carries a `// MUTATION POINT n:` label proven by exactly one named test in
/// `RoundTripTests`.
public enum DocumentFlavor: String, Codable, Sendable, Equatable {
  /// GitHub Flavored Markdown only.
  case strictlyGitHub
  /// GitLab Flavored Markdown only.
  case strictlyGitLab
  /// The union — a document that may mix constructs from either forge.
  case both
}

public struct DocumentSnapshot: Sendable, Equatable {
  /// The exact source bytes at open time. Immutable; never normalized.
  public let source: [UInt8]

  /// The per-document flavor (OD-2). Disambiguates constructs the two forges parse/render
  /// differently. Byte-losslessness is flavor-agnostic.
  public let flavor: DocumentFlavor

  /// A stable content revision of the source bytes — the lowercase hex SHA-256 digest of `source`.
  /// A save whose `expectedRevision` differs from the file's current on-disk revision fails closed
  /// (the 7c reconciliation core builds on this).
  public let revision: String

  public init(source: [UInt8], flavor: DocumentFlavor) {
    self.source = source
    self.flavor = flavor
    self.revision = Self.contentRevision(of: source)
  }

  /// Convenience initializer from a UTF-8 string. Returns the exact UTF-8 bytes of `text`.
  public init(utf8String text: String, flavor: DocumentFlavor) {
    self.init(source: Array(text.utf8), flavor: flavor)
  }

  /// The lowercase hex SHA-256 digest of arbitrary source bytes.
  public static func contentRevision(of bytes: [UInt8]) -> String {
    SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
  }

  /// Persist the document after NO semantic edit.
  ///
  /// The losslessness core: the preserved source bytes are returned verbatim. The document is not
  /// parsed and re-emitted, so no whitespace, protected span, or line ending can drift.
  ///
  /// MUTATION POINT 1b (line-ending normalization): replacing `return source` with
  /// `return lineEndingNormalizedSave()` rewrites CRLF and lone-CR terminators to LF —
  /// `testMixedLineEndingsAreNeverNormalized` goes RED (the umbrella round-trip test reddens too).
  public func save() -> [UInt8] {
    return source
  }

  /// The source with every CRLF and lone-CR terminator rewritten to LF. NOT byte-lossless for any
  /// document that uses CRLF or CR endings. It exists ONLY to make MUTATION POINT 1b a real,
  /// executable swap; production code never calls it on the save path.
  public func lineEndingNormalizedSave() -> [UInt8] {
    var normalized: [UInt8] = []
    normalized.reserveCapacity(source.count)
    var i = 0
    while i < source.count {
      let b = source[i]
      if b == 0x0D {  // \r
        normalized.append(0x0A)  // -> \n
        if i + 1 < source.count && source[i + 1] == 0x0A {
          i += 2
        } else {
          i += 1
        }
      } else {
        normalized.append(b)
        i += 1
      }
    }
    return normalized
  }
}
