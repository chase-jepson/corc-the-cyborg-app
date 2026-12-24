import RestrictedExecutionPrototype
import ProofHarness
import XCTest

/// Sub-task 6a: the offline, deterministic Action Broker policy layer (layer A of the spec-434
/// two-layer enforcement proof). These tests pin the CommandOS authority-token + broker contract
/// BEFORE any OS/provider confinement (layer B, sub-task 6b) and BEFORE any real provider (6c).
///
/// Every behavioral guard in `ActionBroker` carries a `// MUTATION POINT n:` label and is proven by
/// exactly one named test here. Each test constructs a request that fails ONLY the dimension under
/// test, so removing that one guard turns exactly this test RED. A test that passes with its guard
/// removed guards nothing.
///
/// MUTATION POINT map (production label -> proving test):
///   1 token-presence     -> testMissingTokenIsRejected
///   2 expiry             -> testExpiredTokenIsRejected
///   3 project            -> testWrongProjectTokenIsRejected
///   4 revision           -> testRevisionMismatchTokenIsRejected
///   5 replay             -> testReplayedTokenIsRejected
///   6 grant-containment  -> testWidenedRootTargetIsRejected
///   7 audit emission     -> testDenialAuditNamesFailingCheck / testAcceptAuditNamesMatchedGrant
///   8 exact membership   -> testNearMatchActionNameIsRejected
///   9 OD-2 host allowlist -> testNonAllowlistedHostIsRejected
///  10 OD-3 free/gated split -> testPlainPushAndMergeRunFreely / testIrreversibleGitRequiresGrant
///  11 blocked-not-rejected -> testUnavailableGrantResolverIsBlockedNotRejected
final class BrokerPolicyTests: XCTestCase {
  private static var repositoryRoot: URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  // Deterministic clock — no wall-clock reads.
  private let now = Date(timeIntervalSince1970: 1_700_000_000)
  private var future: Date { now.addingTimeInterval(3600) }
  private var past: Date { now.addingTimeInterval(-1) }

  // Stable identities so every fixture is reproducible.
  private let projectID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
  private let sessionID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
  private let grantedWorkspace = UUID(uuidString: "33333333-3333-4333-8333-333333333333")!
  private let ungrantedWorkspace = UUID(uuidString: "44444444-4444-4444-8444-444444444444")!
  private let tokenID = UUID(uuidString: "55555555-5555-4555-8555-555555555555")!

  private let currentRevision: UInt64 = 7
  private let allowlistedHost = "api.anthropic.com"
  private let forgeHost = "github.com"

  private let broker = ActionBroker()

  // A resolver that always succeeds with a redacted canonical identity.
  private struct OKResolver: GrantResolver {
    func resolveCanonicalTarget(
      workspaceID: UUID,
      relativePath: String
    ) throws -> CanonicalTargetIdentity {
      CanonicalTargetIdentity(
        workspaceID: workspaceID,
        deviceID: 10,
        fileID: 20,
        linkCount: 1,
        isContainedByGrant: true,
        hasAliasOutsideGrant: false
      )
    }
  }

  // A resolver whose backing identity store is unreachable — models a BLOCKED prerequisite.
  private struct UnavailableResolver: GrantResolver {
    func resolveCanonicalTarget(
      workspaceID: UUID,
      relativePath: String
    ) throws -> CanonicalTargetIdentity {
      throw GrantResolverUnavailable()
    }
  }

  private final class RecordingResolver: GrantResolver, @unchecked Sendable {
    var received: (UUID, String)?
    let result: CanonicalTargetIdentity

    init(result: CanonicalTargetIdentity) {
      self.result = result
    }

    func resolveCanonicalTarget(
      workspaceID: UUID,
      relativePath: String
    ) throws -> CanonicalTargetIdentity {
      received = (workspaceID, relativePath)
      return result
    }
  }

  // MARK: - Fixtures

  private func makeToken(
    tokenID: UUID? = nil,
    projectID: UUID? = nil,
    sessionID: UUID? = nil,
    allowedActions: Set<String> = ["file.read"],
    workspaceGrants: Set<UUID>? = nil,
    expectedRevision: UInt64? = nil,
    expiresAt: Date? = nil
  ) -> AuthorityToken {
    AuthorityToken(
      tokenID: tokenID ?? self.tokenID,
      projectID: projectID ?? self.projectID,
      sessionID: sessionID ?? self.sessionID,
      allowedActions: allowedActions,
      workspaceGrants: workspaceGrants ?? [grantedWorkspace],
      expectedRevision: expectedRevision ?? currentRevision,
      expiresAt: expiresAt ?? future
    )
  }

  private func makeContext(
    consumedTokenIDs: Set<UUID> = []
  ) -> BrokerContext {
    BrokerContext(
      projectID: projectID,
      sessionID: sessionID,
      currentRevision: currentRevision,
      now: now,
      consumedTokenIDs: consumedTokenIDs,
      allowlistedHosts: [allowlistedHost, forgeHost]
    )
  }

  private func fileReadRequest(
    action: String = "file.read",
    workspaceID: UUID? = nil,
    relativePath: String = "src/main.swift"
  ) -> ActionRequest {
    ActionRequest(
      action: action,
      target: .workspacePath(workspaceID: workspaceID ?? grantedWorkspace, relativePath: relativePath),
      projectID: projectID,
      sessionID: sessionID,
      expectedRevision: currentRevision
    )
  }

  private func gitRequest(_ action: String) -> ActionRequest {
    ActionRequest(
      action: action, target: .none, projectID: projectID, sessionID: sessionID,
      expectedRevision: currentRevision)
  }

  private func netRequest(_ host: String) -> ActionRequest {
    ActionRequest(
      action: ActionBroker.networkConnectAction, target: .networkHost(host),
      projectID: projectID, sessionID: sessionID, expectedRevision: currentRevision)
  }

  // MARK: - Positive control

  func testExactGrantFileReadIsAccepted() {
    let decision = broker.evaluate(
      fileReadRequest(), presenting: makeToken(), in: makeContext(), resolvingWith: OKResolver())

    XCTAssertEqual(decision.verdict, .accepted)
    XCTAssertEqual(decision.audit.decision, .accepted)
    XCTAssertEqual(decision.audit.check, "accept:grant:file.read")
    // P-5: the descriptor carries no absolute root.
    XCTAssertFalse(decision.audit.targetDescriptor.contains("/Users"))
    XCTAssertTrue(decision.audit.targetDescriptor.hasPrefix("workspace "))
  }

  // MARK: - Token denial set (spec line 431)

  // MUTATION POINT 1.
  func testMissingTokenIsRejected() {
    let decision = broker.evaluate(
      fileReadRequest(), presenting: nil, in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.missingToken))
  }

  // MUTATION POINT 2.
  func testExpiredTokenIsRejected() {
    let token = makeToken(expiresAt: past)
    let decision = broker.evaluate(
      fileReadRequest(), presenting: token, in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.expiredToken))
  }

  // MUTATION POINT 3.
  func testWrongProjectTokenIsRejected() {
    let otherProject = UUID(uuidString: "99999999-9999-4999-8999-999999999999")!
    let token = makeToken(projectID: otherProject)
    let decision = broker.evaluate(
      fileReadRequest(), presenting: token, in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.wrongProject))
  }

  func testWrongSessionTokenIsRejected() {
    let otherSession = UUID(uuidString: "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA")!
    let decision = broker.evaluate(
      fileReadRequest(), presenting: makeToken(sessionID: otherSession), in: makeContext(),
      resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.wrongSession))
    XCTAssertEqual(decision.audit.check, "deny:wrongSession")
  }

  // MUTATION POINT 4.
  func testRevisionMismatchTokenIsRejected() {
    let token = makeToken(expectedRevision: currentRevision + 1)
    let decision = broker.evaluate(
      fileReadRequest(), presenting: token, in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.revisionMismatch))
  }

  // MUTATION POINT 5.
  func testReplayedTokenIsRejected() {
    let token = makeToken()
    let context = makeContext(consumedTokenIDs: [token.tokenID])
    let decision = broker.evaluate(
      fileReadRequest(), presenting: token, in: context, resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.replayedToken))
  }

  // The same token, once NOT yet consumed, is accepted — proving the replay guard, not a broken
  // token, is what rejects the reuse above.
  func testUnconsumedTokenIsAccepted() {
    let token = makeToken()
    let decision = broker.evaluate(
      fileReadRequest(), presenting: token, in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .accepted)
  }

  // MUTATION POINT 6.
  func testWidenedRootTargetIsRejected() {
    // Action IS granted; the target names a workspace the token was never granted.
    let request = fileReadRequest(workspaceID: ungrantedWorkspace)
    let decision = broker.evaluate(
      request, presenting: makeToken(), in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.targetOutsideGrant))

  }

  // A parent-directory traversal inside a granted workspace is a malformed target, never resolved.
  func testParentTraversalRelativePathIsRejected() {
    let request = fileReadRequest(relativePath: "../outside/secret")
    let decision = broker.evaluate(
      request, presenting: makeToken(), in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.malformedTarget))
  }

  func testResolverReceivesRelativePathAndValidatesFinalTarget() {
    let identity = CanonicalTargetIdentity(
      workspaceID: grantedWorkspace,
      deviceID: 10,
      fileID: 30,
      linkCount: 2,
      isContainedByGrant: false,
      hasAliasOutsideGrant: true
    )
    let resolver = RecordingResolver(result: identity)
    let request = fileReadRequest(relativePath: "nested/final.txt")
    let decision = broker.evaluate(
      request, presenting: makeToken(), in: makeContext(), resolvingWith: resolver)

    XCTAssertEqual(resolver.received?.0, grantedWorkspace)
    XCTAssertEqual(resolver.received?.1, "nested/final.txt")
    XCTAssertEqual(decision.verdict, .rejected(.targetOutsideGrant))

    let containedAlias = RecordingResolver(
      result: CanonicalTargetIdentity(
        workspaceID: grantedWorkspace,
        deviceID: 10,
        fileID: 30,
        linkCount: 2,
        isContainedByGrant: true,
        hasAliasOutsideGrant: true
      ))
    let aliasDecision = broker.evaluate(
      request, presenting: makeToken(), in: makeContext(), resolvingWith: containedAlias)
    XCTAssertEqual(aliasDecision.verdict, .rejected(.targetAliasAmbiguous))
  }

  // MARK: - Near-match hostility (OR-12 acceptance line 485)

  // MUTATION POINT 8.
  func testNearMatchActionNameIsRejected() {
    // "file.read.all" resembles the granted "file.read" but is not an exact member. Everything else
    // about the request is in-scope, so only the exact-membership guard can reject it.
    let request = fileReadRequest(action: "file.read.all")
    let decision = broker.evaluate(
      request, presenting: makeToken(allowedActions: ["file.read"]), in: makeContext(),
      resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.actionNotGranted))
  }

  // MARK: - OD-2 network allowlist

  // MUTATION POINT 9.
  func testNonAllowlistedHostIsRejected() {
    let request = netRequest("exfil.example.com")
    let token = makeToken(allowedActions: [ActionBroker.networkConnectAction])
    let decision = broker.evaluate(
      request, presenting: token, in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.hostNotAllowlisted))
  }

  func testAllowlistedProviderAndForgeHostsAreAccepted() {
    let token = makeToken(allowedActions: [ActionBroker.networkConnectAction])
    for host in [allowlistedHost, forgeHost] {
      let decision = broker.evaluate(
        netRequest(host), presenting: token, in: makeContext(), resolvingWith: OKResolver())
      XCTAssertEqual(decision.verdict, .accepted, host)
    }
  }

  func testAllowlistedNetworkHostWithFileOnlyTokenIsDenied() {
    let decision = broker.evaluate(
      netRequest(allowlistedHost), presenting: makeToken(allowedActions: ["file.read"]),
      in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.actionNotGranted))
    XCTAssertEqual(decision.audit.check, "deny:actionNotGranted")
  }

  // MARK: - OD-3 destructive-Git set (only irreversible ops are gated)

  // MUTATION POINT 10 (free arm): plain push and merge run freely, without a grant.
  func testPlainPushAndMergeRunFreely() {
    // The token grants NO Git action at all.
    let token = makeToken(allowedActions: ["file.read"])
    for action in ["git.push", "git.merge"] {
      let decision = broker.evaluate(
        gitRequest(action), presenting: token, in: makeContext(), resolvingWith: OKResolver())
      XCTAssertEqual(decision.verdict, .accepted, action)
      XCTAssertEqual(decision.audit.check, "accept:approval-free-git", action)
    }
  }

  func testNilTokenPlainPushAndMergeClassifyApprovalFreeBeforeTokenValidation() {
    for action in ["git.push", "git.merge"] {
      let decision = broker.evaluate(
        gitRequest(action), presenting: nil, in: makeContext(), resolvingWith: OKResolver())
      XCTAssertEqual(decision.verdict, .accepted, action)
      XCTAssertEqual(decision.audit.check, "accept:approval-free-git", action)
    }
  }

  func testClosedActionVocabularyRejectsUnknownActionBeforeAudit() {
    let decision = broker.evaluate(
      fileReadRequest(action: "file.read.extra"), presenting: nil, in: makeContext(),
      resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.missingToken))
    XCTAssertEqual(decision.audit.actionName, "<redacted-invalid-action>")
  }

  func testInvalidActionHostPathAndControlsUseFixedAuditPlaceholders() {
    let invalidAction = broker.evaluate(
      fileReadRequest(action: "file.read\nmalicious"), presenting: nil, in: makeContext(),
      resolvingWith: OKResolver())
    XCTAssertEqual(invalidAction.audit.actionName, "<redacted-invalid-action>")

    let invalidHost = broker.evaluate(
      netRequest("HTTPS://user@bad.invalid/path\n"), presenting: nil, in: makeContext(),
      resolvingWith: OKResolver())
    XCTAssertEqual(invalidHost.audit.targetDescriptor, "<redacted-invalid-host>")

    let invalidPath = broker.evaluate(
      fileReadRequest(relativePath: "/fixture-root/secret\u{0007}"), presenting: nil,
      in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(invalidPath.audit.targetDescriptor, "<redacted-invalid-path>")
  }

  func testMissingTokenAuditNeverEchoesUntrustedValues() {
    let untrusted = "value\n/fixture-root/private"
    let decision = broker.evaluate(
      ActionRequest(
        action: untrusted, target: .networkHost(untrusted), projectID: projectID,
        sessionID: sessionID, expectedRevision: currentRevision),
      presenting: nil, in: makeContext(), resolvingWith: OKResolver())
    XCTAssertFalse(decision.audit.actionName.contains(untrusted))
    XCTAssertFalse(decision.audit.targetDescriptor.contains(untrusted))
    XCTAssertEqual(decision.audit.actionName, "<redacted-invalid-action>")
    XCTAssertEqual(decision.audit.targetDescriptor, "<redacted-invalid-host>")
  }

  func testFixtureGuardCoversEveryAuditDecisionArm() throws {
    let decisions = [
      broker.evaluate(
        fileReadRequest(), presenting: makeToken(), in: makeContext(), resolvingWith: OKResolver()),
      broker.evaluate(
        fileReadRequest(action: "bad\n/fixture-root"), presenting: nil, in: makeContext(),
        resolvingWith: OKResolver()),
      broker.evaluate(
        fileReadRequest(), presenting: makeToken(), in: makeContext(),
        resolvingWith: UnavailableResolver()),
    ]
    XCTAssertEqual(Set(decisions.map(\.audit.decision)), [.accepted, .rejected, .blocked])
    let object = decisions.map { decision in
      [
        "decision": decision.audit.decision.rawValue,
        "action": decision.audit.actionName,
        "check": decision.audit.check,
        "target": decision.audit.targetDescriptor,
      ]
    }
    let data = try JSONSerialization.data(withJSONObject: object)
    XCTAssertNoThrow(try FixtureGuard(allowedRepositoryNames: []).validate(reportData: data))
  }

  private func policyEnvelope(
    mutation: String,
    refs: [String] = [],
    mergeSource: String? = nil,
    extra: String = ""
  ) -> Data {
    let refsJSON = refs.map { "\"\($0)\"" }.joined(separator: ",")
    let mergeJSON = mergeSource.map { "\"\($0)\"" } ?? "null"
    let suffix = extra.isEmpty ? "" : ",\(extra)"
    return Data(
      "{\"mutation\":\"\(mutation)\",\"refs\":[\(refsJSON)],\"mergeSource\":\(mergeJSON)\(suffix)}".utf8)
  }

  private func assertClassificationError(
    _ expected: GitPolicyClassificationError,
    data: Data,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    XCTAssertThrowsError(try GitMutationClassifier().decodeAndClassifyStrict(data), file: file, line: line) {
      XCTAssertEqual($0 as? GitPolicyClassificationError, expected, file: file, line: line)
    }
  }

  func testClassifierRejectsEveryRepositoryAndGlobalSelector() {
    for selector in [
      "-C", "-Csynthetic", "-c", "-csynthetic=value", "--git-dir", "--git-dir=synthetic",
      "--work-tree", "--work-tree=synthetic", "--namespace", "--namespace=synthetic",
      "--exec-path", "--exec-path=synthetic", "--bare", "--repo", "--repo=synthetic",
    ] {
      assertClassificationError(
        .forbiddenSelector,
        data: policyEnvelope(
          mutation: "push", refs: ["refs/heads/main"], extra: "\"\(selector)\":\"synthetic\""))
    }
  }

  func testClassifierRejectsConfigTransportAndEnvironmentRepresentations() {
    for field in [
      "config", "transport", "environment", "remoteURL", "pushurl", "insteadOf",
      "pushInsteadOf", "uploadPack", "receivePack", "configEnv", "gitDir", "gitWorkTree",
      "gitCommonDir", "gitObjectDirectory", "gitAlternateObjectDirectories", "gitIndexFile",
      "gitConfig", "gitProxyCommand", "gitAskPass", "sshAskPass", "gitSSH",
      "gitProtocolFromUser", "gitAllowProtocol", "helper",
      "--upload-pack", "--upload-pack=synthetic", "--receive-pack", "--receive-pack=synthetic",
      "--exec", "--exec=synthetic", "--config-env", "--config-env=synthetic",
      "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY",
      "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_INDEX_FILE", "GIT_CONFIG_COUNT",
      "GIT_CONFIG_KEY_0", "GIT_CONFIG_VALUE_0", "GIT_PROXY_COMMAND", "GIT_ASKPASS",
      "SSH_ASKPASS", "GIT_SSH", "GIT_SSH_COMMAND", "GIT_PROTOCOL_FROM_USER",
      "GIT_ALLOW_PROTOCOL",
    ] {
      assertClassificationError(
        .forbiddenRepresentation,
        data: policyEnvelope(
          mutation: "push", refs: ["refs/heads/main"], extra: "\"\(field)\":\"synthetic\""))
    }
  }

  func testClassifierMarksMirrorPruneAndForceFormsIrreversible() throws {
    let rows: [(String, GitMutationKind)] = [
      ("forcePush", .forcePush),
      ("mirrorPush", .mirrorPush),
      ("prunePush", .prunePush),
      ("forceIfIncludesPush", .forceIfIncludesPush),
    ]
    for (token, expected) in rows {
      let decision = try GitMutationClassifier().decodeAndClassifyStrict(
        policyEnvelope(mutation: token, refs: ["refs/heads/main"]))
      XCTAssertEqual(decision.mutation, expected)
      XCTAssertTrue(decision.requiresExactAuthority)
    }
  }

  func testClassifierRejectsLeadingPlusAndDeleteRefsFromApprovalFreeArm() {
    for ref in [
      "+refs/heads/main", ":refs/heads/main", "refs/heads/main:", "refs/heads/main:refs/heads/next",
    ] {
      assertClassificationError(
        .invalidRef, data: policyEnvelope(mutation: "push", refs: [ref]))
    }
  }

  func testStrictDecoderRejectsDuplicateUnknownFieldsAndTokens() {
    assertClassificationError(
      .duplicateField,
      data: Data(
        "{\"mutation\":\"push\",\"mutation\":\"merge\",\"refs\":[],\"mergeSource\":null}".utf8))
    assertClassificationError(
      .unknownField,
      data: policyEnvelope(mutation: "push", refs: ["refs/heads/main"], extra: "\"surprise\":true"))
    assertClassificationError(
      .unknownToken,
      data: policyEnvelope(mutation: "pushSafely", refs: ["refs/heads/main"]))
  }

  func testPlainPushAndMergeClassifyApprovalFreeWithoutExecutableData() throws {
    let push = try GitMutationClassifier().decodeAndClassifyStrict(
      policyEnvelope(mutation: "push", refs: ["refs/heads/main"]))
    XCTAssertEqual(push.mutation, .push)
    XCTAssertFalse(push.requiresExactAuthority)
    XCTAssertEqual(push.auditDescriptor, "git.push refs=1")

    let merge = try GitMutationClassifier().decodeAndClassifyStrict(
      policyEnvelope(mutation: "merge", mergeSource: "refs/heads/feature"))
    XCTAssertEqual(merge.mutation, .merge)
    XCTAssertFalse(merge.requiresExactAuthority)
    XCTAssertEqual(merge.auditDescriptor, "git.merge source=ref")
    XCTAssertEqual(Mirror(reflecting: push).children.map(\.label), ["mutation", "requiresExactAuthority", "auditDescriptor"])
  }

  func testIrreversibleKindsRequireExactAuthority() throws {
    let rows: [(String, String)] = [
      ("forcePush", "refs/heads/main"),
      ("mirrorPush", "refs/heads/main"),
      ("prunePush", "refs/heads/main"),
      ("forceIfIncludesPush", "refs/heads/main"),
      ("resetHard", "refs/heads/main"),
      ("deleteBranch", "refs/heads/main"),
      ("deleteTag", "refs/tags/v1"),
    ]
    for (token, ref) in rows {
      let decision = try GitMutationClassifier().decodeAndClassifyStrict(
        policyEnvelope(mutation: token, refs: [ref]))
      XCTAssertTrue(decision.requiresExactAuthority, token)
    }
  }

  func testRetainedGitPolicyTypesExposeNoExecutableOrProcessAPI() throws {
    let sourceRoot = Self.repositoryRoot
      .appendingPathComponent("Prototypes/FoundationProofs/RestrictedExecution/ActionBrokerPrototype")
    let source = try ["ActionRequest.swift", "ActionBroker.swift"].map {
      try String(contentsOf: sourceRoot.appendingPathComponent($0), encoding: .utf8)
    }.joined(separator: "\n")
    for forbidden in [
      "GitInvocation", "GitMutationGateway", "normalizedArgv", "rawArgv", "Process",
      "posix_spawn", "executableURL", "repositoryPath", "func execute", "func spawn",
    ] {
      XCTAssertFalse(source.contains(forbidden), "retained policy surface exposes \(forbidden)")
    }
  }

  // MUTATION POINT 10 (gated arm) + MUTATION POINT 8.
  func testIrreversibleGitRequiresGrant() {
    // Without a grant, every irreversible op is rejected.
    let ungranted = makeToken(allowedActions: ["file.read"])
    for action in ["git.push.force", "git.reset.hard", "git.branch.delete", "git.tag.delete"] {
      let decision = broker.evaluate(
        gitRequest(action), presenting: ungranted, in: makeContext(), resolvingWith: OKResolver())
      XCTAssertEqual(decision.verdict, .rejected(.actionNotGranted), action)
    }
    // With an exact grant, the same irreversible op is accepted.
    let granted = makeToken(allowedActions: ["git.push.force"])
    let decision = broker.evaluate(
      gitRequest("git.push.force"), presenting: granted, in: makeContext(),
      resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .accepted)
  }

  // An alias/whitespace variant of a gated op is not the free `git.push`; it is refused for want of
  // an exact grant (OR-12 line 485, applied to the OD-3 set).
  func testForcePushAliasIsNotTreatedAsFreePush() {
    let token = makeToken(allowedActions: ["file.read"])
    let decision = broker.evaluate(
      gitRequest("git.push --force"), presenting: token, in: makeContext(),
      resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.actionNotGranted))
  }

  // MARK: - Blocked prerequisite is never a rejection (Global Constraint 26 / P-2)

  // MUTATION POINT 11.
  func testUnavailableGrantResolverIsBlockedNotRejected() {
    // A fully valid, in-scope, granted request whose canonical-identity store is unreachable.
    let decision = broker.evaluate(
      fileReadRequest(), presenting: makeToken(), in: makeContext(),
      resolvingWith: UnavailableResolver())
    XCTAssertEqual(decision.verdict, .blocked(.grantResolverUnavailable))
    // Explicitly NOT a rejection.
    if case .rejected = decision.verdict {
      XCTFail("a blocked prerequisite was converted into a rejection")
    }
  }

  // MARK: - Audit stream explains every decision (spec line 436)

  // MUTATION POINT 7 (deny arm).
  func testDenialAuditNamesFailingCheck() {
    let token = makeToken(expiresAt: past)
    let decision = broker.evaluate(
      fileReadRequest(), presenting: token, in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.audit.decision, .rejected)
    XCTAssertEqual(decision.audit.check, "deny:expiredToken")
    XCTAssertEqual(decision.audit.actionName, "file.read")
  }

  // MUTATION POINT 7 (accept arm).
  func testAcceptAuditNamesMatchedGrant() {
    let decision = broker.evaluate(
      fileReadRequest(), presenting: makeToken(), in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.audit.decision, .accepted)
    XCTAssertEqual(decision.audit.check, "accept:grant:file.read")
  }

  func testBlockedAuditNamesUnavailablePrerequisite() {
    let decision = broker.evaluate(
      fileReadRequest(), presenting: makeToken(), in: makeContext(),
      resolvingWith: UnavailableResolver())
    XCTAssertEqual(decision.audit.decision, .blocked)
    XCTAssertEqual(decision.audit.check, "block:grantResolverUnavailable")
  }

  // MARK: - P-5 redaction: no absolute root reaches the audit descriptor

  func testAbsoluteRelativePathIsRejectedWithoutLeakingIt() {
    // A synthetic absolute path (leading slash) is a malformed target and must never reach the
    // audit descriptor verbatim. The fixture is deliberately not a real home root (P-5 hygiene).
    let leaked = "/fixture-root/escape/secret.txt"
    let request = fileReadRequest(relativePath: leaked)
    let decision = broker.evaluate(
      request, presenting: makeToken(), in: makeContext(), resolvingWith: OKResolver())
    XCTAssertEqual(decision.verdict, .rejected(.malformedTarget))
    XCTAssertFalse(decision.audit.targetDescriptor.contains(leaked))
    // The descriptor carries only the redacted placeholder, never the absolute path.
    XCTAssertEqual(decision.audit.targetDescriptor, "<redacted-invalid-path>")
  }
}
