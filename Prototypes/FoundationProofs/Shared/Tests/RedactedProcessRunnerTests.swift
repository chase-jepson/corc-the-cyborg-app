import Foundation
import XCTest

#if canImport(ProofHarness)
  @testable import ProofHarness
#endif

final class RedactedProcessRunnerTests: XCTestCase {
  func testRejectsEnvironmentNameOutsideAllowlist() throws {
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: ["SAFE_NAME"],
      pathReplacements: [:]
    )
    let request = RedactedProcessRequest(
      executable: "/usr/bin/true",
      arguments: [],
      environment: ["UNDECLARED_NAME": "fixture-value"],
      workingDirectory: nil
    )

    XCTAssertThrowsError(try runner.redactedRecord(for: request)) { error in
      XCTAssertTrue(String(describing: error).contains("environmentNameNotAllowed"))
    }
  }

  func testDisallowedEnvironmentErrorNeverLeaksRawOwnerPath() throws {
    let rawOwnerPath = TestSupport.syntheticHomePath()
    let runner = RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:])
    let request = RedactedProcessRequest(
      executable: "/usr/bin/true",
      arguments: [],
      environment: [rawOwnerPath: "fixture-value"],
      workingDirectory: nil
    )

    XCTAssertThrowsError(try runner.redactedRecord(for: request)) { error in
      XCTAssertFalse(String(describing: error).contains(rawOwnerPath))
    }
  }

  func testUnconfiguredOwnerPathCannotAppearInReturnedRecordOrError() throws {
    let rawOwnerPath = TestSupport.syntheticHomePath()
    let runner = RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:])
    let request = RedactedProcessRequest(
      executable: rawOwnerPath + "/tool",
      arguments: [],
      environment: [:],
      workingDirectory: nil
    )

    XCTAssertThrowsError(try runner.redactedRecord(for: request)) { error in
      XCTAssertEqual(error as? RedactedProcessRunnerError, .protectedOutput)
      XCTAssertFalse(String(describing: error).contains(rawOwnerPath))
    }
  }

  func testConfiguredSyntheticOwnerHomePathBecomesPlaceholderBeforeGuard() throws {
    let rawOwnerPath = TestSupport.syntheticHomePath()
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: [],
      pathReplacements: [rawOwnerPath: "<PROOF_HOME_1>"]
    )
    let request = RedactedProcessRequest(
      executable: "/usr/bin/printf",
      arguments: ["%s", rawOwnerPath + "/artifact.txt"],
      environment: [:],
      workingDirectory: nil
    )

    let result = try runner.run(request)
    XCTAssertEqual(result.standardOutput, "<PROOF_HOME_1>/artifact.txt")
    XCTAssertFalse(result.standardOutput.contains(rawOwnerPath))
  }

  func testRecordContainsNamesButNeverEnvironmentValues() throws {
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: ["SAFE_NAME"],
      pathReplacements: [:]
    )
    let request = RedactedProcessRequest(
      executable: "/usr/bin/true",
      arguments: [],
      environment: ["SAFE_NAME": "fixture-sensitive-value"],
      workingDirectory: nil
    )

    let record = try runner.redactedRecord(for: request)

    XCTAssertEqual(record.environmentNames, ["SAFE_NAME"])
    XCTAssertFalse(String(describing: record).contains("fixture-sensitive-value"))
  }

  func testRejectsProtectedValueMatrixFromEveryReturnedRecordField() throws {
    for fixture in TestSupport.protectedValueMatrix() {
      let requests: [(String, RedactedProcessRunner, RedactedProcessRequest)] = [
        (
          "executable",
          RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:]),
          RedactedProcessRequest(
            executable: fixture.value,
            arguments: [],
            environment: [:],
            workingDirectory: nil
          )
        ),
        (
          "arguments",
          RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:]),
          RedactedProcessRequest(
            executable: "/usr/bin/true",
            arguments: [fixture.value],
            environment: [:],
            workingDirectory: nil
          )
        ),
        (
          "environmentNames",
          RedactedProcessRunner(
            allowedEnvironmentNames: [fixture.value],
            pathReplacements: [:]
          ),
          RedactedProcessRequest(
            executable: "/usr/bin/true",
            arguments: [],
            environment: [fixture.value: "fixture-value"],
            workingDirectory: nil
          )
        ),
        (
          "workingDirectory",
          RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:]),
          RedactedProcessRequest(
            executable: "/usr/bin/true",
            arguments: [],
            environment: [:],
            workingDirectory: fixture.value
          )
        ),
      ]

      for (field, runner, request) in requests {
        XCTAssertThrowsError(
          try runner.redactedRecord(for: request),
          fixture.name + " " + field
        ) { error in
          XCTAssertEqual(
            error as? RedactedProcessRunnerError,
            .protectedOutput,
            fixture.name + " " + field
          )
          XCTAssertFalse(
            String(describing: error).contains(fixture.value),
            fixture.name + " " + field
          )
        }
      }
    }
  }

  func testAcceptsBenignProviderIdentifiersInReturnedRecordsAndChildOutput() throws {
    for fixture in TestSupport.benignProviderIdentifiers() {
      let recordRunner = RedactedProcessRunner(
        allowedEnvironmentNames: [fixture.value],
        pathReplacements: [:]
      )
      let record = try recordRunner.redactedRecord(
        for: RedactedProcessRequest(
          executable: fixture.value,
          arguments: [fixture.value],
          environment: [fixture.value: "fixture-value"],
          workingDirectory: fixture.value
        )
      )

      XCTAssertEqual(record.executable, fixture.value, fixture.name)
      XCTAssertEqual(record.arguments, [fixture.value], fixture.name)
      XCTAssertEqual(record.environmentNames, [fixture.value], fixture.name)
      XCTAssertEqual(record.workingDirectory, fixture.value, fixture.name)

      let outputRunner = RedactedProcessRunner(
        allowedEnvironmentNames: ["SAFE_VALUE"],
        pathReplacements: [:]
      )
      let output = try outputRunner.run(
        RedactedProcessRequest(
          executable: "/usr/bin/printenv",
          arguments: ["SAFE_VALUE"],
          environment: ["SAFE_VALUE": fixture.value],
          workingDirectory: nil
        )
      )

      XCTAssertEqual(output.standardOutput, fixture.value + "\n", fixture.name)
    }

    let branchStatus = TestSupport.benignFoundationBranchStatus()
    let recordCases: [(String, RedactedProcessRunner, RedactedProcessRequest)] = [
      (
        "executable",
        RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:]),
        RedactedProcessRequest(
          executable: branchStatus,
          arguments: [],
          environment: [:],
          workingDirectory: nil
        )
      ),
      (
        "arguments",
        RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:]),
        RedactedProcessRequest(
          executable: "/usr/bin/true",
          arguments: [branchStatus],
          environment: [:],
          workingDirectory: nil
        )
      ),
      (
        "environmentNames",
        RedactedProcessRunner(allowedEnvironmentNames: [branchStatus], pathReplacements: [:]),
        RedactedProcessRequest(
          executable: "/usr/bin/true",
          arguments: [],
          environment: [branchStatus: "fixture-value"],
          workingDirectory: nil
        )
      ),
      (
        "workingDirectory",
        RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:]),
        RedactedProcessRequest(
          executable: "/usr/bin/true",
          arguments: [],
          environment: [:],
          workingDirectory: branchStatus
        )
      ),
    ]

    for (field, runner, request) in recordCases {
      var record: RedactedProcessRecord?
      XCTAssertNoThrow(record = try runner.redactedRecord(for: request), field)
      switch field {
      case "executable":
        XCTAssertEqual(record?.executable, branchStatus, field)
      case "arguments":
        XCTAssertEqual(record?.arguments, [branchStatus], field)
      case "environmentNames":
        XCTAssertEqual(record?.environmentNames, [branchStatus], field)
      case "workingDirectory":
        XCTAssertEqual(record?.workingDirectory, branchStatus, field)
      default:
        XCTFail("unhandled record field: \(field)")
      }
    }

    let outputRunner = RedactedProcessRunner(
      allowedEnvironmentNames: ["SAFE_VALUE"],
      pathReplacements: [:]
    )
    var standardOutput: RedactedProcessResult?
    XCTAssertNoThrow(
      standardOutput = try outputRunner.run(
        RedactedProcessRequest(
          executable: "/usr/bin/printenv",
          arguments: ["SAFE_VALUE"],
          environment: ["SAFE_VALUE": branchStatus],
          workingDirectory: nil
        )
      )
    )
    XCTAssertEqual(standardOutput?.standardOutput, branchStatus + "\n")
    XCTAssertEqual(standardOutput?.standardError, "")

    var standardError: RedactedProcessResult?
    XCTAssertNoThrow(
      standardError = try outputRunner.run(
        RedactedProcessRequest(
          executable: "/bin/sh",
          arguments: ["-c", "printf '%s' \"$SAFE_VALUE\" >&2"],
          environment: ["SAFE_VALUE": branchStatus],
          workingDirectory: nil
        )
      )
    )
    XCTAssertEqual(standardError?.standardOutput, "")
    XCTAssertEqual(standardError?.standardError, branchStatus)
  }

  func testStablePathReplacementUsesLongestPrefixFirst() throws {
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: [],
      pathReplacements: [
        "/proof": "<PROOF_ROOT>",
        "/proof/private": "<PROOF_HOME_1>",
      ]
    )
    let request = RedactedProcessRequest(
      executable: "/proof/private/bin/tool",
      arguments: ["--input", "/proof/private/work/item.json"],
      environment: [:],
      workingDirectory: "/proof/private/work"
    )

    let record = try runner.redactedRecord(for: request)

    XCTAssertEqual(record.executable, "<PROOF_HOME_1>/bin/tool")
    XCTAssertEqual(record.arguments, ["--input", "<PROOF_HOME_1>/work/item.json"])
    XCTAssertEqual(record.workingDirectory, "<PROOF_HOME_1>/work")
  }

  func testRunRedactsPathFromCapturedOutput() throws {
    let privatePrefix = "/proof/private"
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: [],
      pathReplacements: [privatePrefix: "<PROOF_HOME_1>"]
    )
    let request = RedactedProcessRequest(
      executable: "/usr/bin/printf",
      arguments: ["%s", privatePrefix + "/artifact.txt"],
      environment: [:],
      workingDirectory: nil
    )

    let result = try runner.run(request)

    XCTAssertEqual(result.terminationStatus, 0)
    XCTAssertEqual(result.standardOutput, "<PROOF_HOME_1>/artifact.txt")
    XCTAssertEqual(result.standardError, "")
  }

  func testInvalidWorkingDirectoryErrorIsRedacted() throws {
    let privatePrefix = "/proof/private"
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: [],
      pathReplacements: [privatePrefix: "<PROOF_HOME_1>"]
    )
    let request = RedactedProcessRequest(
      executable: "/usr/bin/true",
      arguments: [],
      environment: [:],
      workingDirectory: privatePrefix + "/missing"
    )

    XCTAssertThrowsError(try runner.run(request)) { error in
      XCTAssertEqual(
        error as? RedactedProcessRunnerError,
        .invalidWorkingDirectory("<PROOF_HOME_1>/missing")
      )
      XCTAssertFalse(String(describing: error).contains(privatePrefix))
    }
  }

  func testLaunchErrorDoesNotExposeRawExecutablePath() throws {
    let privatePrefix = "/proof/private"
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: [],
      pathReplacements: [privatePrefix: "<PROOF_HOME_1>"]
    )
    let request = RedactedProcessRequest(
      executable: privatePrefix + "/missing-tool",
      arguments: [],
      environment: [:],
      workingDirectory: nil
    )

    XCTAssertThrowsError(try runner.run(request)) { error in
      XCTAssertEqual(
        error as? RedactedProcessRunnerError,
        .processFailedToLaunch("<PROOF_HOME_1>/missing-tool")
      )
      XCTAssertFalse(String(describing: error).contains(privatePrefix))
    }
  }

  func testRunRejectsTokenPrintedByChild() throws {
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: ["SAFE_VALUE"],
      pathReplacements: [:]
    )
    let request = RedactedProcessRequest(
      executable: "/usr/bin/printenv",
      arguments: ["SAFE_VALUE"],
      environment: ["SAFE_VALUE": TestSupport.syntheticToken()],
      workingDirectory: nil
    )

    XCTAssertThrowsError(try runner.run(request)) { error in
      XCTAssertEqual(error as? RedactedProcessRunnerError, .protectedOutput)
    }
  }

  func testRunRejectsAccountIdentifierPrintedByChild() throws {
    let runner = RedactedProcessRunner(
      allowedEnvironmentNames: ["SAFE_VALUE"],
      pathReplacements: [:]
    )
    let request = RedactedProcessRequest(
      executable: "/usr/bin/printenv",
      arguments: ["SAFE_VALUE"],
      environment: ["SAFE_VALUE": "acct_" + String(repeating: "9", count: 16)],
      workingDirectory: nil
    )

    XCTAssertThrowsError(try runner.run(request)) { error in
      XCTAssertEqual(error as? RedactedProcessRunnerError, .protectedOutput)
    }
  }

  func testRunRejectsUnconfiguredRawOwnerHomePath() throws {
    let runner = RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:])
    let request = RedactedProcessRequest(
      executable: "/usr/bin/printf",
      arguments: ["%s", TestSupport.syntheticHomePath()],
      environment: [:],
      workingDirectory: nil
    )

    XCTAssertThrowsError(try runner.run(request)) { error in
      XCTAssertEqual(error as? RedactedProcessRunnerError, .protectedOutput)
    }
  }

  func testRunRejectsUnconfiguredJSONEscapedOwnerHomePath() throws {
    let escapedPath = TestSupport.syntheticHomePath().replacingOccurrences(of: "/", with: "\\/")
    let runner = RedactedProcessRunner(allowedEnvironmentNames: [], pathReplacements: [:])
    let request = RedactedProcessRequest(
      executable: "/usr/bin/printf",
      arguments: ["%s", escapedPath],
      environment: [:],
      workingDirectory: nil
    )

    XCTAssertThrowsError(try runner.run(request)) { error in
      XCTAssertEqual(error as? RedactedProcessRunnerError, .protectedOutput)
    }
  }

  func testRejectsProtectedValueMatrixFromChildStandardOutputAndError() throws {
    for fixture in TestSupport.protectedValueMatrix() {
      let runner = RedactedProcessRunner(
        allowedEnvironmentNames: ["SAFE_VALUE"],
        pathReplacements: [:]
      )
      let requests = [
        RedactedProcessRequest(
          executable: "/usr/bin/printenv",
          arguments: ["SAFE_VALUE"],
          environment: ["SAFE_VALUE": fixture.value],
          workingDirectory: nil
        ),
        RedactedProcessRequest(
          executable: "/bin/sh",
          arguments: ["-c", "printf '%s' \"$SAFE_VALUE\" >&2"],
          environment: ["SAFE_VALUE": fixture.value],
          workingDirectory: nil
        ),
      ]

      for request in requests {
        XCTAssertThrowsError(try runner.run(request), fixture.name) { error in
          XCTAssertEqual(error as? RedactedProcessRunnerError, .protectedOutput, fixture.name)
          XCTAssertFalse(String(describing: error).contains(fixture.value), fixture.name)
        }
      }
    }
  }

  static let allTests = [
    ("testRejectsEnvironmentNameOutsideAllowlist", testRejectsEnvironmentNameOutsideAllowlist),
    ("testDisallowedEnvironmentErrorNeverLeaksRawOwnerPath", testDisallowedEnvironmentErrorNeverLeaksRawOwnerPath),
    ("testUnconfiguredOwnerPathCannotAppearInReturnedRecordOrError", testUnconfiguredOwnerPathCannotAppearInReturnedRecordOrError),
    ("testConfiguredSyntheticOwnerHomePathBecomesPlaceholderBeforeGuard", testConfiguredSyntheticOwnerHomePathBecomesPlaceholderBeforeGuard),
    (
      "testRecordContainsNamesButNeverEnvironmentValues",
      testRecordContainsNamesButNeverEnvironmentValues
    ),
    (
      "testRejectsProtectedValueMatrixFromEveryReturnedRecordField",
      testRejectsProtectedValueMatrixFromEveryReturnedRecordField
    ),
    (
      "testAcceptsBenignProviderIdentifiersInReturnedRecordsAndChildOutput",
      testAcceptsBenignProviderIdentifiersInReturnedRecordsAndChildOutput
    ),
    (
      "testStablePathReplacementUsesLongestPrefixFirst",
      testStablePathReplacementUsesLongestPrefixFirst
    ),
    ("testRunRedactsPathFromCapturedOutput", testRunRedactsPathFromCapturedOutput),
    ("testInvalidWorkingDirectoryErrorIsRedacted", testInvalidWorkingDirectoryErrorIsRedacted),
    (
      "testLaunchErrorDoesNotExposeRawExecutablePath", testLaunchErrorDoesNotExposeRawExecutablePath
    ),
    ("testRunRejectsTokenPrintedByChild", testRunRejectsTokenPrintedByChild),
    (
      "testRunRejectsAccountIdentifierPrintedByChild",
      testRunRejectsAccountIdentifierPrintedByChild
    ),
    ("testRunRejectsUnconfiguredRawOwnerHomePath", testRunRejectsUnconfiguredRawOwnerHomePath),
    ("testRunRejectsUnconfiguredJSONEscapedOwnerHomePath", testRunRejectsUnconfiguredJSONEscapedOwnerHomePath),
    (
      "testRejectsProtectedValueMatrixFromChildStandardOutputAndError",
      testRejectsProtectedValueMatrixFromChildStandardOutputAndError
    ),
  ]
}
