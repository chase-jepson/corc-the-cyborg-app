import XCTest

@testable import DocumentCore

final class MergeByteIntegrityTests: XCTestCase {
  func testMergeRefusesInvalidUTF8InEverySourceRevisionWithoutChangingChoices() {
    let valid = Array("one\ntwo\n".utf8)
    let invalid: [UInt8] = [0x6f, 0x6e, 0x65, 0x0a, 0xff, 0x0a]
    for invalidSource in 0..<3 {
      let sources = (0..<3).map { RevisionedBytes($0 == invalidSource ? invalid : valid) }
      let conflict = Conflict(base: sources[0], local: sources[1], external: sources[2])

      XCTAssertEqual(
        DocumentReconciler().resolve(conflict, choosing: .merge), .mergeRefusedInvalidUTF8,
        "invalid source \(invalidSource)")
      XCTAssertEqual(conflict.base.bytes, sources[0].bytes)
      XCTAssertEqual(conflict.local.bytes, sources[1].bytes)
      XCTAssertEqual(conflict.external.bytes, sources[2].bytes)
      guard case .adoptedExternal(let adopted, let retainedLocal) =
        DocumentReconciler().resolve(conflict, choosing: .reload)
      else { return XCTFail("reload unavailable") }
      XCTAssertEqual(adopted.bytes, conflict.external.bytes)
      XCTAssertEqual(retainedLocal.bytes, conflict.local.bytes)
      guard case .keptLocalPendingConfirmation(let kept, let external) =
        DocumentReconciler().resolve(conflict, choosing: .keepLocal)
      else { return XCTFail("keep-local unavailable") }
      XCTAssertEqual(kept.bytes, conflict.local.bytes)
      XCTAssertEqual(external.bytes, conflict.external.bytes)
    }
  }

  func testDisjointMergePreservesExternalDecomposedUTF8Bytes() {
    let base = RevisionedBytes(Array("one\né\nthree\n".utf8))
    let local = RevisionedBytes(Array("LOCAL\né\nthree\n".utf8))
    let external = RevisionedBytes(Array("one\ne\u{301}\nthree\n".utf8))
    let conflict = Conflict(base: base, local: local, external: external)

    guard case .merged(let merged, let report) = DocumentReconciler().resolve(conflict, choosing: .merge)
    else { return XCTFail("expected a merge") }
    XCTAssertFalse(report.hasConflicts)
    XCTAssertEqual(merged.bytes, Array("LOCAL\ne\u{301}\nthree\n".utf8))
  }
}
