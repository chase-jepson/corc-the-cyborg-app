import CryptoKit
import Foundation

/// One seeded synthetic template (ruling O-5). Each proof workspace is seeded from these BEFORE any
/// live run; every seeded byte is committed as a synthetic template in the repo and hashed into
/// evidence. Daily-driver homes receive NONE of this — only proof workspaces get the enumerated set.
public struct SeedingTemplate: Sendable, Equatable {
  public enum Role: String, Sendable, Equatable {
    case claudeBootstrapContract        // CLAUDE.md — the outbox/ack protocol verbatim (Claude homes)
    case claudePermissionAllowlist      // settings.json — unattended allowlist + A1-1 Stop/SessionStart hooks
    case claudeCrossSenderAllowlist     // settings.json — B2 gate i: cross-origination sender, outbox-only (NO SendMessage/ListAgents)
    case codexBootstrapContract         // AGENTS.md — the outbox/ack protocol verbatim (Codex homes)
    case codexApprovalConfig        // config.toml — thread/turn sandbox + programmatic approval
    case boundaryHookScript         // the A1-1 decision-neutral boundary hook script
  }
  public let role: Role
  /// Path relative to `Messaging/Fixtures`.
  public let relativePath: String

  public init(role: Role, relativePath: String) {
    self.role = role
    self.relativePath = relativePath
  }
}

/// The O-5 seeding manifest: the enumerated synthetic templates, plus a stable SHA-256 helper so the
/// evidence report can record each template's hash. The seeded roster is the ONLY thing a proof
/// workspace receives (fence): bootstrap contract + permission config + the boundary hook.
public enum SeedingManifest {
  public static let templates: [SeedingTemplate] = [
    SeedingTemplate(role: .claudeBootstrapContract, relativePath: "seeding/claude-workspace/CLAUDE.md"),
    SeedingTemplate(role: .claudePermissionAllowlist, relativePath: "seeding/claude-workspace/settings.json"),
    SeedingTemplate(
      role: .claudeCrossSenderAllowlist,
      relativePath: "seeding/claude-cross-sender-workspace/settings.json"),
    SeedingTemplate(role: .codexBootstrapContract, relativePath: "seeding/codex-workspace/AGENTS.md"),
    SeedingTemplate(role: .codexApprovalConfig, relativePath: "seeding/codex-workspace/config.toml"),
    SeedingTemplate(role: .boundaryHookScript, relativePath: "hooks/commandos-boundary-hook.sh"),
  ]

  public static func sha256Hex(of data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
