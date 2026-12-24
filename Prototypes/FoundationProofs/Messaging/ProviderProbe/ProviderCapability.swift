import Foundation

/// How well-documented a provider surface is on the execution date. Only `stable` (with a citation)
/// may carry the spec-396 production verdict for a required direction; `preview`/`experimental`
/// cannot (ruling O-4), and `undocumented` is recorded but never exercised live (ruling R3).
public enum DocumentationStatus: String, Codable, Sendable, Equatable {
  case stable
  case preview
  case experimental
  case undocumented
}

/// The production-eligibility classification of a mechanism for the spec-396 gate (rulings O-3/O-4).
public enum ProductionEligibility: String, Codable, Sendable, Equatable {
  /// Carries the spec-396 verdict: a documented-stable direct surface, or `safePointPromptInjection`
  /// over CommandOS's own Session-Host PTY (O-3 — no provider API consumed).
  case productionEligible
  /// Documented but preview/experimental — probe-and-classify only, cannot carry the verdict (O-4).
  case previewOnly
  /// The document fallback: labeled degraded, proven never to satisfy the live gate (spec line 394).
  case degradedFallbackOnly
  /// Not usable for live delivery on the execution date.
  case ineligible
}

/// One provider control surface, classified for the messaging matrix. Capabilities are
/// provider-specific by construction (spec line 364) — the model never pretends both providers share
/// one transport. Each records its documentation status + citation, authentication boundary,
/// account-isolation constraint, production eligibility, and whether the execution-date probe
/// actually observed the surface present.
public struct ProviderCapability: Codable, Sendable, Equatable {
  public let provider: String
  public let mechanism: DeliveryMechanism
  public let surface: String
  public let documentationStatus: DocumentationStatus
  public let documentationCitation: String
  public let authenticationBoundary: String
  public let accountIsolationConstraint: String
  public let productionEligibility: ProductionEligibility
  /// Whether the surface is confirmed present on the execution date. For provider-CLI surfaces this
  /// is derived from the live probe (a method in the generated schema, a help flag, a subcommand). A
  /// few CommandOS-owned rows (e.g. the Session-Host PTY mechanism) carry `true` from a CITED PRIOR
  /// proof (Task 4) rather than a live help flag — the citation, not this flag, is the evidence. A
  /// documented-but-unconfirmed provider surface is `false` and cannot be treated as supported.
  public let runtimeObserved: Bool

  public init(
    provider: String,
    mechanism: DeliveryMechanism,
    surface: String,
    documentationStatus: DocumentationStatus,
    documentationCitation: String,
    authenticationBoundary: String,
    accountIsolationConstraint: String,
    productionEligibility: ProductionEligibility,
    runtimeObserved: Bool
  ) {
    self.provider = provider
    self.mechanism = mechanism
    self.surface = surface
    self.documentationStatus = documentationStatus
    self.documentationCitation = documentationCitation
    self.authenticationBoundary = authenticationBoundary
    self.accountIsolationConstraint = accountIsolationConstraint
    self.productionEligibility = productionEligibility
    self.runtimeObserved = runtimeObserved
  }

  /// A capability is well-formed only if a non-`undocumented` status carries a real citation, and a
  /// `productionEligible` mechanism is documented `stable` (a preview/experimental surface may not be
  /// labeled production-eligible — O-4). This is the labeling invariant 5b mutation 6 attacks.
  public var isWellFormed: Bool {
    if documentationStatus != .undocumented && documentationCitation.isEmpty {
      return false
    }
    if productionEligibility == .productionEligible && documentationStatus != .stable {
      return false
    }
    return true
  }
}
