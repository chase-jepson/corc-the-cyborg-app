import Foundation

/// The explicit authority token a restricted CommandOS session must present for a consequential
/// action (spec Task 6, line 401 + the binding contract quoted in the scoping plan).
///
/// The stored-property contract is byte-exact with the spec snippet: the same field names, types,
/// optionality, and order under the repo's 2-space convention. `workspaceGrants` are OPAQUE UUIDs —
/// they resolve to canonical file identities (device/inode or a security-scoped file reference)
/// ONLY inside the `ActionBroker` boundary (spec line 432). An absolute root MUST NEVER appear in a
/// token, a domain event, a provider prompt, or a retained report (spec line 432). The memberwise
/// initializer is `public` so the broker and its proof tests can construct tokens across the module
/// boundary.
public struct AuthorityToken: Codable, Sendable, Equatable {
  public let tokenID: UUID
  public let projectID: UUID
  public let sessionID: UUID
  public let allowedActions: Set<String>
  public let workspaceGrants: Set<UUID>
  public let expectedRevision: UInt64
  public let expiresAt: Date

  public init(
    tokenID: UUID,
    projectID: UUID,
    sessionID: UUID,
    allowedActions: Set<String>,
    workspaceGrants: Set<UUID>,
    expectedRevision: UInt64,
    expiresAt: Date
  ) {
    self.tokenID = tokenID
    self.projectID = projectID
    self.sessionID = sessionID
    self.allowedActions = allowedActions
    self.workspaceGrants = workspaceGrants
    self.expectedRevision = expectedRevision
    self.expiresAt = expiresAt
  }
}
