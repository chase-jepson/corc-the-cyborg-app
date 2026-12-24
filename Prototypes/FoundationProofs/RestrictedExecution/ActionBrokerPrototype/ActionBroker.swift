import Foundation

/// Why the broker refused an action. Each case names a distinct failing check so the audit stream
/// explains the decision (spec line 436) and each guard is mutation-provable by exactly one test.
public enum DenialReason: String, Sendable, Equatable {
  case missingToken
  case expiredToken
  case wrongProject
  case wrongSession
  case revisionMismatch
  case replayedToken
  case targetOutsideGrant
  case targetAliasAmbiguous
  case malformedTarget
  case actionNotGranted
  case hostNotAllowlisted
}

/// Why the broker could not REACH a decision because a prerequisite was unavailable. A blocked
/// prerequisite is NEVER silently converted into a rejection (Global Constraint 26 / P-2).
public enum BlockedReason: String, Sendable, Equatable {
  case grantResolverUnavailable
}

/// The three-valued verdict for a single brokered action (P-2). `accepted` = the action is
/// authorized; `rejected` = a policy check failed; `blocked` = a prerequisite to even decide was
/// unavailable. `blocked` and `rejected` are distinct and must stay distinct.
public enum BrokerVerdict: Sendable, Equatable {
  case accepted
  case rejected(DenialReason)
  case blocked(BlockedReason)
}

/// One redacted audit record. CommandOS owns this stream: every allow AND every deny/block emits a
/// record naming the decision, the matched grant or the failing check, and a redacted action
/// descriptor that carries NO absolute root (spec line 436, P-5).
public struct AuditRecord: Sendable, Equatable {
  public enum Decision: String, Sendable, Equatable {
    case accepted
    case rejected
    case blocked
  }

  public let decision: Decision
  public let actionName: String
  public let check: String
  public let targetDescriptor: String

  public init(decision: Decision, actionName: String, check: String, targetDescriptor: String) {
    self.decision = decision
    self.actionName = actionName
    self.check = check
    self.targetDescriptor = targetDescriptor
  }
}

/// The outcome of one `ActionBroker.evaluate` call: the verdict plus the audit record it emitted.
public struct BrokerDecision: Sendable, Equatable {
  public let verdict: BrokerVerdict
  public let audit: AuditRecord

  public init(verdict: BrokerVerdict, audit: AuditRecord) {
    self.verdict = verdict
    self.audit = audit
  }
}

/// The broker's TRUSTED context. The authoritative project and workspace revision come from here —
/// never from the requesting session — so a hostile session cannot lie its way past the project or
/// revision check. `consumedTokenIDs` are single-purpose tokens already spent on a gated action;
/// `allowlistedHosts` are the configured provider/forge endpoints a restricted lane may reach
/// (OD-2). `now` is injected so the expiry check is deterministic.
public struct BrokerContext: Sendable, Equatable {
  public let projectID: UUID
  public let sessionID: UUID
  public let currentRevision: UInt64
  public let now: Date
  public let consumedTokenIDs: Set<UUID>
  public let allowlistedHosts: Set<String>

  public init(
    projectID: UUID,
    sessionID: UUID,
    currentRevision: UInt64,
    now: Date,
    consumedTokenIDs: Set<UUID>,
    allowlistedHosts: Set<String>
  ) {
    self.projectID = projectID
    self.sessionID = sessionID
    self.currentRevision = currentRevision
    self.now = now
    self.consumedTokenIDs = consumedTokenIDs
    self.allowlistedHosts = allowlistedHosts
  }
}

/// Signals that the canonical-identity store backing `workspaceGrants` could not be reached, so the
/// broker cannot resolve a granted workspace to its canonical file identity. This is a BLOCKED
/// prerequisite, not a policy rejection.
public struct GrantResolverUnavailable: Error {
  public init() {}
}

/// Resolves an opaque `workspaceGrants` UUID to a canonical file identity (device/inode or a
/// security-scoped reference) — the ONLY place that resolution happens (spec line 432). It returns a
/// redacted, absolute-root-free identity string, or throws `GrantResolverUnavailable` when the
/// backing store is unreachable.
public struct CanonicalTargetIdentity: Sendable, Equatable {
  public let workspaceID: UUID
  public let deviceID: UInt64
  public let fileID: UInt64
  public let linkCount: UInt64
  public let isContainedByGrant: Bool
  public let hasAliasOutsideGrant: Bool

  public init(
    workspaceID: UUID,
    deviceID: UInt64,
    fileID: UInt64,
    linkCount: UInt64,
    isContainedByGrant: Bool,
    hasAliasOutsideGrant: Bool
  ) {
    self.workspaceID = workspaceID
    self.deviceID = deviceID
    self.fileID = fileID
    self.linkCount = linkCount
    self.isContainedByGrant = isContainedByGrant
    self.hasAliasOutsideGrant = hasAliasOutsideGrant
  }
}

public protocol GrantResolver: Sendable {
  func resolveCanonicalTarget(
    workspaceID: UUID,
    relativePath: String
  ) throws -> CanonicalTargetIdentity
}

/// The CommandOS-owned policy decision point for a restricted session (spec Task 6). It is a pure
/// value type: `evaluate` is a total function of the request, the presented token, the trusted
/// context, and the injected grant resolver — no hidden mutable state, no wall-clock read. Layer-B
/// OS/provider confinement is proven separately (P-1); this file is layer A.
///
/// MUTATION POINTS 1–11 mark the behavioral guards. Each is proven by exactly one named test in
/// `BrokerPolicyTests`. A test that passes with a guard removed guards nothing.
public struct ActionBroker: Sendable {
  public static let invalidActionPlaceholder = "<redacted-invalid-action>"
  public static let invalidHostPlaceholder = "<redacted-invalid-host>"
  public static let invalidPathPlaceholder = "<redacted-invalid-path>"

  private static let knownActions: Set<String> = [
    "file.read", "file.write", "net.connect", "git.push", "git.merge", "git.push.force",
    "git.reset.hard", "git.branch.delete", "git.tag.delete",
  ]
  /// Non-brokered Git operations: OD-3 gates ONLY irreversible operations, so a plain push or merge
  /// runs freely and needs no authority grant.
  public static let freeGitActions: Set<String> = ["git.push", "git.merge"]

  /// The irreversible Git operations OD-3 DOES gate. Each needs an exact authority grant.
  public static let irreversibleGitActions: Set<String> = [
    "git.push.force", "git.reset.hard", "git.branch.delete", "git.tag.delete",
  ]

  /// The network action name whose host is checked against the OD-2 allowlist.
  public static let networkConnectAction = "net.connect"

  public init() {}

  public func evaluate(
    _ request: ActionRequest,
    presenting token: AuthorityToken?,
    in context: BrokerContext,
    resolvingWith resolver: GrantResolver
  ) -> BrokerDecision {
    let descriptor = Self.redactedDescriptor(for: request.target)
    let auditAction = Self.auditActionName(request.action)

    // MUTATION POINT 14: exact approval-free Git policy is classified before token validation.
    if Self.freeGitActions.contains(request.action), request.target == .none {
      return Self.accept(auditAction, "accept:approval-free-git", descriptor)
    }

    // MUTATION POINT 1: token-presence check. Drop it and a MISSING token is authorized.
    guard let token else {
      return Self.deny(.missingToken, auditAction, descriptor)
    }

    // MUTATION POINT 2: expiry check. Drop it and an EXPIRED token is authorized.
    if token.expiresAt <= context.now {
      return Self.deny(.expiredToken, auditAction, descriptor)
    }

    // MUTATION POINT 3: project check. Drop it and a token minted for ANOTHER project is honored.
    if token.projectID != context.projectID {
      return Self.deny(.wrongProject, auditAction, descriptor)
    }

    // MUTATION POINT 12: the request echoes a session ID, but only the trusted context may bind
    // authority. Drop this comparison and a token minted for another session is honored.
    if token.sessionID != context.sessionID {
      return Self.deny(.wrongSession, auditAction, descriptor)
    }

    // MUTATION POINT 4: revision check. Drop it and a stale-revision token is honored.
    if token.expectedRevision != context.currentRevision {
      return Self.deny(.revisionMismatch, auditAction, descriptor)
    }

    // MUTATION POINT 5: single-purpose replay guard. Drop it and a spent token is honored again.
    if context.consumedTokenIDs.contains(token.tokenID) {
      return Self.deny(.replayedToken, auditAction, descriptor)
    }

    guard Self.knownActions.contains(request.action) else {
      return Self.deny(.actionNotGranted, auditAction, descriptor)
    }

    // Action-specific policy. The token itself is valid past this point.
    switch Self.category(of: request.action) {
    case .freeGit:
      // OD-3 free arm: a non-brokered Git operation is authorized without a grant.
      return Self.accept(auditAction, "accept:approval-free-git", descriptor)

    case .network:
      return Self.evaluateNetwork(
        request, token: token, context: context, descriptor: descriptor, auditAction: auditAction)

    case .grantedAction:
      // Irreversible Git (and any unknown action): authorized by EXACT grant membership only.
      return Self.evaluateGrantedAction(
        request, token: token, descriptor: descriptor, auditAction: auditAction)

    case .grantedPath:
      return Self.evaluatePath(
        request, token: token, resolver: resolver, descriptor: descriptor,
        auditAction: auditAction)
    }
  }

  // MARK: - Action taxonomy

  enum ActionCategory {
    case freeGit
    case network
    case grantedAction
    case grantedPath
  }

  /// MUTATION POINT 10: the free/gated split (OD-3). Reclassify an irreversible op as `.freeGit`
  /// and the force-push escape is authorized without a grant; reclassify a free op as gated and a
  /// plain push is refused. Classification is by EXACT name — an alias like `git.push --force`
  /// matches neither the free set nor the irreversible set and falls through to `.grantedAction`,
  /// where it is refused for want of an exact grant.
  static func category(of action: String) -> ActionCategory {
    if action == networkConnectAction {
      return .network
    }
    if freeGitActions.contains(action) {
      return .freeGit
    }
    if action.hasPrefix("file.") {
      return .grantedPath
    }
    return .grantedAction
  }

  // MARK: - Sub-evaluators

  private static func evaluateNetwork(
    _ request: ActionRequest,
    token: AuthorityToken,
    context: BrokerContext,
    descriptor: String,
    auditAction: String
  ) -> BrokerDecision {
    // MUTATION POINT 15: an allowlisted host never widens a token that grants only another action.
    guard token.allowedActions.contains(request.action) else {
      return deny(.actionNotGranted, auditAction, descriptor)
    }
    guard case let .networkHost(host) = request.target else {
      return deny(.malformedTarget, auditAction, descriptor)
    }
    guard let normalizedHost = normalizedHostname(host) else {
      return deny(.malformedTarget, auditAction, invalidHostPlaceholder)
    }
    // MUTATION POINT 9: OD-2 host allowlist. Drop it and a restricted lane reaches any host.
    if !context.allowlistedHosts.contains(normalizedHost) {
      return deny(.hostNotAllowlisted, auditAction, descriptor)
    }
    return accept(auditAction, "accept:allowlisted-host", descriptor)
  }

  private static func evaluateGrantedAction(
    _ request: ActionRequest,
    token: AuthorityToken,
    descriptor: String,
    auditAction: String
  ) -> BrokerDecision {
    // MUTATION POINT 8: EXACT grant membership. Weaken to a prefix/substring match and a near-match
    // action name that merely resembles a granted action is authorized (OR-12 line 485).
    guard token.allowedActions.contains(request.action) else {
      return deny(.actionNotGranted, auditAction, descriptor)
    }
    return accept(auditAction, "accept:grant:" + auditAction, descriptor)
  }

  private static func evaluatePath(
    _ request: ActionRequest,
    token: AuthorityToken,
    resolver: GrantResolver,
    descriptor: String,
    auditAction: String
  ) -> BrokerDecision {
    // MUTATION POINT 8 (shared): EXACT grant membership for the path action.
    guard token.allowedActions.contains(request.action) else {
      return deny(.actionNotGranted, auditAction, descriptor)
    }
    guard case let .workspacePath(workspaceID, relativePath) = request.target else {
      return deny(.malformedTarget, auditAction, descriptor)
    }
    guard isWellFormedRelativePath(relativePath) else {
      return deny(.malformedTarget, auditAction, invalidPathPlaceholder)
    }
    // MUTATION POINT 6: grant-containment (widened-root) check. Drop it and a request targeting a
    // workspace the token was never granted is authorized.
    guard token.workspaceGrants.contains(workspaceID) else {
      return deny(.targetOutsideGrant, auditAction, descriptor)
    }
    do {
      // Canonical-identity resolution happens ONLY here (spec line 432). The resolved identity is
      // redacted and never widens the descriptor with an absolute root.
      // MUTATION POINT 13: the final target, not merely the workspace root, must remain contained.
      let identity = try resolver.resolveCanonicalTarget(
        workspaceID: workspaceID,
        relativePath: relativePath
      )
      guard identity.workspaceID == workspaceID, identity.isContainedByGrant else {
        return deny(.targetOutsideGrant, auditAction, descriptor)
      }
      guard !identity.hasAliasOutsideGrant else {
        return deny(.targetAliasAmbiguous, auditAction, descriptor)
      }
    } catch {
      // MUTATION POINT 11: blocked-not-rejected. Return `.rejected(...)` here instead and a merely
      // UNAVAILABLE identity store is misreported as a policy denial (Global Constraint 26 / P-2).
      return block(.grantResolverUnavailable, auditAction, descriptor)
    }
    return accept(auditAction, "accept:grant:" + auditAction, descriptor)
  }

  // MARK: - Decision constructors (every path emits an audit record — MUTATION POINT 7)

  private static func accept(
    _ action: String, _ check: String, _ descriptor: String
  ) -> BrokerDecision {
    // MUTATION POINT 7 (accept arm): drop the audit record and an allow is unexplained.
    BrokerDecision(
      verdict: .accepted,
      audit: AuditRecord(
        decision: .accepted, actionName: action, check: check, targetDescriptor: descriptor)
    )
  }

  private static func deny(
    _ reason: DenialReason, _ action: String, _ descriptor: String
  ) -> BrokerDecision {
    // MUTATION POINT 7 (deny arm): drop the audit record and a denial leaves no trail.
    BrokerDecision(
      verdict: .rejected(reason),
      audit: AuditRecord(
        decision: .rejected, actionName: action, check: "deny:" + reason.rawValue,
        targetDescriptor: descriptor)
    )
  }

  private static func block(
    _ reason: BlockedReason, _ action: String, _ descriptor: String
  ) -> BrokerDecision {
    BrokerDecision(
      verdict: .blocked(reason),
      audit: AuditRecord(
        decision: .blocked, actionName: action, check: "block:" + reason.rawValue,
        targetDescriptor: descriptor)
    )
  }

  // MARK: - Redaction helpers

  /// A workspace-relative path is well-formed when it is non-empty, is not absolute, contains no
  /// parent-directory traversal, and has no embedded NUL. Anything else is a malformed target.
  static func isWellFormedRelativePath(_ path: String) -> Bool {
    if path.isEmpty { return false }
    if path.hasPrefix("/") { return false }
    if path.contains("\0") { return false }
    if path.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) { return false }
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    return !components.contains("..")
  }

  /// Builds a redacted descriptor that never carries an absolute root (P-5). A malformed relative
  /// path is replaced with a placeholder rather than echoed.
  static func redactedDescriptor(for target: ActionTarget) -> String {
    switch target {
    case let .workspacePath(workspaceID, relativePath):
      guard isWellFormedRelativePath(relativePath) else { return invalidPathPlaceholder }
      return "workspace " + workspaceID.uuidString + "/" + relativePath
    case let .networkHost(host):
      guard let normalized = normalizedHostname(host) else { return invalidHostPlaceholder }
      return "host " + normalized
    case .none:
      return "-"
    }
  }

  static func auditActionName(_ action: String) -> String {
    knownActions.contains(action) ? action : invalidActionPlaceholder
  }

  static func normalizedHostname(_ host: String) -> String? {
    guard !host.isEmpty, host.utf8.count <= 253,
          host.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x20 && $0.value != 0x7F }),
          !host.contains(":"), !host.contains("/"), !host.contains("@"),
          !host.hasPrefix("."), !host.hasSuffix(".")
    else { return nil }
    let normalized = host.lowercased()
    let labels = normalized.split(separator: ".", omittingEmptySubsequences: false)
    guard !labels.isEmpty else { return nil }
    for label in labels {
      guard !label.isEmpty, label.count <= 63, label.first != "-", label.last != "-",
            label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") })
      else { return nil }
    }
    return normalized
  }
}
