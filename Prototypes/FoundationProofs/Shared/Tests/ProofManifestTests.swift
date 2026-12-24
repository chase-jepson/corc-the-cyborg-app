import Foundation
import XCTest

#if canImport(ProofHarness)
  @testable import ProofHarness
#endif

final class ProofManifestTests: XCTestCase {
  func testCompleteFixtureDecodesToExactProofTypes() throws {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    let manifest = try decoder.decode(
      FoundationProofManifest.self,
      from: TestSupport.fixture(named: "complete.json")
    )

    XCTAssertEqual(manifest.result.proofID, "foundation-harness")
    XCTAssertEqual(manifest.result.verdict, .accepted)
    XCTAssertEqual(manifest.result.assertions.count, 1)
    XCTAssertEqual(manifest.result.negativeControl.name, "fixture negative control")
    XCTAssertEqual(
      manifest.artifactHashes["synthetic-artifact.txt"],
      String(repeating: "c", count: 64)
    )
    XCTAssertNoThrow(try manifest.validate())

    let publicResult = try FoundationProofResult(
      proofID: manifest.result.proofID,
      revision: manifest.result.revision,
      sourceRevision: manifest.result.sourceRevision,
      startedAt: manifest.result.startedAt,
      finishedAt: manifest.result.finishedAt,
      verdict: manifest.result.verdict,
      toolVersions: manifest.result.toolVersions,
      requirementIDs: manifest.result.requirementIDs,
      assertions: manifest.result.assertions,
      negativeControl: manifest.result.negativeControl,
      constraints: manifest.result.constraints,
      blockedReason: manifest.result.blockedReason
    )
    XCTAssertEqual(manifest.result, publicResult)
  }

  func testMissingRequiredFieldsCannotDecode() throws {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    XCTAssertThrowsError(
      try decoder.decode(
        FoundationProofManifest.self,
        from: TestSupport.fixture(named: "missing-required-fields.json")
      )
    )
  }

  func testSemanticInvalidityCannotDecode() throws {
    var object =
      try JSONSerialization.jsonObject(
        with: TestSupport.fixture(named: "complete.json")
      ) as! [String: Any]
    var result = object["result"] as! [String: Any]
    var assertions = result["assertions"] as! [[String: Any]]
    assertions[0]["passed"] = false
    result["assertions"] = assertions
    object["result"] = result
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    XCTAssertThrowsError(try decoder.decode(FoundationProofManifest.self, from: data))
  }

  func testAcceptedWithConstraintUsesContractSpelling() throws {
    XCTAssertEqual(ProofVerdict.acceptedWithConstraint.rawValue, "accepted-with-constraint")
  }

  func testAcceptedRejectsFailedAssertion() throws {
    let manifest = makeManifest(
      verdict: .accepted,
      assertions: [makeAssertion(passed: false)]
    )

    XCTAssertThrowsError(try manifest.validate()) { error in
      XCTAssertEqual(error as? ProofManifestValidationError, .acceptedProofHasFailedAssertion)
    }
  }

  func testAcceptedRejectsEmptyAssertions() throws {
    let manifest = makeManifest(verdict: .accepted, assertions: [])

    XCTAssertThrowsError(try manifest.validate()) { error in
      XCTAssertEqual(error as? ProofManifestValidationError, .acceptedProofHasNoAssertions)
    }
  }

  func testAcceptedRejectsFailedNegativeControl() throws {
    let manifest = makeManifest(
      verdict: .accepted,
      negativeControl: makeAssertion(name: "negative", passed: false)
    )

    XCTAssertThrowsError(try manifest.validate()) { error in
      XCTAssertEqual(error as? ProofManifestValidationError, .acceptedProofHasFailedNegativeControl)
    }
  }

  func testAcceptedWithConstraintRequiresConstraint() throws {
    let manifest = makeManifest(verdict: .acceptedWithConstraint, constraints: [])

    XCTAssertThrowsError(try manifest.validate()) { error in
      XCTAssertEqual(error as? ProofManifestValidationError, .acceptedProofHasNoConstraint)
    }
  }

  func testAcceptedWithConstraintRejectsFailedAssertion() throws {
    let manifest = makeManifest(
      verdict: .acceptedWithConstraint,
      assertions: [makeAssertion(passed: false)],
      constraints: ["fixture constraint"]
    )

    XCTAssertThrowsError(try manifest.validate()) { error in
      XCTAssertEqual(error as? ProofManifestValidationError, .acceptedProofHasFailedAssertion)
    }
  }

  func testBlockedRequiresReason() throws {
    let manifest = makeManifest(verdict: .blocked, blockedReason: nil)

    XCTAssertThrowsError(try manifest.validate()) { error in
      XCTAssertEqual(error as? ProofManifestValidationError, .blockedProofHasNoReason)
    }
  }

  func testNonBlockedRejectsBlockedReason() throws {
    let manifest = makeManifest(verdict: .rejected, blockedReason: "not actually blocked")

    XCTAssertThrowsError(try manifest.validate()) { error in
      XCTAssertEqual(error as? ProofManifestValidationError, .nonBlockedProofHasBlockedReason)
    }
  }

  func testFinishedAtCannotPrecedeStartedAt() throws {
    let manifest = makeManifest(
      startedAt: Date(timeIntervalSince1970: 2),
      finishedAt: Date(timeIntervalSince1970: 1)
    )

    XCTAssertThrowsError(try manifest.validate()) { error in
      XCTAssertEqual(error as? ProofManifestValidationError, .finishedBeforeStarted)
    }
  }

  func testManifestRejectsEveryStructuralContractViolation() throws {
    let cases: [(String, FoundationProofManifest)] = [
      ("blank proof ID", makeManifest(proofID: " \n ")),
      ("zero revision", makeManifest(revision: 0)),
      ("uppercase source revision", makeManifest(sourceRevision: String(repeating: "A", count: 40))),
      ("empty tool versions", makeManifest(toolVersions: [:])),
      ("blank tool version key", makeManifest(toolVersions: [" ": "6.3.3"])),
      ("blank tool version value", makeManifest(toolVersions: ["swift": " \n"])),
      ("empty requirements", makeManifest(requirementIDs: [])),
      ("duplicate requirements", makeManifest(requirementIDs: ["PB-1", "PB-1"])),
      ("blank requirement", makeManifest(requirementIDs: [" "])),
      ("blank assertion name", makeManifest(assertions: [makeAssertion(name: " \t")])),
      ("bad assertion hash", makeManifest(assertions: [makeAssertion(evidenceSHA256: "a")])),
      ("blank negative control", makeManifest(negativeControl: makeAssertion(name: " "))),
      ("bad negative hash", makeManifest(negativeControl: makeAssertion(evidenceSHA256: "b"))),
      ("blank constraint", makeManifest(constraints: [" "])),
      ("duplicate constraint", makeManifest(constraints: ["one", "one"])),
      ("empty artifacts", makeManifest(artifactHashes: [:])),
      ("blank artifact name", makeManifest(artifactHashes: [" ": String(repeating: "b", count: 64)])),
      ("bad artifact hash", makeManifest(artifactHashes: ["artifact": "b"])),
    ]

    for (name, manifest) in cases {
      XCTAssertThrowsError(try manifest.validate(), name)
    }
  }

  func testRejectedRequiresStructuralEvidenceButMayContainFailure() throws {
    let validRejected = makeManifest(
      verdict: .rejected,
      assertions: [makeAssertion(passed: false)],
      negativeControl: makeAssertion(name: "negative", passed: false)
    )
    XCTAssertNoThrow(try validRejected.validate())

    let invalidRejected = makeManifest(
      verdict: .rejected,
      assertions: [makeAssertion(evidenceSHA256: "bad")]
    )
    XCTAssertThrowsError(try invalidRejected.validate())
  }

  func testDecodingRejectsSchemaForbiddenUnknownKeysAtEveryClosedObject() throws {
    for location in ["manifest", "result", "assertion", "negativeControl"] {
      var manifest = try completeFixtureObject()
      switch location {
      case "manifest":
        manifest["unexpected"] = true
      case "result":
        var result = manifest["result"] as! [String: Any]
        result["unexpected"] = true
        manifest["result"] = result
      case "assertion":
        var result = manifest["result"] as! [String: Any]
        var assertions = result["assertions"] as! [[String: Any]]
        assertions[0]["unexpected"] = true
        result["assertions"] = assertions
        manifest["result"] = result
      default:
        var result = manifest["result"] as! [String: Any]
        var negativeControl = result["negativeControl"] as! [String: Any]
        negativeControl["unexpected"] = true
        result["negativeControl"] = negativeControl
        manifest["result"] = result
      }
      XCTAssertThrowsError(try decode(manifest), location)
    }
  }

  func testDecodingRejectsUntrimmedBlockedReasonAndAnyNonBlockedReason() throws {
    var blocked = try completeFixtureObject()
    var blockedResult = blocked["result"] as! [String: Any]
    blockedResult["verdict"] = "blocked"
    blockedResult["blockedReason"] = " delayed "
    blocked["result"] = blockedResult
    XCTAssertThrowsError(try decode(blocked))

    var rejected = try completeFixtureObject()
    var rejectedResult = rejected["result"] as! [String: Any]
    rejectedResult["verdict"] = "rejected"
    rejectedResult["blockedReason"] = " "
    rejected["result"] = rejectedResult
    XCTAssertThrowsError(try decode(rejected))
  }

  func testDecodingRejectsLeapSecondThatTheExternalContractRejects() throws {
    var manifest = try completeFixtureObject()
    var result = manifest["result"] as! [String: Any]
    result["finishedAt"] = "2026-01-01T00:00:60Z"
    manifest["result"] = result
    XCTAssertThrowsError(try decode(manifest))
  }

  func testSwiftDateTimeParityTable() throws {
    let cases: [(String, String, Bool)] = [
      ("valid leap day and highest offset", "2024-02-29T23:59:59+23:59", true),
      ("year zero", "0000-01-01T00:00:00Z", false),
      ("leap second", "2026-01-01T00:00:60Z", false),
      ("impossible February day", "2026-02-30T00:00:00Z", false),
      ("non leap-year February 29", "2026-02-29T00:00:00Z", false),
      ("hour out of range", "2026-01-01T24:00:00Z", false),
      ("minute out of range", "2026-01-01T00:60:00Z", false),
      ("offset hour out of range", "2026-01-01T00:00:00+24:00", false),
      ("offset minute out of range", "2026-01-01T00:00:00+00:60", false),
    ]

    for (name, dateTime, accepted) in cases {
      var manifest = try completeFixtureObject()
      var result = manifest["result"] as! [String: Any]
      result["startedAt"] = dateTime
      result["finishedAt"] = dateTime
      manifest["result"] = result
      let decoded: Bool
      do {
        _ = try decode(manifest)
        decoded = true
      } catch {
        decoded = false
      }
      XCTAssertEqual(decoded, accepted, name)
    }

    for orderingCase in ManifestMutationCorpus.timestampOrderingCases() {
      let data = try ManifestMutationCorpus.data(for: orderingCase)
      XCTAssertEqual(
        (try? JSONDecoder().decode(FoundationProofManifest.self, from: data)) != nil,
        orderingCase.expectedAccepted,
        orderingCase.name
      )
    }
  }

  private func completeFixtureObject() throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: TestSupport.fixture(named: "complete.json")) as! [String: Any]
  }

  private func decode(_ manifest: [String: Any]) throws -> FoundationProofManifest {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(
      FoundationProofManifest.self,
      from: JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
    )
  }

  private func makeManifest(
    proofID: String = "fixture-proof",
    revision: Int = 1,
    sourceRevision: String = String(repeating: "a", count: 40),
    startedAt: Date = Date(timeIntervalSince1970: 1),
    finishedAt: Date = Date(timeIntervalSince1970: 2),
    verdict: ProofVerdict = .accepted,
    toolVersions: [String: String] = ["swift": "6.3.3"],
    requirementIDs: [String] = ["OR-1"],
    assertions: [ProofAssertion] = [makeAssertion()],
    negativeControl: ProofAssertion = makeAssertion(name: "negative"),
    constraints: [String] = [],
    blockedReason: String? = nil,
    artifactHashes: [String: String] = ["artifact": String(repeating: "b", count: 64)]
  ) -> FoundationProofManifest {
    FoundationProofManifest(
      uncheckedResult: FoundationProofResult(
        uncheckedProofID: proofID,
        revision: revision,
        sourceRevision: sourceRevision,
        startedAt: startedAt,
        finishedAt: finishedAt,
        verdict: verdict,
        toolVersions: toolVersions,
        requirementIDs: requirementIDs,
        assertions: assertions,
        negativeControl: negativeControl,
        constraints: constraints,
        blockedReason: blockedReason
      ),
      artifactHashes: artifactHashes
    )
  }

  private static func makeAssertion(
    name: String = "assertion",
    passed: Bool = true,
    evidenceSHA256: String = String(repeating: "c", count: 64)
  ) -> ProofAssertion {
    ProofAssertion(
      name: name,
      passed: passed,
      evidenceSHA256: evidenceSHA256
    )
  }

  private func makeAssertion(
    name: String = "assertion",
    passed: Bool = true,
    evidenceSHA256: String = String(repeating: "c", count: 64)
  ) -> ProofAssertion {
    Self.makeAssertion(name: name, passed: passed, evidenceSHA256: evidenceSHA256)
  }

  static let allTests = [
    ("testCompleteFixtureDecodesToExactProofTypes", testCompleteFixtureDecodesToExactProofTypes),
    ("testMissingRequiredFieldsCannotDecode", testMissingRequiredFieldsCannotDecode),
    ("testSemanticInvalidityCannotDecode", testSemanticInvalidityCannotDecode),
    (
      "testAcceptedWithConstraintUsesContractSpelling",
      testAcceptedWithConstraintUsesContractSpelling
    ),
    ("testAcceptedRejectsFailedAssertion", testAcceptedRejectsFailedAssertion),
    ("testAcceptedRejectsEmptyAssertions", testAcceptedRejectsEmptyAssertions),
    ("testAcceptedRejectsFailedNegativeControl", testAcceptedRejectsFailedNegativeControl),
    ("testAcceptedWithConstraintRequiresConstraint", testAcceptedWithConstraintRequiresConstraint),
    (
      "testAcceptedWithConstraintRejectsFailedAssertion",
      testAcceptedWithConstraintRejectsFailedAssertion
    ),
    ("testBlockedRequiresReason", testBlockedRequiresReason),
    ("testNonBlockedRejectsBlockedReason", testNonBlockedRejectsBlockedReason),
    ("testFinishedAtCannotPrecedeStartedAt", testFinishedAtCannotPrecedeStartedAt),
    ("testManifestRejectsEveryStructuralContractViolation", testManifestRejectsEveryStructuralContractViolation),
    ("testRejectedRequiresStructuralEvidenceButMayContainFailure", testRejectedRequiresStructuralEvidenceButMayContainFailure),
    (
      "testDecodingRejectsSchemaForbiddenUnknownKeysAtEveryClosedObject",
      testDecodingRejectsSchemaForbiddenUnknownKeysAtEveryClosedObject
    ),
    (
      "testDecodingRejectsUntrimmedBlockedReasonAndAnyNonBlockedReason",
      testDecodingRejectsUntrimmedBlockedReasonAndAnyNonBlockedReason
    ),
    ("testDecodingRejectsLeapSecondThatTheExternalContractRejects", testDecodingRejectsLeapSecondThatTheExternalContractRejects),
    ("testSwiftDateTimeParityTable", testSwiftDateTimeParityTable),
  ]
}
