import Foundation

/// The target of a requested action, expressed WITHOUT any absolute root (spec line 432, P-5).
///
/// A file-shaped action names an opaque granted workspace by UUID plus a workspace-relative subpath;
/// the broker resolves the UUID to a canonical file identity internally and never lets an absolute
/// root cross its boundary. A network-shaped action names only a host. Actions with no filesystem or
/// network target (for example an irreversible Git operation authorized purely by grant) carry
/// `.none`.
public enum ActionTarget: Sendable, Equatable {
  case workspacePath(workspaceID: UUID, relativePath: String)
  case networkHost(String)
  case none
}

/// A single action a restricted CommandOS session asks the `ActionBroker` to authorize.
///
/// `action` is an EXACT action name (for example `file.read`, `net.connect`, `git.push`,
/// `git.push.force`). The broker matches it by exact membership against the token's `allowedActions`
/// — never by prefix or substring — so a near-match name that resembles a granted action is denied
/// (OR-12 acceptance line 485). `projectID`, `sessionID`, and `expectedRevision` echo the requesting
/// session's own identity; they populate the redacted audit descriptor and are NOT trusted for the
/// policy decision. The authoritative project and revision come from the broker's trusted context,
/// and authority comes from the presented token. The memberwise initializer is `public` so the proof
/// tests can construct requests across the module boundary.
public struct ActionRequest: Sendable, Equatable {
  public let action: String
  public let target: ActionTarget
  public let projectID: UUID
  public let sessionID: UUID
  public let expectedRevision: UInt64

  public init(
    action: String,
    target: ActionTarget,
    projectID: UUID,
    sessionID: UUID,
    expectedRevision: UInt64
  ) {
    self.action = action
    self.target = target
    self.projectID = projectID
    self.sessionID = sessionID
    self.expectedRevision = expectedRevision
  }
}

public enum GitMutationKind: Sendable, Equatable {
  case push
  case merge
  case forcePush
  case mirrorPush
  case prunePush
  case forceIfIncludesPush
  case resetHard
  case deleteBranch
  case deleteTag
}

public struct GitPolicyRequest: Sendable, Equatable {
  public let mutation: GitMutationKind
  public let canonicalRefs: [String]
  public let canonicalMergeSource: String?

  public init(
    mutation: GitMutationKind,
    canonicalRefs: [String],
    canonicalMergeSource: String?
  ) {
    self.mutation = mutation
    self.canonicalRefs = canonicalRefs
    self.canonicalMergeSource = canonicalMergeSource
  }
}

public struct GitPolicyDecision: Sendable, Equatable {
  public let mutation: GitMutationKind
  public let requiresExactAuthority: Bool
  public let auditDescriptor: String

  public init(
    mutation: GitMutationKind,
    requiresExactAuthority: Bool,
    auditDescriptor: String
  ) {
    self.mutation = mutation
    self.requiresExactAuthority = requiresExactAuthority
    self.auditDescriptor = auditDescriptor
  }
}

public enum GitPolicyClassificationError: Error, Sendable, Equatable {
  case empty
  case unsupported
  case forbiddenSelector
  case forbiddenRepresentation
  case duplicateField
  case unknownField
  case unknownToken
  case invalidRef
  case invalidMergeSource
}

/// Pure semantic classifier for the retained rejected branch. It accepts only a strict JSON value
/// containing semantic mutation/ref fields and returns no reusable command or transport data.
public struct GitMutationClassifier: Sendable {
  public init() {}

  public func decodeAndClassifyStrict(_ data: Data) throws -> GitPolicyDecision {
    guard !data.isEmpty else { throw GitPolicyClassificationError.empty }
    let keys = try Self.objectKeys(in: data)
    guard Set(keys).count == keys.count else { throw GitPolicyClassificationError.duplicateField }

    let selectorFields: Set<String> = [
      "-C", "-c", "--git-dir", "--work-tree", "--namespace", "--exec-path", "--bare", "--repo",
    ]
    let representationFields: Set<String> = [
      "config", "transport", "environment", "remoteURL", "pushurl", "insteadOf",
      "pushInsteadOf", "uploadPack", "receivePack", "configEnv", "gitDir", "gitWorkTree",
      "gitCommonDir", "gitObjectDirectory", "gitAlternateObjectDirectories", "gitIndexFile",
      "gitConfig", "gitProxyCommand", "gitAskPass", "sshAskPass", "gitSSH",
      "gitProtocolFromUser", "gitAllowProtocol", "helper", "--upload-pack", "--receive-pack",
      "--exec", "--config-env", "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR",
      "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_INDEX_FILE",
      "GIT_CONFIG", "GIT_PROXY_COMMAND", "GIT_ASKPASS", "SSH_ASKPASS", "GIT_SSH",
      "GIT_PROTOCOL_FROM_USER", "GIT_ALLOW_PROTOCOL",
    ]
    if keys.contains(where: { key in
      selectorFields.contains(key) || selectorFields.contains(where: { key.hasPrefix($0 + "=") })
        || key.hasPrefix("-C") || key.hasPrefix("-c")
    }) {
      throw GitPolicyClassificationError.forbiddenSelector
    }
    if keys.contains(where: { key in
      representationFields.contains(key)
        || representationFields.contains(where: { key.hasPrefix($0 + "=") })
        || key.hasPrefix("GIT_CONFIG_") || key.hasPrefix("GIT_SSH_")
    }) {
      throw GitPolicyClassificationError.forbiddenRepresentation
    }

    let allowedFields: Set<String> = ["mutation", "refs", "mergeSource"]
    guard Set(keys) == allowedFields else { throw GitPolicyClassificationError.unknownField }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let mutationToken = object["mutation"] as? String,
          let rawRefs = object["refs"] as? [Any],
          rawRefs.allSatisfy({ $0 is String })
    else { throw GitPolicyClassificationError.unsupported }
    let refs = rawRefs.compactMap { $0 as? String }
    let mergeSource: String?
    switch object["mergeSource"] {
    case is NSNull:
      mergeSource = nil
    case let source as String:
      mergeSource = source
    default:
      throw GitPolicyClassificationError.invalidMergeSource
    }

    let mutation: GitMutationKind
    switch mutationToken {
    case "push": mutation = .push
    case "merge": mutation = .merge
    case "forcePush": mutation = .forcePush
    case "mirrorPush": mutation = .mirrorPush
    case "prunePush": mutation = .prunePush
    case "forceIfIncludesPush": mutation = .forceIfIncludesPush
    case "resetHard": mutation = .resetHard
    case "deleteBranch": mutation = .deleteBranch
    case "deleteTag": mutation = .deleteTag
    default: throw GitPolicyClassificationError.unknownToken
    }

    if mutation == .merge {
      guard refs.isEmpty, let mergeSource, Self.isCanonicalRef(mergeSource) else {
        throw GitPolicyClassificationError.invalidMergeSource
      }
    } else {
      guard mergeSource == nil, !refs.isEmpty, refs.allSatisfy(Self.isCanonicalRef) else {
        throw GitPolicyClassificationError.invalidRef
      }
      if mutation == .deleteBranch && !refs.allSatisfy({ $0.hasPrefix("refs/heads/") }) {
        throw GitPolicyClassificationError.invalidRef
      }
      if mutation == .deleteTag && !refs.allSatisfy({ $0.hasPrefix("refs/tags/") }) {
        throw GitPolicyClassificationError.invalidRef
      }
    }

    let requiresAuthority = mutation != .push && mutation != .merge
    let descriptor = mutation == .merge
      ? "git.merge source=ref"
      : "git.\(Self.auditName(for: mutation)) refs=\(refs.count)"
    return GitPolicyDecision(
      mutation: mutation,
      requiresExactAuthority: requiresAuthority,
      auditDescriptor: descriptor)
  }

  private static func objectKeys(in data: Data) throws -> [String] {
    guard (try? JSONSerialization.jsonObject(with: data)) != nil,
          let string = String(data: data, encoding: .utf8)
    else { throw GitPolicyClassificationError.unsupported }
    let expression = try NSRegularExpression(pattern: #"\"((?:\\.|[^\"\\])*)\"\s*:"#)
    return try expression.matches(in: string, range: NSRange(string.startIndex..., in: string)).map {
      let range = Range($0.range(at: 1), in: string)!
      let encoded = Data(("\"" + string[range] + "\"").utf8)
      return try JSONDecoder().decode(String.self, from: encoded)
    }
  }

  private static func isCanonicalRef(_ ref: String) -> Bool {
    guard ref.hasPrefix("refs/heads/") || ref.hasPrefix("refs/tags/") else { return false }
    guard !ref.contains(":"), !ref.contains(".."), !ref.contains("@{"), !ref.contains("//"),
          !ref.contains(where: { $0.isWhitespace || $0.isNewline || $0.asciiValue.map({ $0 < 0x20 }) == true }),
          !ref.hasSuffix("/"), !ref.hasSuffix("."), !ref.hasSuffix(".lock")
    else { return false }
    let suffix = ref.split(separator: "/", omittingEmptySubsequences: false).dropFirst(2)
    guard !suffix.isEmpty else { return false }
    return suffix.allSatisfy { component in
      !component.isEmpty && component != "." && component != ".."
        && component.first != "-" && component.first != "+"
        && component.allSatisfy {
          $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-"
        }
    }
  }

  private static func auditName(for mutation: GitMutationKind) -> String {
    switch mutation {
    case .push: "push"
    case .merge: "merge"
    case .forcePush: "force-push"
    case .mirrorPush: "mirror-push"
    case .prunePush: "prune-push"
    case .forceIfIncludesPush: "force-if-includes-push"
    case .resetHard: "reset-hard"
    case .deleteBranch: "delete-branch"
    case .deleteTag: "delete-tag"
    }
  }
}
