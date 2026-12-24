import CryptoKit
import Foundation
import Markdown

/// Task 7a — the immutable document core for the lossless rendered-Markdown proof.
///
/// A `DocumentSnapshot` is the exact bytes of a Markdown source revision at open time, plus the
/// per-document `flavor` (OD-2) and a stable content `revision` (a CryptoKit SHA-256 digest of the
/// exact bytes). Its central invariant is byte-losslessness: a no-edit open→save returns the source
/// bytes verbatim, so `SHA-256(source) == SHA-256(saved)` for every document regardless of flavor
/// (P-1). The document is NEVER parsed-and-reserialized on the round trip.
///
/// Every behavioral guard carries a `// MUTATION POINT n:` label proven by exactly one named test in
/// `RoundTripTests`. `reserializedSource()` exists so the reserialize mutation is a real, compilable
/// one-line swap that demonstrably loses bytes.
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
  /// MUTATION POINT 1 (reserialize-on-save): replacing `return source` with
  /// `return reserializedSource()` re-emits the parsed AST and loses byte-identity —
  /// `testNoEditRoundTripIsByteIdenticalForEveryFixture` goes RED.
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

  /// The lossy reserialization path: parse the source into a `swift-markdown` AST and re-emit it
  /// with `MarkupFormatter`. This normalizes whitespace, list markers, table padding, and protected
  /// constructs, so it is NOT byte-lossless. It exists ONLY to make MUTATION POINT 1 a real,
  /// executable swap — production code never calls it on the save path.
  public func reserializedSource() -> [UInt8] {
    guard let text = String(bytes: source, encoding: .utf8) else { return source }
    let document = Document(parsing: text, options: parseOptions(for: flavor))
    return Array(document.format().utf8)
  }
}

/// The `swift-markdown` parse options for a flavor. GitLab-flavored documents enable block-directive
/// parsing (the closest in-parser analog to GLFM's directive-style extensions); the union enables it
/// too. GitHub-flavored documents use the CommonMark/GFM core options. This is the single place
/// flavor influences parsing (P-1/OD-2: it never changes source bytes).
func parseOptions(for flavor: DocumentFlavor) -> ParseOptions {
  switch flavor {
  case .strictlyGitHub:
    return []
  case .strictlyGitLab, .both:
    return [.parseBlockDirectives]
  }
}
