import Foundation
import XCTest

#if canImport(ProofHarness)
  @testable import ProofHarness
#endif

final class FixtureGuardTests: XCTestCase {
  private let fixtureGuard = FixtureGuard(allowedRepositoryNames: ["fixture-repository"])

  func testAcceptsSyntheticFixtureReport() throws {
    let report = """
      {
        "repository": "fixture-repository",
        "message": "synthetic proof output"
      }
      """

    XCTAssertNoThrow(try fixtureGuard.validate(reportData: Data(report.utf8)))
  }

  func testRejectsAbsoluteHomePath() throws {
    try assertRejected(
      ["path": TestSupport.syntheticHomePath()],
      expected: .absoluteHomePath
    )
  }

  func testRejectsToken() throws {
    for fixture in TestSupport.syntheticTokens() {
      for candidate in [fixture.value, ":" + fixture.value] {
        XCTAssertTrue(
          ProtectedValueDetector.containsToken(in: candidate),
          fixture.name
        )
        try assertRejected(
          ["message": candidate],
          expected: .token
        )
      }
    }
  }

  func testRejectsFineGrainedGitHubToken() throws {
    try assertRejected(
      ["message": "github" + "_pat_" + String(repeating: "A", count: 82)],
      expected: .token
    )
  }

  func testRejectsPrivateKey() throws {
    try assertRejected(
      ["message": TestSupport.syntheticPrivateKeyHeader()],
      expected: .privateKey
    )
  }

  func testRejectsAccountIdentifier() throws {
    try assertRejected(
      ["account" + "ID": "acct_" + String(repeating: "1", count: 16)],
      expected: .accountIdentifier
    )
  }

  func testRejectsGenericAccountAlias() throws {
    try assertRejected(
      ["account": "acct_" + String(repeating: "2", count: 16)],
      expected: .accountIdentifier
    )
  }

  func testRejectsProviderAccountAlias() throws {
    try assertRejected(
      ["providerAccountID": "fixture-value"],
      expected: .accountIdentifier
    )
  }

  func testRejectsAccountIdentifierEmbeddedInText() throws {
    try assertRejected(
      ["message": "synthetic account acct_" + String(repeating: "8", count: 16)],
      expected: .accountIdentifier
    )
  }

  func testRejectsProtectedValueMatrixInGenericMessagesWithoutEchoingValues() throws {
    for fixture in TestSupport.protectedValueMatrix() {
      let data = try JSONSerialization.data(
        withJSONObject: ["message": "prefix " + fixture.value + " suffix"],
        options: [.sortedKeys]
      )

      XCTAssertThrowsError(
        try fixtureGuard.validate(reportData: data),
        fixture.name
      ) { error in
        switch fixture.category {
        case .accountIdentifier:
          XCTAssertEqual(error as? FixtureGuardViolation, .accountIdentifier, fixture.name)
        case .ownerHomeRoot:
          XCTAssertEqual(error as? FixtureGuardViolation, .absoluteHomePath, fixture.name)
        }
        XCTAssertFalse(String(describing: error).contains(fixture.value), fixture.name)
      }
    }
  }

  func testAcceptsBenignProviderIdentifiersInGenericMessages() throws {
    for fixture in TestSupport.benignProviderIdentifiers() {
      let data = try JSONSerialization.data(
        withJSONObject: ["message": "prefix " + fixture.value + " suffix"],
        options: [.sortedKeys]
      )

      XCTAssertNoThrow(try fixtureGuard.validate(reportData: data), fixture.name)
    }

    let branchStatus = TestSupport.benignFoundationBranchStatus()
    let data = try JSONSerialization.data(
      withJSONObject: ["message": branchStatus],
      options: [.sortedKeys]
    )
    XCTAssertNoThrow(try fixtureGuard.validate(reportData: data), branchStatus)
  }

  func testRejectsNonFixtureRepositoryName() throws {
    let rejectedName = ["private", "repository", String(repeating: "x", count: 8)]
      .joined(separator: "-")
    try assertRepositoryRejectedWithoutEcho(
      ["repository": rejectedName],
      rejectedName: rejectedName
    )
  }

  func testRejectsRepositoryURLAlias() throws {
    let value = "https://example.invalid/private/repository"
    try assertRepositoryRejectedWithoutEcho(
      ["repositoryURL": value],
      rejectedName: value
    )
  }

  private func assertRepositoryRejectedWithoutEcho(
    _ object: [String: String],
    rejectedName: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])

    XCTAssertThrowsError(
      try fixtureGuard.validate(reportData: data),
      file: file,
      line: line
    ) { error in
      guard let violation = error as? FixtureGuardViolation else {
        return XCTFail("expected FixtureGuardViolation", file: file, line: line)
      }
      switch violation {
      case .nonFixtureRepositoryName:
        break
      default:
        XCTFail("expected generic repository-name violation", file: file, line: line)
      }
      XCTAssertFalse(
        String(describing: error).contains(rejectedName),
        "repository-name violation echoed rejected bytes",
        file: file,
        line: line
      )
    }
  }

  private func assertRejected(
    _ object: [String: String],
    expected: FixtureGuardViolation,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])

    XCTAssertThrowsError(
      try fixtureGuard.validate(reportData: data),
      file: file,
      line: line
    ) { error in
      XCTAssertEqual(error as? FixtureGuardViolation, expected, file: file, line: line)
    }
  }

  static let allTests = [
    ("testAcceptsSyntheticFixtureReport", testAcceptsSyntheticFixtureReport),
    ("testRejectsAbsoluteHomePath", testRejectsAbsoluteHomePath),
    ("testRejectsToken", testRejectsToken),
    ("testRejectsFineGrainedGitHubToken", testRejectsFineGrainedGitHubToken),
    ("testRejectsPrivateKey", testRejectsPrivateKey),
    ("testRejectsAccountIdentifier", testRejectsAccountIdentifier),
    ("testRejectsGenericAccountAlias", testRejectsGenericAccountAlias),
    ("testRejectsProviderAccountAlias", testRejectsProviderAccountAlias),
    ("testRejectsAccountIdentifierEmbeddedInText", testRejectsAccountIdentifierEmbeddedInText),
    (
      "testRejectsProtectedValueMatrixInGenericMessagesWithoutEchoingValues",
      testRejectsProtectedValueMatrixInGenericMessagesWithoutEchoingValues
    ),
    (
      "testAcceptsBenignProviderIdentifiersInGenericMessages",
      testAcceptsBenignProviderIdentifiersInGenericMessages
    ),
    ("testRejectsNonFixtureRepositoryName", testRejectsNonFixtureRepositoryName),
    ("testRejectsRepositoryURLAlias", testRejectsRepositoryURLAlias),
  ]
}
