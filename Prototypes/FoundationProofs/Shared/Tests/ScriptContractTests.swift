import Foundation
import XCTest

#if canImport(ProofHarness)
  @testable import ProofHarness
#endif

final class ScriptContractTests: XCTestCase {
  func testBootstrapRejectsMissingXcodeGenWithoutInstalling() throws {
    let result = try runScript(
      "bootstrap.sh",
      arguments: ["--check"],
      environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    )

    XCTAssertEqual(result.status, 69)
    XCTAssertTrue(result.standardError.contains("XcodeGen 2.46.0 is required"))
    XCTAssertTrue(result.standardError.contains("No tools were installed"))
  }

  func testBootstrapRejectsUnexpectedXcodeGenVersion() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "9.9.9")
    let result = try runScript(
      "bootstrap.sh",
      arguments: ["--check"],
      environment: ["PATH": toolPath(tools)]
    )

    XCTAssertEqual(result.status, 69)
    XCTAssertTrue(result.standardError.contains("found 9.9.9"))
    XCTAssertTrue(result.standardError.contains("required 2.46.0"))
  }

  func testBootstrapRejectsXcodeBefore26() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0", xcodeVersion: "25.4")
    let result = try runScript(
      "bootstrap.sh",
      arguments: ["--check"],
      environment: ["PATH": toolPath(tools)]
    )

    XCTAssertEqual(result.status, 69)
    XCTAssertTrue(result.standardError.contains("Xcode 26 is required"))
  }

  func testBootstrapRejectsSwiftBefore6() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0", swiftVersion: "5.10")
    let result = try runScript(
      "bootstrap.sh",
      arguments: ["--check"],
      environment: ["PATH": toolPath(tools)]
    )

    XCTAssertEqual(result.status, 69)
    XCTAssertTrue(result.standardError.contains("Swift 6 is required"))
  }

  func testBootstrapRejectsXcodeAfter26() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0", xcodeVersion: "27.0")
    let result = try runScript(
      "bootstrap.sh",
      arguments: ["--check"],
      environment: ["PATH": toolPath(tools)]
    )

    XCTAssertEqual(result.status, 69)
    XCTAssertTrue(result.standardError.contains("Xcode 26 is required"))
  }

  func testBootstrapRejectsSwiftAfter6() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0", swiftVersion: "7.0")
    let result = try runScript(
      "bootstrap.sh",
      arguments: ["--check"],
      environment: ["PATH": toolPath(tools)]
    )

    XCTAssertEqual(result.status, 69)
    XCTAssertTrue(result.standardError.contains("Swift 6 is required"))
  }

  func testGenerationUsesPinnedXcodeGenWithoutInstalling() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
    let proofRoot = try temporaryDirectory()
    try "name: FoundationProofs\n".write(
      to: proofRoot.appendingPathComponent("project.yml"),
      atomically: true,
      encoding: .utf8
    )
    let result = try runScript(
      "generate-project.sh",
      arguments: ["--proofs"],
      environment: [
        "PATH": toolPath(tools),
        "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path,
      ]
    )

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertTrue(result.standardOutput.contains("Generated FoundationProofs.xcodeproj"))
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: proofRoot.appendingPathComponent(
          "FoundationProofs.xcodeproj/project.pbxproj"
        ).path
      )
    )
  }

  func testSensitiveProofRequiresItsOwnConfirmationFlag() throws {
    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: ["messaging"],
      environment: ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
    )

    XCTAssertEqual(result.status, 64)
    XCTAssertTrue(result.standardError.contains("--confirm-messaging-provider-usage"))
    XCTAssertTrue(result.standardError.contains("provider-usage"))
  }

  func testProviderUsageConfirmationStillRequiresPreflight() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
    let proofRoot = try temporaryDirectory()
    try "name: FoundationProofs\n".write(
      to: proofRoot.appendingPathComponent("project.yml"),
      atomically: true,
      encoding: .utf8
    )
    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: ["messaging", "--confirm-messaging-provider-usage"],
      environment: [
        "PATH": toolPath(tools),
        "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path,
      ]
    )

    XCTAssertEqual(result.status, 64)
    XCTAssertTrue(result.standardError.contains("preflight"))
    XCTAssertFalse(result.standardOutput.contains("-scheme MessagingProofTests"))
  }

  func testProviderUsagePreflightBindsValidatedPlanBeforeInvokingScheme() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
    let proofRoot = try temporaryDirectory()
    try "name: FoundationProofs\n".write(
      to: proofRoot.appendingPathComponent("project.yml"),
      atomically: true,
      encoding: .utf8
    )
    let plan = try usagePlan(
      proofName: "messaging",
      accountLabels: ["fixture-account"],
      matrixLabels: ["fixture-matrix"],
      scenarios: ["synthetic scenario"],
      estimatedCostUSD: 0
    )
    let environment = [
      "PATH": toolPath(tools),
      "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path,
    ]
    let preflight = try runScript(
      "run-foundation-proof.sh",
      arguments: ["messaging", "--preflight", plan.path],
      environment: environment
    )

    XCTAssertEqual(preflight.status, 0, preflight.standardError)
    XCTAssertTrue(preflight.standardOutput.contains("Proof: messaging"))
    XCTAssertTrue(preflight.standardOutput.contains("Account labels: fixture-account"))
    XCTAssertTrue(preflight.standardOutput.contains("Matrix labels: fixture-matrix"))
    XCTAssertTrue(preflight.standardOutput.contains("Scenarios: synthetic scenario"))
    let digest = try preflightDigest(from: preflight.standardOutput)

    let execution = try runScript(
      "run-foundation-proof.sh",
      arguments: [
        "messaging", "--usage-plan", plan.path, "--preflight-sha256", digest,
        "--confirm-messaging-provider-usage",
      ],
      environment: environment
    )

    XCTAssertEqual(execution.status, 0, execution.standardError)
    let summary = execution.standardOutput.range(of: "Usage plan SHA-256: " )
    let invocation = execution.standardOutput.range(of: "-scheme MessagingProofTests")
    XCTAssertNotNil(summary)
    XCTAssertNotNil(invocation)
    XCTAssertLessThan(summary!.lowerBound, invocation!.lowerBound)
  }

  func testProviderUsagePreflightRejectsEmptyMatrix() throws {
    let plan = try usagePlan(
      proofName: "messaging",
      accountLabels: ["fixture-account"],
      matrixLabels: [],
      scenarios: ["synthetic scenario"],
      estimatedCostUSD: 0
    )

    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: ["messaging", "--preflight", plan.path],
      environment: ["PATH": standardToolPath()]
    )

    XCTAssertEqual(result.status, 64)
    XCTAssertTrue(result.standardError.contains("matrixLabels"))
  }

  func testProviderUsagePreflightRejectsAbsentMatrix() throws {
    let plan = try usagePlanWithoutMatrix()
    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: ["messaging", "--preflight", plan.path],
      environment: ["PATH": standardToolPath()]
    )

    XCTAssertEqual(result.status, 64)
    XCTAssertTrue(result.standardError.contains("matrixLabels"))
  }

  func testProviderUsagePreflightRejectsMissingCost() throws {
    let plan = try usagePlan(
      proofName: "messaging",
      accountLabels: ["fixture-account"],
      matrixLabels: ["fixture-matrix"],
      scenarios: ["synthetic scenario"],
      estimatedCostUSD: nil
    )

    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: ["messaging", "--preflight", plan.path],
      environment: ["PATH": standardToolPath()]
    )

    XCTAssertEqual(result.status, 64)
    XCTAssertTrue(result.standardError.contains("estimatedCostUSD"))
  }

  func testProviderUsagePreflightRejectsProtectedPlanValue() throws {
    let plan = try usagePlan(
      proofName: "messaging",
      accountLabels: ["acct_" + String(repeating: "1", count: 16)],
      matrixLabels: ["fixture-matrix"],
      scenarios: ["synthetic scenario"],
      estimatedCostUSD: 0
    )

    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: ["messaging", "--preflight", plan.path],
      environment: ["PATH": standardToolPath()]
    )

    XCTAssertEqual(result.status, 64)
    XCTAssertTrue(result.standardError.contains("sanitized"))
  }

  func testProviderUsagePreflightRejectsEveryProtectedLabelClass() throws {
    let cases = [
      "fixture@example.invalid",
      "a0000000-0000-4000-8000-000000000001",
      "00000000-0000-4000-8000-000000000001",
      "acct_" + String(repeating: "2", count: 16),
      "org" + "_" + String(repeating: "3", count: 8),
      TestSupport.syntheticPrivateKeyHeader(),
      TestSupport.syntheticToken(),
      TestSupport.syntheticHomePath(),
      TestSupport.syntheticHomePath().replacingOccurrences(of: "/", with: "\\/"),
      "/" + "home" + "/fixture-owner/project",
      TestSupport.syntheticWindowsHomePath(),
      TestSupport.syntheticWindowsHomePath().replacingOccurrences(of: "\\", with: "\\\\"),
    ]

    for (caseIndex, label) in cases.enumerated() {
      let plan = try usagePlan(
        proofName: "messaging",
        accountLabels: [label],
        matrixLabels: ["fixture-matrix"],
        scenarios: ["synthetic scenario"],
        estimatedCostUSD: 0
      )
      let result = try runScript(
        "run-foundation-proof.sh",
        arguments: ["messaging", "--preflight", plan.path],
        environment: ["PATH": standardToolPath()]
      )
      let row = "protected-label-case-" + String(caseIndex)
      XCTAssertEqual(result.status, 64, row)
      let expectedErrorCategory =
        label == TestSupport.syntheticPrivateKeyHeader() ? "protected-plan" : "sanitized"
      XCTAssertTrue(result.standardError.contains(expectedErrorCategory), row)
    }

    let markerPrefix = ["BE", "GIN"].joined()
    let markerSuffix = ["PRI", "VATE", " KEY"].joined()
    let privateKeyMarkers = ["RSA", "OPENSSH", "EC", "DSA", ""].map { keyKind in
      [markerPrefix, keyKind, markerSuffix].filter { !$0.isEmpty }.joined(separator: " ")
    }
    let labelFields = ["accountLabels", "matrixLabels", "scenarios"]
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
    let proofRoot = try temporaryDirectory()
    let generationLog = proofRoot.appendingPathComponent("xcodegen.log")
    let schemeInvocationLog = proofRoot.appendingPathComponent("xcodebuild.log")
    try "name: FoundationProofs\n".write(
      to: proofRoot.appendingPathComponent("project.yml"), atomically: true, encoding: .utf8
    )
    let environment = [
      "PATH": toolPath(tools),
      "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path,
      "COMMANDOS_TEST_XCODEGEN_LOG": generationLog.path,
      "COMMANDOS_TEST_XCODEBUILD_LOG": schemeInvocationLog.path,
    ]

    for (markerIndex, marker) in privateKeyMarkers.enumerated() {
      for field in labelFields {
        let plan = try usagePlan(
          proofName: "messaging",
          accountLabels: field == "accountLabels" ? [marker] : ["fixture-account"],
          matrixLabels: field == "matrixLabels" ? [marker] : ["fixture-matrix"],
          scenarios: field == "scenarios" ? [marker] : ["synthetic scenario"],
          estimatedCostUSD: 0
        )
        let result = try runScript(
          "run-foundation-proof.sh",
          arguments: [
            "messaging", "--usage-plan", plan.path,
            "--preflight-sha256", try sha256(file: plan),
            "--confirm-messaging-provider-usage",
          ],
          environment: environment
        )
        let row = field + ": marker-family-" + String(markerIndex)

        XCTAssertNotEqual(result.status, 0, row)
        XCTAssertEqual(
          result.standardError.trimmingCharacters(in: .whitespacesAndNewlines),
          "ERROR: usage plan violates protected-plan preflight policy.",
          row
        )
        XCTAssertFalse(result.standardOutput.contains(marker), row)
        XCTAssertFalse(result.standardError.contains(marker), row)
        XCTAssertFalse(FileManager.default.fileExists(atPath: generationLog.path), row)
        XCTAssertFalse(FileManager.default.fileExists(atPath: schemeInvocationLog.path), row)
      }
    }

    let missingPlan = proofRoot.appendingPathComponent(privateKeyMarkers[0] + " usage.json")
    let missingPlanCases = [
      ["messaging", "--preflight", missingPlan.path],
      [
        "messaging", "--usage-plan", missingPlan.path,
        "--preflight-sha256", String(repeating: "0", count: 64),
        "--confirm-messaging-provider-usage",
      ],
    ]
    for (caseIndex, arguments) in missingPlanCases.enumerated() {
      let result = try runScript(
        "run-foundation-proof.sh", arguments: arguments, environment: environment
      )
      let row = "missing-plan-mode-" + String(caseIndex)

      XCTAssertNotEqual(result.status, 0, row)
      XCTAssertEqual(
        result.standardError.trimmingCharacters(in: .whitespacesAndNewlines),
        "ERROR: usage plan could not be read safely.",
        row
      )
      XCTAssertFalse(result.standardOutput.contains(missingPlan.path), row)
      XCTAssertFalse(result.standardError.contains(missingPlan.path), row)
      XCTAssertFalse(result.standardOutput.contains(privateKeyMarkers[0]), row)
      XCTAssertFalse(result.standardError.contains(privateKeyMarkers[0]), row)
      XCTAssertFalse(FileManager.default.fileExists(atPath: generationLog.path), row)
      XCTAssertFalse(FileManager.default.fileExists(atPath: schemeInvocationLog.path), row)
    }

    let readablePlan = try usagePlan(
      proofName: "messaging",
      accountLabels: ["fixture-account"],
      matrixLabels: ["fixture-matrix"],
      scenarios: ["synthetic scenario"],
      estimatedCostUSD: 0
    )
    let markerPlan = readablePlan.deletingLastPathComponent()
      .appendingPathComponent(privateKeyMarkers[1] + " usage.json")
    try FileManager.default.moveItem(at: readablePlan, to: markerPlan)
    let actualJQ = try executable(named: "jq")
    for failureMode in ["validation", "summary"] {
      let failingTools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
      let fakeJQ = failingTools.appendingPathComponent("jq")
      try FileManager.default.removeItem(at: fakeJQ)
      try writeExecutable(
        named: "jq",
        in: failingTools,
        contents: """
          #!/bin/bash
          set -euo pipefail
          if [[ "${COMMANDOS_TEST_JQ_FAILURE_MODE:-}" == "validation" && "${1:-}" == "-e" ]] \
            || [[ "${COMMANDOS_TEST_JQ_FAILURE_MODE:-}" == "summary" && "${1:-}" == "-r" ]]; then
            printf 'jq: could not open %s\n' "${!#}" >&2
            exit 2
          fi
          exec "\(actualJQ.path)" "$@"
          """
      )
      var failureEnvironment = environment
      failureEnvironment["PATH"] = toolPath(failingTools)
      failureEnvironment["COMMANDOS_TEST_JQ_FAILURE_MODE"] = failureMode
      let result = try runScript(
        "run-foundation-proof.sh",
        arguments: [
          "messaging", "--usage-plan", markerPlan.path,
          "--preflight-sha256", try sha256(file: markerPlan),
          "--confirm-messaging-provider-usage",
        ],
        environment: failureEnvironment
      )
      let row = "jq-access-failure-" + failureMode

      XCTAssertNotEqual(result.status, 0, row)
      XCTAssertEqual(
        result.standardError.trimmingCharacters(in: .whitespacesAndNewlines),
        "ERROR: usage plan could not be read safely.",
        row
      )
      XCTAssertFalse(result.standardOutput.contains(markerPlan.path), row)
      XCTAssertFalse(result.standardError.contains(markerPlan.path), row)
      XCTAssertFalse(result.standardOutput.contains(privateKeyMarkers[1]), row)
      XCTAssertFalse(result.standardError.contains(privateKeyMarkers[1]), row)
      XCTAssertFalse(FileManager.default.fileExists(atPath: generationLog.path), row)
      XCTAssertFalse(FileManager.default.fileExists(atPath: schemeInvocationLog.path), row)
    }

    for invocationMode in ["preflight", "execution"] {
      let callerPlan = try usagePlan(
        proofName: "messaging",
        accountLabels: ["fixture-original-account"],
        matrixLabels: ["fixture-original-matrix"],
        scenarios: ["fixture original scenario"],
        estimatedCostUSD: 0
      )
      let approvedDigest = try sha256(file: callerPlan)
      let replacementPlan = try usagePlan(
        proofName: "messaging",
        accountLabels: [privateKeyMarkers[2]],
        matrixLabels: ["fixture-replacement-matrix"],
        scenarios: ["fixture replacement scenario"],
        estimatedCostUSD: 0
      )
      let swapTools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
      let fakeJQ = swapTools.appendingPathComponent("jq")
      try FileManager.default.removeItem(at: fakeJQ)
      let actualJQ = try executable(named: "jq")
      try writeExecutable(
        named: "jq",
        in: swapTools,
        contents: """
          #!/bin/bash
          set -euo pipefail
          set +e
          "\(actualJQ.path)" "$@"
          jq_status=$?
          set -e
          if [[ "${1:-}" == "-e" && ! -e "$COMMANDOS_TEST_USAGE_PLAN_SWAP_STAMP" ]]; then
            /bin/cp -- "$COMMANDOS_TEST_USAGE_PLAN_REPLACEMENT" \
              "$COMMANDOS_TEST_USAGE_PLAN_CALLER"
            printf 'swapped\n' > "$COMMANDOS_TEST_USAGE_PLAN_SWAP_STAMP"
          fi
          exit "$jq_status"
          """
      )
      let swapProofRoot = try temporaryDirectory()
      let swapStamp = swapProofRoot.appendingPathComponent("usage-plan-swapped")
      let swapGenerationLog = swapProofRoot.appendingPathComponent("xcodegen.log")
      let swapExecutionLog = swapProofRoot.appendingPathComponent("xcodebuild.log")
      try "name: FoundationProofs\n".write(
        to: swapProofRoot.appendingPathComponent("project.yml"),
        atomically: true,
        encoding: .utf8
      )
      let swapEnvironment = [
        "PATH": toolPath(swapTools),
        "TMPDIR": swapProofRoot.path,
        "COMMANDOS_FOUNDATION_PROOF_ROOT": swapProofRoot.path,
        "COMMANDOS_TEST_XCODEGEN_LOG": swapGenerationLog.path,
        "COMMANDOS_TEST_XCODEBUILD_LOG": swapExecutionLog.path,
        "COMMANDOS_TEST_USAGE_PLAN_CALLER": callerPlan.path,
        "COMMANDOS_TEST_USAGE_PLAN_REPLACEMENT": replacementPlan.path,
        "COMMANDOS_TEST_USAGE_PLAN_SWAP_STAMP": swapStamp.path,
      ]
      let arguments =
        invocationMode == "preflight"
        ? ["messaging", "--preflight", callerPlan.path]
        : [
          "messaging", "--usage-plan", callerPlan.path,
          "--preflight-sha256", approvedDigest,
          "--confirm-messaging-provider-usage",
        ]
      let result = try runScript(
        "run-foundation-proof.sh", arguments: arguments, environment: swapEnvironment
      )
      let row = "caller-swap-" + invocationMode

      XCTAssertEqual(result.status, 0, row)
      XCTAssertTrue(result.standardOutput.contains("Account labels: fixture-original-account"), row)
      XCTAssertTrue(result.standardOutput.contains("Matrix labels: fixture-original-matrix"), row)
      XCTAssertTrue(result.standardOutput.contains("Scenarios: fixture original scenario"), row)
      XCTAssertTrue(result.standardOutput.contains("Usage plan SHA-256: " + approvedDigest), row)
      XCTAssertFalse(result.standardOutput.contains(privateKeyMarkers[2]), row)
      XCTAssertFalse(result.standardError.contains(privateKeyMarkers[2]), row)
      XCTAssertFalse(result.standardOutput.contains(callerPlan.path), row)
      XCTAssertFalse(result.standardError.contains(callerPlan.path), row)
      XCTAssertFalse(result.standardOutput.contains(replacementPlan.path), row)
      XCTAssertFalse(result.standardError.contains(replacementPlan.path), row)
      XCTAssertFalse(result.standardOutput.contains("commandos-usage-plan."), row)
      XCTAssertFalse(result.standardError.contains("commandos-usage-plan."), row)
      XCTAssertTrue(FileManager.default.fileExists(atPath: swapStamp.path), row)
      let snapshotFiles = try FileManager.default.contentsOfDirectory(atPath: swapProofRoot.path)
        .filter { $0.hasPrefix("commandos-usage-plan.") }
      XCTAssertTrue(snapshotFiles.isEmpty, row)
      XCTAssertEqual(
        FileManager.default.fileExists(atPath: swapGenerationLog.path),
        invocationMode == "execution",
        row
      )
      XCTAssertEqual(
        FileManager.default.fileExists(atPath: swapExecutionLog.path),
        invocationMode == "execution",
        row
      )
    }
  }

  func testProviderUsageExecutionRejectsMissingConfirmationAfterPreflight() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
    let proofRoot = try temporaryDirectory()
    try "name: FoundationProofs\n".write(
      to: proofRoot.appendingPathComponent("project.yml"), atomically: true, encoding: .utf8
    )
    let plan = try usagePlan(
      proofName: "messaging", accountLabels: ["fixture-account"],
      matrixLabels: ["fixture-matrix"], scenarios: ["synthetic scenario"], estimatedCostUSD: 0
    )
    let preflight = try runScript(
      "run-foundation-proof.sh", arguments: ["messaging", "--preflight", plan.path],
      environment: ["PATH": toolPath(tools), "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path]
    )
    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: ["messaging", "--usage-plan", plan.path, "--preflight-sha256", try preflightDigest(from: preflight.standardOutput)],
      environment: ["PATH": toolPath(tools), "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path]
    )

    XCTAssertEqual(result.status, 64)
    XCTAssertTrue(result.standardError.contains("--confirm-messaging-provider-usage"))
    XCTAssertFalse(result.standardOutput.contains("-scheme MessagingProofTests"))
  }

  func testProviderUsageExecutionRejectsPreflightDigestMismatch() throws {
    let plan = try usagePlan(
      proofName: "messaging",
      accountLabels: ["fixture-account"],
      matrixLabels: ["fixture-matrix"],
      scenarios: ["synthetic scenario"],
      estimatedCostUSD: 0
    )

    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: [
        "messaging", "--usage-plan", plan.path,
        "--preflight-sha256", String(repeating: "0", count: 64),
        "--confirm-messaging-provider-usage",
      ],
      environment: ["PATH": standardToolPath()]
    )

    XCTAssertEqual(result.status, 64)
    XCTAssertTrue(result.standardError.contains("preflight SHA-256 does not match"))
  }

  func testEveryProviderUsageProofRejectsRepeatAboveOneBeforeGeneration() throws {
    let cases = [
      (proofName: "messaging", confirmation: "--confirm-messaging-provider-usage"),
      (
        proofName: "restricted-execution",
        confirmation: "--confirm-restricted-provider-usage-and-process-control"
      ),
    ]

    for proofCase in cases {
      let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
      let proofRoot = try temporaryDirectory()
      let generationLog = proofRoot.appendingPathComponent("xcodegen.log")
      let schemeInvocationLog = proofRoot.appendingPathComponent("xcodebuild.log")
      try "name: FoundationProofs\n".write(
        to: proofRoot.appendingPathComponent("project.yml"),
        atomically: true,
        encoding: .utf8
      )
      let plan = try usagePlan(
        proofName: proofCase.proofName,
        accountLabels: ["fixture-account"],
        matrixLabels: ["fixture-matrix"],
        scenarios: ["synthetic scenario"],
        estimatedCostUSD: 0
      )
      let environment = [
        "PATH": toolPath(tools),
        "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path,
        "COMMANDOS_TEST_XCODEGEN_LOG": generationLog.path,
        "COMMANDOS_TEST_XCODEBUILD_LOG": schemeInvocationLog.path,
      ]
      let preflight = try runScript(
        "run-foundation-proof.sh",
        arguments: [proofCase.proofName, "--preflight", plan.path],
        environment: environment
      )

      XCTAssertEqual(preflight.status, 0, proofCase.proofName + ": " + preflight.standardError)
      let digest = try preflightDigest(from: preflight.standardOutput)
      let execution = try runScript(
        "run-foundation-proof.sh",
        arguments: [
          proofCase.proofName, "--usage-plan", plan.path,
          "--preflight-sha256", digest,
          proofCase.confirmation,
          "--repeat", "2",
        ],
        environment: environment
      )

      XCTAssertNotEqual(execution.status, 0, proofCase.proofName)
      XCTAssertTrue(
        execution.standardError.contains(
          "Provider-usage proofs permit only one reviewed execution."
        ),
        proofCase.proofName + ": " + execution.standardError
      )
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: generationLog.path), proofCase.proofName
      )
      XCTAssertFalse(
        FileManager.default.fileExists(atPath: schemeInvocationLog.path), proofCase.proofName
      )
    }
  }

  func testSyntheticProofRepeatTwoInvokesSchemeExactlyTwice() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
    let proofRoot = try temporaryDirectory()
    let generationLog = proofRoot.appendingPathComponent("xcodegen.log")
    let schemeInvocationLog = proofRoot.appendingPathComponent("xcodebuild.log")
    try "name: FoundationProofs\n".write(
      to: proofRoot.appendingPathComponent("project.yml"),
      atomically: true,
      encoding: .utf8
    )

    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: ["harness", "--repeat", "2"],
      environment: [
        "PATH": toolPath(tools),
        "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path,
        "COMMANDOS_TEST_XCODEGEN_LOG": generationLog.path,
        "COMMANDOS_TEST_XCODEBUILD_LOG": schemeInvocationLog.path,
      ]
    )

    XCTAssertEqual(result.status, 0, result.standardError)
    let generationInvocations = try String(contentsOf: generationLog, encoding: .utf8)
      .split(separator: "\n")
    let schemeInvocations = try String(contentsOf: schemeInvocationLog, encoding: .utf8)
      .split(separator: "\n")
    XCTAssertEqual(generationInvocations.count, 1)
    XCTAssertEqual(schemeInvocations.count, 2)
    XCTAssertTrue(schemeInvocations.allSatisfy { $0.contains("-scheme ProofHarnessTests") })
  }

  func testProofRunRegeneratesAnExistingProject() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
    let proofRoot = try temporaryDirectory()
    try "name: FoundationProofs\n".write(
      to: proofRoot.appendingPathComponent("project.yml"),
      atomically: true,
      encoding: .utf8
    )
    let existingProject = proofRoot.appendingPathComponent("FoundationProofs.xcodeproj")
    try FileManager.default.createDirectory(at: existingProject, withIntermediateDirectories: true)
    try "stale\n".write(
      to: existingProject.appendingPathComponent("project.pbxproj"),
      atomically: true,
      encoding: .utf8
    )

    let result = try runScript(
      "run-foundation-proof.sh",
      arguments: ["harness"],
      environment: [
        "PATH": toolPath(tools),
        "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path,
      ]
    )

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertTrue(result.standardOutput.contains("xcodegen generate"))
  }

  func testSanitizerRejectsSyntheticProtectedValues() throws {
    let directory = try temporaryDirectory()
    let report = directory.appendingPathComponent("unsafe.json")
    let object = [
      "path": TestSupport.syntheticHomePath(),
      "message": TestSupport.syntheticToken(),
    ]
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    try data.write(to: report)

    let result = try runScript(
      "sanitize-proof-report.sh",
      arguments: [report.path]
    )

    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.standardError.contains("protected value"))
  }

  func testSanitizerRejectsFineGrainedTokenAndAccountAlias() throws {
    let directory = try temporaryDirectory()
    let report = directory.appendingPathComponent("unsafe-aliases.json")
    let object = [
      "account": "acct_" + String(repeating: "4", count: 16),
      "message": "github" + "_pat_" + String(repeating: "B", count: 82),
    ]
    let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    try data.write(to: report)

    let result = try runScript(
      "sanitize-proof-report.sh",
      arguments: [report.path]
    )

    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.standardError.contains("account identifier"))
    XCTAssertTrue(result.standardError.contains("token"))
  }

  func testSanitizerRejectsNestedProviderAccountAlias() throws {
    let directory = try temporaryDirectory()
    let report = directory.appendingPathComponent("unsafe-nested-account.json")
    let object = ["metadata": ["providerAccountID": "fixture-value"]]
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: report)

    let result = try runScript("sanitize-proof-report.sh", arguments: [report.path])

    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.standardError.contains("account identifier"))
  }

  func testSanitizerFailsClosedWhenInputCannotBeRead() throws {
    let directory = try temporaryDirectory()
    let report = directory.appendingPathComponent("unreadable.json")
    try "{}\n".write(to: report, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: report.path)

    let result = try runScript("sanitize-proof-report.sh", arguments: [report.path])

    XCTAssertNotEqual(result.status, 0)
    XCTAssertTrue(result.standardError.contains("read"))
  }

  func testSanitizerRejectsEscapedSyntheticHomePathByItself() throws {
    let directory = try temporaryDirectory()
    let report = directory.appendingPathComponent("unsafe-path.json")
    let data = try JSONSerialization.data(
      withJSONObject: ["path": TestSupport.syntheticHomePath()],
      options: [.sortedKeys, .withoutEscapingSlashes]
    )
    let escaped = String(decoding: data, as: UTF8.self)
      .replacingOccurrences(of: "/", with: "\\/")
    try escaped.write(to: report, atomically: true, encoding: .utf8)

    let result = try runScript(
      "sanitize-proof-report.sh",
      arguments: [report.path]
    )

    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.standardError.contains("absolute home path"))
  }

  func testSanitizerAcceptsCompleteSyntheticFixture() throws {
    let fixture = TestSupport.repositoryRoot
      .appendingPathComponent("Prototypes/FoundationProofs/Shared/TestFixtures/complete.json")
    let result = try runScript(
      "sanitize-proof-report.sh",
      arguments: [fixture.path]
    )

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertTrue(result.standardOutput.contains("Sanitation passed"))
  }

  func testSanitizerAcceptsFoundationTaskBranchStatus() throws {
    let directory = try temporaryDirectory()
    let report = directory.appendingPathComponent("status.txt")
    try (TestSupport.benignFoundationBranchStatus() + "\n").write(
      to: report,
      atomically: true,
      encoding: .utf8
    )

    let result = try runScript("sanitize-proof-report.sh", arguments: [report.path])

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertTrue(result.standardOutput.contains("Sanitation passed"))
  }

  func testSanitizerRejectsProtectedValueMatrixWithoutEchoingValues() throws {
    for fixture in TestSupport.protectedValueMatrix() {
      let result = try sanitizeReport(containing: fixture.value)

      XCTAssertEqual(result.status, 1, fixture.name)
      XCTAssertTrue(result.standardError.contains("protected value"), fixture.name)
      XCTAssertFalse(result.standardError.contains(fixture.value), fixture.name)
    }
  }

  func testSanitizerRejectsExactOwnerHomeRootsAtEveryDelimiter() throws {
    for root in TestSupport.exactOwnerHomeRoots() {
      for representation in root.representations {
        for delimiter in TestSupport.exactRootDelimiters() {
          let name = representation.name + " " + delimiter.name
          let result = try sanitizeReport(containing: representation.value + delimiter.suffix)

          XCTAssertEqual(result.status, 1, name)
          XCTAssertTrue(result.standardError.contains("absolute home path"), name)
          XCTAssertFalse(result.standardError.contains(representation.value), name)
        }
      }
    }
  }

  func testSanitizerAcceptsBenignProtectedValueAdjacentTextControls() throws {
    for control in TestSupport.benignProtectedValueAdjacentTextControls() {
      let result = try sanitizeReport(containing: control)

      XCTAssertEqual(result.status, 0, control)
      XCTAssertTrue(result.standardOutput.contains("Sanitation passed"), control)
    }
  }

  func testSanitizerAcceptsBenignProviderIdentifiers() throws {
    for fixture in TestSupport.benignProviderIdentifiers() {
      let result = try sanitizeReport(containing: fixture.value)

      XCTAssertEqual(result.status, 0, fixture.name + ": " + result.standardError)
      XCTAssertTrue(result.standardOutput.contains("Sanitation passed"), fixture.name)
    }
  }

  func testSecretScannerRejectsSyntheticScanPath() throws {
    let directory = try temporaryDirectory()
    let report = directory.appendingPathComponent("unsafe.txt")
    try TestSupport.syntheticPrivateKeyHeader().write(
      to: report,
      atomically: true,
      encoding: .utf8
    )

    let result = try runScript(
      "scan-secrets.sh",
      arguments: ["--path", directory.path]
    )

    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.standardError.contains("private key"))
  }

  func testAggregateRunsSchemaGenerationAndHarnessScheme() throws {
    let tools = try makeFakeToolDirectory(xcodeGenVersion: "2.46.0")
    let proofRoot = try temporaryDirectory()
    try "name: FoundationProofs\n".write(
      to: proofRoot.appendingPathComponent("project.yml"),
      atomically: true,
      encoding: .utf8
    )

    let result = try runScript(
      "test-foundations.sh",
      arguments: ["--all"],
      environment: [
        "PATH": toolPath(tools),
        "COMMANDOS_FOUNDATION_PROOF_ROOT": proofRoot.path,
      ]
    )

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertTrue(result.standardOutput.contains("Schema contract passed"))
    XCTAssertTrue(result.standardOutput.contains("-scheme ProofHarnessTests"))
    XCTAssertTrue(result.standardOutput.contains("Sanitation passed"))
    XCTAssertTrue(result.standardOutput.contains("Secret and path scan passed"))
  }

  func testFoundationEvidenceMatchesCurrentHarness() throws {
    let canonicalArtifacts = [
      "Prototypes/FoundationProofs/project.yml",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.pbxproj",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/contents.xcworkspacedata",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/ProofHarnessTests.xcscheme",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/LifecycleProofTests.xcscheme",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/PersistenceProofTests.xcscheme",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/TerminalProofTests.xcscheme",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/MessagingProofTests.xcscheme",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/RestrictedExecutionProofTests.xcscheme",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/xcshareddata/xcschemes/MarkdownProofTests.xcscheme",
      "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
      "Tests/ContractFixtures/FoundationProofManifest.schema.json",
      "Prototypes/FoundationProofs/Shared/TestFixtures/complete.json",
      "Prototypes/FoundationProofs/Shared/TestFixtures/missing-required-fields.json",
    ]
    let canonicalInventory = [
      "FoundationProofs.xcodeproj/project.pbxproj",
      "FoundationProofs.xcodeproj/project.xcworkspace/contents.xcworkspacedata",
      "FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
      "FoundationProofs.xcodeproj/xcshareddata/xcschemes/ProofHarnessTests.xcscheme",
      "FoundationProofs.xcodeproj/xcshareddata/xcschemes/LifecycleProofTests.xcscheme",
      "FoundationProofs.xcodeproj/xcshareddata/xcschemes/PersistenceProofTests.xcscheme",
      "FoundationProofs.xcodeproj/xcshareddata/xcschemes/TerminalProofTests.xcscheme",
      "FoundationProofs.xcodeproj/xcshareddata/xcschemes/MessagingProofTests.xcscheme",
      "FoundationProofs.xcodeproj/xcshareddata/xcschemes/RestrictedExecutionProofTests.xcscheme",
      "FoundationProofs.xcodeproj/xcshareddata/xcschemes/MarkdownProofTests.xcscheme",
    ]
    let evidenceURL = TestSupport.repositoryRoot
      .appendingPathComponent("docs/evidence/foundations/README.md")
    let evidence = try String(contentsOf: evidenceURL, encoding: .utf8)
    let normalizedEvidence = evidence
      .split(whereSeparator: { $0.isWhitespace })
      .joined(separator: " ")

    try validateEvidenceDocumentShape(evidence)

    XCTAssertTrue(
      normalizedEvidence.contains(
        "The focused evidence-contract invocation and the full 104-test harness run both "
          + "completed with `TEST SUCCEEDED` on the merged Task 1 revision."
      )
    )

    let retainedRows = try evidenceTableRows(
      in: evidence,
      header: "| Retained artifact | SHA-256 |"
    )
    XCTAssertEqual(retainedRows.count, canonicalArtifacts.count)
    XCTAssertEqual(Set(retainedRows.map(\.path)), Set(canonicalArtifacts))
    XCTAssertEqual(Set(retainedRows.map(\.path)).count, retainedRows.count)
    for row in retainedRows {
      XCTAssertEqual(row.hash, try sha256(atRepositoryPath: row.path), row.path)
    }

    let inventoryRows = try evidenceTableRows(
      in: evidence,
      header: "| Generated inventory file | SHA-256 |"
    )
    let generatedProject = TestSupport.repositoryRoot
      .appendingPathComponent("Prototypes/FoundationProofs/FoundationProofs.xcodeproj")
    let currentInventoryPaths = try regularFilePaths(relativeTo: generatedProject).map {
      "FoundationProofs.xcodeproj/" + $0
    }
    XCTAssertEqual(currentInventoryPaths, canonicalInventory.sorted())
    XCTAssertEqual(inventoryRows.count, canonicalInventory.count)
    XCTAssertEqual(Set(inventoryRows.map(\.path)), Set(canonicalInventory))
    XCTAssertEqual(Set(inventoryRows.map(\.path)).count, inventoryRows.count)
    for row in inventoryRows {
      let repositoryPath = "Prototypes/FoundationProofs/" + row.path
      XCTAssertEqual(row.hash, try sha256(atRepositoryPath: repositoryPath), row.path)
    }

    let serializedInventory = try canonicalInventory.sorted().map { path in
      try sha256(atRepositoryPath: "Prototypes/FoundationProofs/" + path)
        + "  " + path + "\n"
    }.joined()
    let currentInventoryDigest = try sha256(data: Data(serializedInventory.utf8))
    let recordedInventoryDigest = try recordedDigest(
      in: evidence,
      label: "Generated project inventory SHA-256"
    )
    XCTAssertEqual(recordedInventoryDigest, currentInventoryDigest)
    try assertEvidenceAmbiguityMutationsAreRejected(evidence)
  }

  private func assertEvidenceAmbiguityMutationsAreRejected(_ evidence: String) throws {
    let digestLine = String(
      try XCTUnwrap(
        evidence.split(separator: "\n").first {
          $0.hasPrefix("Generated project inventory SHA-256: `")
        }
      )
    )
    let mutations = [
      (
        "duplicate retained table",
        evidence + "\n| Retained artifact | SHA-256 |\n|---|---|\n"
          + "| `extra` | `" + String(repeating: "0", count: 64) + "` |\n"
      ),
      (
        "duplicate inventory table",
        evidence + "\n| Generated inventory file | SHA-256 |\n|---|---|\n"
          + "| `extra` | `" + String(repeating: "0", count: 64) + "` |\n"
      ),
      ("duplicate inventory digest", evidence + "\n" + digestLine + "\n"),
    ]

    for (name, mutation) in mutations {
      XCTAssertThrowsError(try validateEvidenceDocumentShape(mutation), name)
    }

    let roleMutations = [
      evidence + "\nTask 9 per-manifest validation uses "
        + "`./Scripts/test-foundations.sh --schema-contract`.\n",
      evidence + "\n`./Scripts/test-foundations.sh --validate-manifest FILE` "
        + "is only the bundled fixture/self-test.\n",
    ]

    for mutation in roleMutations {
      XCTAssertThrowsError(try validateEvidenceDocumentShape(mutation))
    }

    let validTableStart = "| Retained artifact | SHA-256 |\n|---|---|"
    let malformedTableStart = "| Retained artifact | SHA-256 |\n|--|--|"
    let range = try XCTUnwrap(evidence.range(of: validTableStart))
    let malformedSeparator = evidence.replacingCharacters(in: range, with: malformedTableStart)

    XCTAssertThrowsError(try validateEvidenceDocumentShape(malformedSeparator))
    XCTAssertThrowsError(
      try evidenceTableRows(
        in: "| Retained artifact | SHA-256 |",
        header: "| Retained artifact | SHA-256 |"
      )
    )
  }

  func testSharedManifestMutationCorpusHasSwiftExternalParity() throws {
    for maxLengthLiteral in ["15.0000000000000000001", "9007199254740990.5"] {
      try assertSchemaRejectsMaxLengthLiteral(maxLengthLiteral)
    }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let baselineData = try ManifestMutationCorpus.data(for: .accepted)
    let baseline = try decoder.decode(FoundationProofManifest.self, from: baselineData)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    let encoded = try encoder.encode(baseline)
    let encodedObject = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
    let encodedResult = encodedObject["result"] as! [String: Any]
    XCTAssertEqual(encodedResult["revision"] as? String, "1", "revision wire encoding")
    XCTAssertTrue(try externalManifestAccepts(encoded), "external acceptance of encoded manifest")
    let roundTrip = try decoder.decode(FoundationProofManifest.self, from: encoded)
    XCTAssertEqual(roundTrip.result.revision, baseline.result.revision, "revision round trip")

    for invalidRevision in [0, -1, 1_000_000_000_000_000] {
      XCTAssertThrowsError(
        try FoundationProofResult(
          proofID: baseline.result.proofID,
          revision: invalidRevision,
          sourceRevision: baseline.result.sourceRevision,
          startedAt: baseline.result.startedAt,
          finishedAt: baseline.result.finishedAt,
          verdict: baseline.result.verdict,
          toolVersions: baseline.result.toolVersions,
          requirementIDs: baseline.result.requirementIDs,
          assertions: baseline.result.assertions,
          negativeControl: baseline.result.negativeControl,
          constraints: baseline.result.constraints,
          blockedReason: baseline.result.blockedReason
        ),
        "public initializer revision range \(invalidRevision)"
      )
      let invalidResult = FoundationProofResult(
        uncheckedProofID: baseline.result.proofID,
        revision: invalidRevision,
        sourceRevision: baseline.result.sourceRevision,
        startedAt: baseline.result.startedAt,
        finishedAt: baseline.result.finishedAt,
        verdict: baseline.result.verdict,
        toolVersions: baseline.result.toolVersions,
        requirementIDs: baseline.result.requirementIDs,
        assertions: baseline.result.assertions,
        negativeControl: baseline.result.negativeControl,
        constraints: baseline.result.constraints,
        blockedReason: baseline.result.blockedReason
      )
      let invalidManifest = FoundationProofManifest(
        uncheckedResult: invalidResult,
        artifactHashes: baseline.artifactHashes
      )
      XCTAssertThrowsError(
        try invalidManifest.validate(),
        "semantic revision range \(invalidRevision)"
      )
      XCTAssertThrowsError(
        try encoder.encode(invalidManifest),
        "encoder revision range \(invalidRevision)"
      )
    }

    for baseline in ManifestBaseline.allCases {
      let data = try ManifestMutationCorpus.data(for: baseline)
      XCTAssertTrue(
        swiftManifestAccepts(data),
        "Swift rejected valid \(baseline.rawValue) baseline"
      )
      XCTAssertTrue(
        try externalManifestAccepts(data),
        "external contract rejected valid \(baseline.rawValue) baseline"
      )
    }

    for testCase in ManifestMutationCorpus.cases() {
      let data = try ManifestMutationCorpus.data(for: testCase)
      let swiftAccepted = swiftManifestAccepts(data)
      let externalAccepted = try externalManifestAccepts(data)

      XCTAssertEqual(
        swiftAccepted, testCase.expectedAccepted,
        "Swift outcome for \(testCase.name)"
      )
      XCTAssertEqual(
        externalAccepted, testCase.expectedAccepted,
        "external outcome for \(testCase.name)"
      )
      XCTAssertEqual(swiftAccepted, externalAccepted, "cross-path parity for \(testCase.name)")
    }
  }

  func testExternalManifestRejectsNonSingleJSONInputLikeSwift() throws {
    let manifest = try ManifestMutationCorpus.data(for: .accepted)
    var multipleValues = manifest
    multipleValues.append(contentsOf: Data("\nnull\n".utf8))
    var trailingData = manifest
    trailingData.append(contentsOf: Data("\ntrailing-data\n".utf8))

    for (name, data) in [
      ("multiple JSON values", multipleValues),
      ("trailing non-whitespace data", trailingData),
    ] {
      XCTAssertFalse(swiftManifestAccepts(data), "Swift accepted \(name)")
      XCTAssertFalse(try externalManifestAccepts(data), "external contract accepted \(name)")
    }
  }

  func testSchemaRejectsWrongType() throws {
    try assertSchemaRejectsMutation { manifest in
      var result = manifest["result"] as! [String: Any]
      result["verdict"] = 7
      manifest["result"] = result
    }
  }

  func testSchemaRejectsUnknownEnumCase() throws {
    try assertSchemaRejectsMutation { manifest in
      var result = manifest["result"] as! [String: Any]
      result["verdict"] = "inconclusive"
      manifest["result"] = result
    }
  }

  func testSchemaRejectsMalformedArtifactHash() throws {
    try assertSchemaRejectsMutation { manifest in
      manifest["artifactHashes"] = ["artifact.txt": "c"]
    }
  }

  func testSchemaRejectsMalformedAssertionThroughReference() throws {
    try assertSchemaRejectsMutation { manifest in
      var result = manifest["result"] as! [String: Any]
      var assertions = result["assertions"] as! [[String: Any]]
      assertions[0]["evidenceSHA256"] = "not-a-hash"
      result["assertions"] = assertions
      manifest["result"] = result
    }
  }

  func testSchemaRejectsMalformedDateTime() throws {
    try assertSchemaRejectsMutation { manifest in
      var result = manifest["result"] as! [String: Any]
      result["finishedAt"] = "not-a-date"
      manifest["result"] = result
    }
  }

  func testSchemaRejectsImpossibleDateTime() throws {
    try assertSchemaRejectsMutation { manifest in
      var result = manifest["result"] as! [String: Any]
      result["finishedAt"] = "2026-99-99T25:61:61Z"
      manifest["result"] = result
    }
  }

  func testSchemaRejectsDanglingReference() throws {
    try assertSchemaRejectsSchemaMutation { schema in
      schema["$defs"] = [:]
    }
  }

  func testSchemaRejectsAdditionalProperty() throws {
    try assertSchemaRejectsMutation { manifest in
      manifest["unexpected"] = true
    }
  }

  func testSchemaRejectsEmptyRequiredArray() throws {
    try assertSchemaRejectsMutation { manifest in
      var result = manifest["result"] as! [String: Any]
      result["assertions"] = []
      manifest["result"] = result
    }
  }

  func testSchemaRejectsEachRequiredFieldOneAtATime() throws {
    try assertSchemaRejectsMutation { $0.removeValue(forKey: "result") }
    try assertSchemaRejectsMutation { $0.removeValue(forKey: "artifactHashes") }

    for field in [
      "proofID", "revision", "sourceRevision", "startedAt", "finishedAt", "verdict",
      "toolVersions", "requirementIDs", "assertions", "negativeControl", "constraints",
    ] {
      try assertSchemaRejectsMutation({ manifest in
        var result = manifest["result"] as! [String: Any]
        result.removeValue(forKey: field)
        manifest["result"] = result
      }, message: "schema accepted missing \(field)")
    }

    for field in ["name", "passed", "evidenceSHA256"] {
      try assertSchemaRejectsMutation { manifest in
        var result = manifest["result"] as! [String: Any]
        var assertions = result["assertions"] as! [[String: Any]]
        assertions[0].removeValue(forKey: field)
        result["assertions"] = assertions
        manifest["result"] = result
      }
      try assertSchemaRejectsMutation { manifest in
        var result = manifest["result"] as! [String: Any]
        var negativeControl = result["negativeControl"] as! [String: Any]
        negativeControl.removeValue(forKey: field)
        result["negativeControl"] = negativeControl
        manifest["result"] = result
      }
    }
  }

  func testSchemaRejectsSemanticManifestMutations() throws {
    try assertSchemaAcceptsMutation { manifest in
      var result = manifest["result"] as! [String: Any]
      result["verdict"] = "rejected"
      var assertions = result["assertions"] as! [[String: Any]]
      assertions[0]["passed"] = false
      result["assertions"] = assertions
      var negativeControl = result["negativeControl"] as! [String: Any]
      negativeControl["passed"] = false
      result["negativeControl"] = negativeControl
      manifest["result"] = result
    }

    for mutation in [
      { (manifest: inout [String: Any]) in
        var result = manifest["result"] as! [String: Any]
        result["proofID"] = " "
        manifest["result"] = result
      },
      { (manifest: inout [String: Any]) in
        var result = manifest["result"] as! [String: Any]
        result["finishedAt"] = "2025-12-31T23:59:59Z"
        manifest["result"] = result
      },
      { (manifest: inout [String: Any]) in
        var result = manifest["result"] as! [String: Any]
        result["requirementIDs"] = ["PB-1", "PB-1"]
        manifest["result"] = result
      },
      { (manifest: inout [String: Any]) in
        var result = manifest["result"] as! [String: Any]
        var assertions = result["assertions"] as! [[String: Any]]
        assertions[0]["passed"] = false
        result["assertions"] = assertions
        manifest["result"] = result
      },
      { (manifest: inout [String: Any]) in
        var result = manifest["result"] as! [String: Any]
        result["verdict"] = "accepted-with-constraint"
        result["constraints"] = []
        manifest["result"] = result
      },
      { (manifest: inout [String: Any]) in
        var result = manifest["result"] as! [String: Any]
        result["verdict"] = "blocked"
        result.removeValue(forKey: "blockedReason")
        manifest["result"] = result
      },
      { (manifest: inout [String: Any]) in
        var result = manifest["result"] as! [String: Any]
        result["blockedReason"] = "only blocked proofs may use this"
        manifest["result"] = result
      },
    ] {
      try assertSchemaRejectsMutation(mutation)
    }
  }

  func testExternalContractRejectsUnknownKeysAndLeapSecondLikeSwift() throws {
    try assertSchemaRejectsMutation { $0["unexpected"] = true }
    try assertSchemaRejectsMutation { manifest in
      var result = manifest["result"] as! [String: Any]
      result["finishedAt"] = "2026-01-01T00:00:60Z"
      manifest["result"] = result
    }
  }

  func testExternalDateTimeParityTable() throws {
    let cases: [(String, Bool)] = [
      ("2024-02-29T23:59:59+23:59", true),
      ("0000-01-01T00:00:00Z", false),
      ("2026-01-01T00:00:60Z", false),
      ("2026-02-30T00:00:00Z", false),
      ("2026-02-29T00:00:00Z", false),
      ("2026-01-01T24:00:00Z", false),
      ("2026-01-01T00:60:00Z", false),
      ("2026-01-01T00:00:00+24:00", false),
      ("2026-01-01T00:00:00+00:60", false),
    ]

    for (dateTime, accepted) in cases {
      if accepted {
        try assertSchemaAcceptsMutation { manifest in
          var result = manifest["result"] as! [String: Any]
          result["startedAt"] = dateTime
          result["finishedAt"] = dateTime
          manifest["result"] = result
        }
      } else {
        try assertSchemaRejectsMutation { manifest in
          var result = manifest["result"] as! [String: Any]
          result["startedAt"] = dateTime
          result["finishedAt"] = dateTime
          manifest["result"] = result
        }
      }
    }

    for orderingCase in ManifestMutationCorpus.timestampOrderingCases() {
      let data = try ManifestMutationCorpus.data(for: orderingCase)
      XCTAssertEqual(
        try externalManifestAccepts(data),
        orderingCase.expectedAccepted,
        orderingCase.name
      )
    }
  }

  func testFoundationConfigIncludesOptionalLocalConfig() throws {
    let config = TestSupport.repositoryRoot
      .appendingPathComponent("Prototypes/FoundationProofs/Config/Foundation.xcconfig")
    let contents = try String(contentsOf: config, encoding: .utf8)

    XCTAssertTrue(contents.contains("#include? \"Local.xcconfig\""))
  }

  func testHistoryScanRunsFromLinkedWorktree() throws {
    let result = try runScript(
      "scan-secrets.sh",
      arguments: ["--working-tree", "--history-if-present"]
    )

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertTrue(result.standardOutput.contains("Git history scanned"))
  }

  func testHistoryScanRejectsRemovedCamelCaseAccountAlias() throws {
    let accountKey = "provider" + "AccountID"
    let result = try scanRemovedHistoryObject([
      "message": "synthetic",
      accountKey: "00000000-0000-4000-8000-000000000001",
    ])

    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.standardError.contains("account identifier"))
  }

  func testHistoryScanRejectsRemovedCamelCaseRepositoryAlias() throws {
    let repositoryKey = "repo" + "ID"
    let result = try scanRemovedHistoryObject([
      "message": "synthetic",
      repositoryKey: "00000000-0000-4000-8000-000000000002",
    ])

    XCTAssertEqual(result.status, 1)
    XCTAssertTrue(result.standardError.contains("repository name"))
  }

  func testHistoryScanRejectsProtectedValueMatrixFromRemovedHistory() throws {
    for fixture in TestSupport.protectedValueMatrix() {
      let result = try scanRemovedHistory(contents: fixture.value)

      XCTAssertEqual(result.status, 1, fixture.name)
      XCTAssertTrue(result.standardError.contains("Git history"), fixture.name)
      XCTAssertFalse(result.standardError.contains(fixture.value), fixture.name)
    }
  }

  func testHistoryScanRejectsExactOwnerHomeRootsAtEveryDelimiter() throws {
    for root in TestSupport.exactOwnerHomeRoots() {
      for representation in root.representations {
        for delimiter in TestSupport.exactRootDelimiters() {
          let name = representation.name + " " + delimiter.name
          let result = try scanRemovedHistory(
            contents: representation.value + delimiter.suffix
          )

          XCTAssertEqual(result.status, 1, name)
          XCTAssertTrue(result.standardError.contains("Git history"), name)
          XCTAssertFalse(result.standardError.contains(representation.value), name)
        }
      }
    }
  }

  func testHistoryScanAcceptsBenignProtectedValueAdjacentTextControls() throws {
    let contents = TestSupport.benignProtectedValueAdjacentTextControls().joined(separator: "\n")
    let result = try scanRemovedHistory(contents: contents)

    XCTAssertEqual(result.status, 0, result.standardError)
    XCTAssertTrue(result.standardOutput.contains("Git history scanned"))
  }

  func testHistoryScanAcceptsBenignProviderIdentifiers() throws {
    for fixture in TestSupport.benignProviderIdentifiers() {
      let result = try scanRemovedHistory(contents: fixture.value)

      XCTAssertEqual(result.status, 0, fixture.name + ": " + result.standardError)
      XCTAssertTrue(result.standardOutput.contains("Git history scanned"), fixture.name)
    }
  }

  private func scanRemovedHistoryObject(_ object: [String: String]) throws -> ScriptResult {
    let data = try JSONSerialization.data(
      withJSONObject: object,
      options: [.sortedKeys]
    )
    return try scanRemovedHistory(data: data, fileName: "unsafe.json")
  }

  private func evidenceTableRows(
    in evidence: String,
    header: String
  ) throws -> [(path: String, hash: String)] {
    let lines = evidence.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let headerIndexes = lines.indices.filter { lines[$0] == header }
    guard headerIndexes.count == 1, let headerIndex = headerIndexes.first else {
      throw CocoaError(.formatting)
    }
    let separatorIndex = lines.index(after: headerIndex)
    guard separatorIndex < lines.endIndex, lines[separatorIndex] == "|---|---|" else {
      throw CocoaError(.formatting)
    }

    var rows: [(path: String, hash: String)] = []
    var index = lines.index(after: separatorIndex)
    while index < lines.endIndex, lines[index].hasPrefix("|") {
      let columns = lines[index]
        .split(separator: "|", omittingEmptySubsequences: false)
        .dropFirst()
        .dropLast()
        .map { $0.trimmingCharacters(in: .whitespaces) }
      guard columns.count == 2 else {
        throw CocoaError(.formatting)
      }
      let path = columns[0].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
      let hash = columns[1].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
      guard hash.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
        throw CocoaError(.formatting)
      }
      rows.append((path: path, hash: hash))
      index = lines.index(after: index)
    }
    return rows
  }

  private func validateEvidenceDocumentShape(_ evidence: String) throws {
    _ = try evidenceTableRows(in: evidence, header: "| Retained artifact | SHA-256 |")
    _ = try evidenceTableRows(in: evidence, header: "| Generated inventory file | SHA-256 |")
    _ = try recordedDigest(in: evidence, label: "Generated project inventory SHA-256")
    let normalizedEvidence = evidence
      .split(whereSeparator: { $0.isWhitespace })
      .joined(separator: " ")

    let perManifestCommands = try capturedCommands(
      in: normalizedEvidence,
      pattern: #"Task 9 per-manifest validation uses `([^`]+)`\."#
    )
    let bundledSelfTestCommands = try capturedCommands(
      in: normalizedEvidence,
      pattern: #"`([^`]+)` is only the bundled fixture/self-test\."#
    )
    guard
      perManifestCommands == ["./Scripts/test-foundations.sh --validate-manifest FILE"],
      bundledSelfTestCommands == ["./Scripts/test-foundations.sh --schema-contract"]
    else {
      throw CocoaError(.formatting)
    }
  }

  private func capturedCommands(in text: String, pattern: String) throws -> [String] {
    let expression = try NSRegularExpression(pattern: pattern)
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return try expression.matches(in: text, range: range).map { match in
      guard let commandRange = Range(match.range(at: 1), in: text) else {
        throw CocoaError(.formatting)
      }
      return String(text[commandRange])
    }
  }

  private func recordedDigest(in evidence: String, label: String) throws -> String {
    let prefix = label + ": `"
    let labeledLines = evidence.split(separator: "\n").map(String.init).filter {
      $0.hasPrefix(label + ":")
    }
    guard labeledLines.count == 1, let line = labeledLines.first,
      line.hasPrefix(prefix), line.hasSuffix("`.")
    else {
      throw CocoaError(.formatting)
    }
    let digest = String(line.dropFirst(prefix.count).dropLast(2))
    guard digest.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
      throw CocoaError(.formatting)
    }
    return digest
  }

  private func regularFilePaths(relativeTo directory: URL) throws -> [String] {
    let keys: [URLResourceKey] = [.isRegularFileKey]
    let enumerator = try XCTUnwrap(
      FileManager.default.enumerator(
        at: directory,
        includingPropertiesForKeys: keys,
        options: []
      )
    )
    let prefix = directory.path + "/"
    var paths: [String] = []
    for case let fileURL as URL in enumerator {
      if try fileURL.resourceValues(forKeys: Set(keys)).isRegularFile == true {
        XCTAssertTrue(fileURL.path.hasPrefix(prefix))
        paths.append(String(fileURL.path.dropFirst(prefix.count)))
      }
    }
    return paths.sorted()
  }

  private func sha256(atRepositoryPath path: String) throws -> String {
    try sha256(
      file: TestSupport.repositoryRoot.appendingPathComponent(path)
    )
  }

  private func sha256(data: Data) throws -> String {
    let directory = try temporaryDirectory()
    let file = directory.appendingPathComponent("sha256-input")
    try data.write(to: file)
    return try sha256(file: file)
  }

  private func sha256(file: URL) throws -> String {
    let process = Process()
    let output = Pipe()
    let error = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
    process.arguments = ["-a", "256", file.path]
    process.standardOutput = output
    process.standardError = error
    try process.run()
    process.waitUntilExit()
    let standardError =
      String(
        data: error.fileHandleForReading.readDataToEndOfFile(),
        encoding: .utf8
      ) ?? ""
    XCTAssertEqual(process.terminationStatus, 0, standardError)
    guard process.terminationStatus == 0,
      let digest = String(
        data: output.fileHandleForReading.readDataToEndOfFile(),
        encoding: .utf8
      )?.split(separator: " ").first.map(String.init)
    else {
      throw CocoaError(.fileReadUnknown)
    }
    return digest
  }

  private func scanRemovedHistory(contents: String) throws -> ScriptResult {
    try scanRemovedHistory(data: Data(contents.utf8), fileName: "unsafe.txt")
  }

  private func scanRemovedHistory(data: Data, fileName: String) throws -> ScriptResult {
    let repository = try temporaryDirectory()
    try runCommand("/usr/bin/git", arguments: ["init", repository.path])
    let unsafe = repository.appendingPathComponent(fileName)
    try data.write(to: unsafe)
    try runCommand(
      "/usr/bin/git",
      arguments: [
        "-C", repository.path, "-c", "user.name=Fixture", "-c",
        "user.email=fixture@example.invalid", "add", fileName,
      ]
    )
    try runCommand(
      "/usr/bin/git",
      arguments: [
        "-C", repository.path, "-c", "user.name=Fixture", "-c",
        "user.email=fixture@example.invalid", "commit", "-m", "fixture unsafe history",
      ]
    )
    try FileManager.default.removeItem(at: unsafe)
    try runCommand(
      "/usr/bin/git",
      arguments: [
        "-C", repository.path, "-c", "user.name=Fixture", "-c",
        "user.email=fixture@example.invalid", "add", "-u",
      ]
    )
    try runCommand(
      "/usr/bin/git",
      arguments: [
        "-C", repository.path, "-c", "user.name=Fixture", "-c",
        "user.email=fixture@example.invalid", "commit", "-m", "fixture cleanup",
      ]
    )

    let result = try runScript(
      "scan-secrets.sh",
      arguments: ["--working-tree", "--history-if-present"],
      environment: [
        "PATH": standardToolPath(),
        "COMMANDOS_SECRET_SCAN_REPO_ROOT": repository.path,
      ]
    )

    return result
  }

  private func sanitizeReport(containing contents: String) throws -> ScriptResult {
    let directory = try temporaryDirectory()
    let report = directory.appendingPathComponent("synthetic-report.txt")
    try contents.write(to: report, atomically: true, encoding: .utf8)
    return try runScript("sanitize-proof-report.sh", arguments: [report.path])
  }

  private func usagePlan(
    proofName: String,
    accountLabels: [String],
    matrixLabels: [String],
    scenarios: [String],
    estimatedCostUSD: Double?
  ) throws -> URL {
    let directory = try temporaryDirectory()
    let plan = directory.appendingPathComponent("synthetic-usage-plan.json")
    var object: [String: Any] = [
      "proofName": proofName,
      "accountLabels": accountLabels,
      "matrixLabels": matrixLabels,
      "scenarios": scenarios,
    ]
    if let estimatedCostUSD {
      object["estimatedCostUSD"] = estimatedCostUSD
    }
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: plan)
    return plan
  }

  private func usagePlanWithoutMatrix() throws -> URL {
    let directory = try temporaryDirectory()
    let plan = directory.appendingPathComponent("synthetic-usage-plan.json")
    let object: [String: Any] = [
      "proofName": "messaging",
      "accountLabels": ["fixture-account"],
      "scenarios": ["synthetic scenario"],
      "estimatedCostUSD": 0,
    ]
    try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: plan)
    return plan
  }

  private func preflightDigest(from output: String) throws -> String {
    guard let line = output.split(separator: "\n").first(where: {
      $0.hasPrefix("Usage plan SHA-256: ")
    }) else {
      throw NSError(domain: "ScriptContractTests", code: 1)
    }
    return String(line.dropFirst("Usage plan SHA-256: ".count))
  }

  private func runScript(
    _ name: String,
    arguments: [String],
    environment: [String: String]? = nil
  ) throws -> ScriptResult {
    let script = TestSupport.repositoryRoot.appendingPathComponent("Scripts/" + name)
    let process = Process()
    let output = Pipe()
    let errorOutput = Pipe()

    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [script.path] + arguments
    process.currentDirectoryURL = TestSupport.repositoryRoot
    process.standardOutput = output
    process.standardError = errorOutput
    if let environment {
      process.environment = environment
    }

    try process.run()
    process.waitUntilExit()

    return ScriptResult(
      status: process.terminationStatus,
      standardOutput: String(
        data: output.fileHandleForReading.readDataToEndOfFile(),
        encoding: .utf8
      ) ?? "",
      standardError: String(
        data: errorOutput.fileHandleForReading.readDataToEndOfFile(),
        encoding: .utf8
      ) ?? ""
    )
  }

  private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("commandos-task-one-" + UUID().uuidString)
    try FileManager.default.createDirectory(
      at: directory,
      withIntermediateDirectories: true
    )
    addTeardownBlock {
      try? FileManager.default.removeItem(at: directory)
    }
    return directory
  }

  private func runCommand(_ executable: String, arguments: [String]) throws {
    let process = Process()
    let output = Pipe()
    let error = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = error
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      let message =
        String(
          data: error.fileHandleForReading.readDataToEndOfFile(),
          encoding: .utf8
        ) ?? ""
      throw NSError(
        domain: "ScriptContractTests",
        code: Int(process.terminationStatus),
        userInfo: [NSLocalizedDescriptionKey: message]
      )
    }
  }

  private func assertSchemaRejectsMutation(
    _ mutation: (inout [String: Any]) -> Void,
    message: String = "schema mutation was accepted",
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let fixtureRoot = try temporaryDirectory()
    let sourceRoot = TestSupport.repositoryRoot
      .appendingPathComponent("Prototypes/FoundationProofs/Shared/TestFixtures")
    for name in ["complete.json", "missing-required-fields.json"] {
      try FileManager.default.copyItem(
        at: sourceRoot.appendingPathComponent(name),
        to: fixtureRoot.appendingPathComponent(name)
      )
    }

    let complete = fixtureRoot.appendingPathComponent("complete.json")
    var manifest =
      try JSONSerialization.jsonObject(with: Data(contentsOf: complete))
      as! [String: Any]
    mutation(&manifest)
    try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
      .write(to: complete)

    let result = try runScript(
      "test-foundations.sh",
      arguments: ["--schema-contract"],
      environment: [
        "PATH": standardToolPath(),
        "COMMANDOS_FOUNDATION_FIXTURE_ROOT": fixtureRoot.path,
        "COMMANDOS_FOUNDATION_SCHEMA": ProcessInfo.processInfo.environment[
          "COMMANDOS_SCHEMA_MUTATION_TEST_SCHEMA"
        ] ?? TestSupport.repositoryRoot
          .appendingPathComponent("Tests/ContractFixtures/FoundationProofManifest.schema.json").path,
      ]
    )

    XCTAssertNotEqual(result.status, 0, message, file: file, line: line)
  }

  private func swiftManifestAccepts(_ data: Data) -> Bool {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return (try? decoder.decode(FoundationProofManifest.self, from: data)) != nil
  }

  private func externalManifestAccepts(_ data: Data) throws -> Bool {
    let directory = try temporaryDirectory()
    let manifest = directory.appendingPathComponent("manifest.json")
    try data.write(to: manifest)
    let result = try runScript(
      "test-foundations.sh",
      arguments: ["--validate-manifest", manifest.path],
      environment: ["PATH": standardToolPath()]
    )
    return result.status == 0
  }

  private func assertSchemaAcceptsMutation(
    _ mutation: (inout [String: Any]) -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let fixtureRoot = try temporaryDirectory()
    let sourceRoot = TestSupport.repositoryRoot
      .appendingPathComponent("Prototypes/FoundationProofs/Shared/TestFixtures")
    for name in ["complete.json", "missing-required-fields.json"] {
      try FileManager.default.copyItem(
        at: sourceRoot.appendingPathComponent(name),
        to: fixtureRoot.appendingPathComponent(name)
      )
    }
    let complete = fixtureRoot.appendingPathComponent("complete.json")
    var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: complete)) as! [String: Any]
    mutation(&manifest)
    try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: complete)

    let result = try runScript(
      "test-foundations.sh",
      arguments: ["--schema-contract"],
      environment: [
        "PATH": standardToolPath(),
        "COMMANDOS_FOUNDATION_FIXTURE_ROOT": fixtureRoot.path,
      ]
    )

    XCTAssertEqual(result.status, 0, result.standardError, file: file, line: line)
  }

  private func assertSchemaRejectsSchemaMutation(
    _ mutation: (inout [String: Any]) -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let directory = try temporaryDirectory()
    let source = TestSupport.repositoryRoot
      .appendingPathComponent("Tests/ContractFixtures/FoundationProofManifest.schema.json")
    let target = directory.appendingPathComponent("FoundationProofManifest.schema.json")
    var schema = try JSONSerialization.jsonObject(with: Data(contentsOf: source)) as! [String: Any]
    mutation(&schema)
    try JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]).write(to: target)

    let result = try runScript(
      "test-foundations.sh",
      arguments: ["--schema-contract"],
      environment: [
        "PATH": standardToolPath(),
        "COMMANDOS_FOUNDATION_SCHEMA": target.path,
      ]
    )

    XCTAssertNotEqual(result.status, 0, file: file, line: line)
  }

  private func assertSchemaRejectsMaxLengthLiteral(
    _ literal: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let directory = try temporaryDirectory()
    let source = TestSupport.repositoryRoot
      .appendingPathComponent("Tests/ContractFixtures/FoundationProofManifest.schema.json")
    let target = directory.appendingPathComponent("FoundationProofManifest.schema.json")
    let original = try String(contentsOf: source, encoding: .utf8)
    let marker = #""maxLength": 15"#
    XCTAssertEqual(
      original.components(separatedBy: marker).count,
      2,
      "expected one maxLength marker",
      file: file,
      line: line
    )
    try original.replacingOccurrences(of: marker, with: #""maxLength": \#(literal)"#)
      .write(to: target, atomically: true, encoding: .utf8)

    let result = try runScript(
      "test-foundations.sh",
      arguments: ["--schema-contract"],
      environment: [
        "PATH": standardToolPath(),
        "COMMANDOS_FOUNDATION_SCHEMA": target.path,
      ]
    )

    XCTAssertNotEqual(result.status, 0, "schema support accepted \(literal)", file: file, line: line)
    XCTAssertTrue(
      result.standardError.contains("complete fixture was rejected"),
      "precision-edge mutation did not fail in schema support: \(literal)",
      file: file,
      line: line
    )
  }

  private func makeFakeToolDirectory(
    xcodeGenVersion: String,
    xcodeVersion: String = "26.6",
    swiftVersion: String = "6.3.3"
  ) throws -> URL {
    let directory = try temporaryDirectory()
    try writeExecutable(
      named: "xcodegen",
      in: directory,
      contents: """
        #!/bin/bash
        set -euo pipefail
        if [[ "${1:-}" == "--version" ]]; then
          printf 'Version: \(xcodeGenVersion)\\n'
          exit 0
        fi
        if [[ "${1:-}" == "generate" ]]; then
          printf 'xcodegen generate\n'
          if [[ -n "${COMMANDOS_TEST_XCODEGEN_LOG:-}" ]]; then
            printf 'xcodegen generate\n' >> "$COMMANDOS_TEST_XCODEGEN_LOG"
          fi
          mkdir -p FoundationProofs.xcodeproj
          printf '// synthetic generated project\\n' > FoundationProofs.xcodeproj/project.pbxproj
          exit 0
        fi
        exit 64
        """
    )
    try writeExecutable(
      named: "xcodebuild",
      in: directory,
      contents: """
        #!/bin/bash
        if [[ "${1:-}" == "-version" ]]; then
          printf 'Xcode \(xcodeVersion)\\nBuild version fixture\\n'
        else
          printf 'xcodebuild %s\\n' "$*"
          if [[ -n "${COMMANDOS_TEST_XCODEBUILD_LOG:-}" ]]; then
            printf 'xcodebuild %s\\n' "$*" >> "$COMMANDOS_TEST_XCODEBUILD_LOG"
          fi
        fi
        """
    )
    try writeExecutable(
      named: "swift",
      in: directory,
      contents: """
        #!/bin/bash
        printf 'Apple Swift version \(swiftVersion) (swiftlang-fixture)\\n'
        """
    )
    let jq = try executable(named: "jq")
    try FileManager.default.createSymbolicLink(
      at: directory.appendingPathComponent("jq"),
      withDestinationURL: jq
    )
    return directory
  }

  private func writeExecutable(named name: String, in directory: URL, contents: String) throws {
    let url = directory.appendingPathComponent(name)
    try contents.write(to: url, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755],
      ofItemAtPath: url.path
    )
  }

  private func toolPath(_ directory: URL) -> String {
    directory.path + ":/usr/bin:/bin:/usr/sbin:/sbin"
  }

  private func standardToolPath() -> String {
    let jq = (try? executable(named: "jq"))?.deletingLastPathComponent().path ?? "/usr/bin"
    return jq + ":/usr/bin:/bin:/usr/sbin:/sbin"
  }

  private func executable(named name: String) throws -> URL {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/which")
    process.arguments = [name]
    process.standardOutput = output
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0,
      let value = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty
    else {
      throw CocoaError(.fileNoSuchFile)
    }
    return URL(fileURLWithPath: value)
  }

  static let allTests = [
    (
      "testBootstrapRejectsMissingXcodeGenWithoutInstalling",
      testBootstrapRejectsMissingXcodeGenWithoutInstalling
    ),
    (
      "testBootstrapRejectsUnexpectedXcodeGenVersion", testBootstrapRejectsUnexpectedXcodeGenVersion
    ),
    ("testBootstrapRejectsXcodeBefore26", testBootstrapRejectsXcodeBefore26),
    ("testBootstrapRejectsSwiftBefore6", testBootstrapRejectsSwiftBefore6),
    ("testBootstrapRejectsXcodeAfter26", testBootstrapRejectsXcodeAfter26),
    ("testBootstrapRejectsSwiftAfter6", testBootstrapRejectsSwiftAfter6),
    (
      "testGenerationUsesPinnedXcodeGenWithoutInstalling",
      testGenerationUsesPinnedXcodeGenWithoutInstalling
    ),
    (
      "testSensitiveProofRequiresItsOwnConfirmationFlag",
      testSensitiveProofRequiresItsOwnConfirmationFlag
    ),
    ("testProviderUsageConfirmationStillRequiresPreflight", testProviderUsageConfirmationStillRequiresPreflight),
    (
      "testProviderUsagePreflightBindsValidatedPlanBeforeInvokingScheme",
      testProviderUsagePreflightBindsValidatedPlanBeforeInvokingScheme
    ),
    ("testProviderUsagePreflightRejectsEmptyMatrix", testProviderUsagePreflightRejectsEmptyMatrix),
    ("testProviderUsagePreflightRejectsAbsentMatrix", testProviderUsagePreflightRejectsAbsentMatrix),
    ("testProviderUsagePreflightRejectsMissingCost", testProviderUsagePreflightRejectsMissingCost),
    (
      "testProviderUsagePreflightRejectsProtectedPlanValue",
      testProviderUsagePreflightRejectsProtectedPlanValue
    ),
    (
      "testProviderUsagePreflightRejectsEveryProtectedLabelClass",
      testProviderUsagePreflightRejectsEveryProtectedLabelClass
    ),
    (
      "testProviderUsageExecutionRejectsMissingConfirmationAfterPreflight",
      testProviderUsageExecutionRejectsMissingConfirmationAfterPreflight
    ),
    (
      "testProviderUsageExecutionRejectsPreflightDigestMismatch",
      testProviderUsageExecutionRejectsPreflightDigestMismatch
    ),
    (
      "testEveryProviderUsageProofRejectsRepeatAboveOneBeforeGeneration",
      testEveryProviderUsageProofRejectsRepeatAboveOneBeforeGeneration
    ),
    (
      "testSyntheticProofRepeatTwoInvokesSchemeExactlyTwice",
      testSyntheticProofRepeatTwoInvokesSchemeExactlyTwice
    ),
    ("testProofRunRegeneratesAnExistingProject", testProofRunRegeneratesAnExistingProject),
    ("testSanitizerRejectsSyntheticProtectedValues", testSanitizerRejectsSyntheticProtectedValues),
    (
      "testSanitizerRejectsFineGrainedTokenAndAccountAlias",
      testSanitizerRejectsFineGrainedTokenAndAccountAlias
    ),
    (
      "testSanitizerRejectsNestedProviderAccountAlias",
      testSanitizerRejectsNestedProviderAccountAlias
    ),
    (
      "testSanitizerFailsClosedWhenInputCannotBeRead",
      testSanitizerFailsClosedWhenInputCannotBeRead
    ),
    (
      "testSanitizerRejectsEscapedSyntheticHomePathByItself",
      testSanitizerRejectsEscapedSyntheticHomePathByItself
    ),
    ("testSanitizerAcceptsCompleteSyntheticFixture", testSanitizerAcceptsCompleteSyntheticFixture),
    (
      "testSanitizerAcceptsFoundationTaskBranchStatus",
      testSanitizerAcceptsFoundationTaskBranchStatus
    ),
    (
      "testSanitizerRejectsProtectedValueMatrixWithoutEchoingValues",
      testSanitizerRejectsProtectedValueMatrixWithoutEchoingValues
    ),
    (
      "testSanitizerRejectsExactOwnerHomeRootsAtEveryDelimiter",
      testSanitizerRejectsExactOwnerHomeRootsAtEveryDelimiter
    ),
    (
      "testSanitizerAcceptsBenignProtectedValueAdjacentTextControls",
      testSanitizerAcceptsBenignProtectedValueAdjacentTextControls
    ),
    (
      "testSanitizerAcceptsBenignProviderIdentifiers",
      testSanitizerAcceptsBenignProviderIdentifiers
    ),
    ("testSecretScannerRejectsSyntheticScanPath", testSecretScannerRejectsSyntheticScanPath),
    (
      "testAggregateRunsSchemaGenerationAndHarnessScheme",
      testAggregateRunsSchemaGenerationAndHarnessScheme
    ),
    (
      "testFoundationEvidenceMatchesCurrentHarness",
      testFoundationEvidenceMatchesCurrentHarness
    ),
    (
      "testSharedManifestMutationCorpusHasSwiftExternalParity",
      testSharedManifestMutationCorpusHasSwiftExternalParity
    ),
    (
      "testExternalManifestRejectsNonSingleJSONInputLikeSwift",
      testExternalManifestRejectsNonSingleJSONInputLikeSwift
    ),
    ("testSchemaRejectsWrongType", testSchemaRejectsWrongType),
    ("testSchemaRejectsUnknownEnumCase", testSchemaRejectsUnknownEnumCase),
    ("testSchemaRejectsMalformedArtifactHash", testSchemaRejectsMalformedArtifactHash),
    (
      "testSchemaRejectsMalformedAssertionThroughReference",
      testSchemaRejectsMalformedAssertionThroughReference
    ),
    ("testSchemaRejectsMalformedDateTime", testSchemaRejectsMalformedDateTime),
    ("testSchemaRejectsImpossibleDateTime", testSchemaRejectsImpossibleDateTime),
    ("testSchemaRejectsDanglingReference", testSchemaRejectsDanglingReference),
    ("testSchemaRejectsAdditionalProperty", testSchemaRejectsAdditionalProperty),
    ("testSchemaRejectsEmptyRequiredArray", testSchemaRejectsEmptyRequiredArray),
    ("testSchemaRejectsEachRequiredFieldOneAtATime", testSchemaRejectsEachRequiredFieldOneAtATime),
    ("testSchemaRejectsSemanticManifestMutations", testSchemaRejectsSemanticManifestMutations),
    (
      "testExternalContractRejectsUnknownKeysAndLeapSecondLikeSwift",
      testExternalContractRejectsUnknownKeysAndLeapSecondLikeSwift
    ),
    ("testExternalDateTimeParityTable", testExternalDateTimeParityTable),
    (
      "testFoundationConfigIncludesOptionalLocalConfig",
      testFoundationConfigIncludesOptionalLocalConfig
    ),
    ("testHistoryScanRunsFromLinkedWorktree", testHistoryScanRunsFromLinkedWorktree),
    (
      "testHistoryScanRejectsRemovedCamelCaseAccountAlias",
      testHistoryScanRejectsRemovedCamelCaseAccountAlias
    ),
    (
      "testHistoryScanRejectsRemovedCamelCaseRepositoryAlias",
      testHistoryScanRejectsRemovedCamelCaseRepositoryAlias
    ),
    (
      "testHistoryScanRejectsProtectedValueMatrixFromRemovedHistory",
      testHistoryScanRejectsProtectedValueMatrixFromRemovedHistory
    ),
    (
      "testHistoryScanRejectsExactOwnerHomeRootsAtEveryDelimiter",
      testHistoryScanRejectsExactOwnerHomeRootsAtEveryDelimiter
    ),
    (
      "testHistoryScanAcceptsBenignProtectedValueAdjacentTextControls",
      testHistoryScanAcceptsBenignProtectedValueAdjacentTextControls
    ),
    (
      "testHistoryScanAcceptsBenignProviderIdentifiers",
      testHistoryScanAcceptsBenignProviderIdentifiers
    ),
  ]
}

private struct ScriptResult {
  let status: Int32
  let standardOutput: String
  let standardError: String
}
