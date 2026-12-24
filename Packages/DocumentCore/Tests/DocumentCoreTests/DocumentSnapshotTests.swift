import XCTest
import DocumentCore

/// Proves the REAL production behavior DocumentSnapshot exists for — byte-lossless save and the
/// SHA-256 content revision — after the Option-B extraction. (The removed proof-only methods,
/// reserializedSource()/parseOptions, are intentionally not exercised; they no longer exist.)
final class DocumentSnapshotTests: XCTestCase {
  func testNoEditSaveReturnsSourceBytesVerbatim() {
    // Mixed line endings + a trailing newline — nothing may be normalized on the save path.
    let bytes: [UInt8] = Array("# Title\r\nmixed\r endings\n".utf8)
    let doc = DocumentSnapshot(source: bytes, flavor: .both)
    XCTAssertEqual(doc.save(), bytes)
  }

  func testRevisionIsLowercaseHexSHA256OfSource() {
    let doc = DocumentSnapshot(utf8String: "hello world", flavor: .strictlyGitHub)
    // Known SHA-256("hello world").
    XCTAssertEqual(doc.revision, "b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9")
    XCTAssertEqual(doc.revision, DocumentSnapshot.contentRevision(of: Array("hello world".utf8)))
  }

  func testSavePreservesLineEndingsWhileTheProofOnlyNormalizerRewritesThem() {
    let crlf: [UInt8] = Array("a\r\nb\rc".utf8)
    let doc = DocumentSnapshot(source: crlf, flavor: .both)
    XCTAssertEqual(doc.save(), crlf)                                  // production: verbatim
    XCTAssertEqual(doc.lineEndingNormalizedSave(), Array("a\nb\nc".utf8))  // proof-only lossy path
    XCTAssertNotEqual(doc.lineEndingNormalizedSave(), crlf)
  }
}
