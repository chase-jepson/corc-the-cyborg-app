import Foundation
import XCTest

@testable import MessagingPrototype
@testable import ProofHarness

/// Sub-task 5c (offline): the O-5 seeding templates are synthetic, well-formed, and carry the verbatim
/// outbox/ack protocol; the Claude permission template seeds exactly the A1-1 Stop + SessionStart
/// hooks. These are committed synthetic bytes — the real seeded copies live in scratch proof
/// workspaces outside the repo.
final class SeedingManifestTests: XCTestCase {
  private func fixturesRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures")
  }

  private func data(_ template: SeedingTemplate) throws -> Data {
    try Data(contentsOf: fixturesRoot().appendingPathComponent(template.relativePath))
  }

  // MARK: - Every template exists, is non-empty, synthetic, and hashes.

  func testAllSeedingTemplatesExistAreSyntheticAndHash() throws {
    XCTAssertEqual(SeedingManifest.templates.count, 6)
    for template in SeedingManifest.templates {
      let bytes = try data(template)
      XCTAssertFalse(bytes.isEmpty, "\(template.relativePath) must not be empty")
      // Content scan (raw text — the templates are markdown/toml/shell, not JSON): no owner home path,
      // token, account identifier, or private key.
      let text = try XCTUnwrap(String(data: bytes, encoding: .utf8))
      XCTAssertFalse(
        ProtectedValueDetector.containsProtectedValue(in: text),
        "\(template.relativePath) must be synthetic — no owner home path, token, account id, or key")
      // A stable hash is computable for the evidence manifest.
      XCTAssertEqual(SeedingManifest.sha256Hex(of: bytes).count, 64)
    }
  }

  // MARK: - The bootstrap contracts state the O-1 / O-7 protocol verbatim.

  func testBootstrapContractsCarryTheOutboxAndAckProtocol() throws {
    for role in [SeedingTemplate.Role.claudeBootstrapContract, .codexBootstrapContract] {
      let template = try XCTUnwrap(SeedingManifest.templates.first { $0.role == role })
      let text = try XCTUnwrap(String(data: try data(template), encoding: .utf8))
      XCTAssertTrue(text.contains("COMMANDOS-MSG"), "\(role) states the payload marker")
      XCTAssertTrue(text.contains(".received"), "\(role) states the O-7 received marker")
      XCTAssertTrue(text.contains(".ack.json"), "\(role) states the O-7 ack record")
      XCTAssertTrue(text.contains("recipientGeneration"), "\(role) echoes recipientGeneration")
      XCTAssertTrue(text.contains("<COMMANDOS_OUTBOX>"), "\(role) states the O-1 outbox origination")
    }
  }

  // MARK: - The Claude permission template seeds exactly the A1-1 Stop + SessionStart hooks.

  func testClaudePermissionTemplateSeedsStopAndSessionStartHooks() throws {
    let template = try XCTUnwrap(
      SeedingManifest.templates.first { $0.role == .claudePermissionAllowlist })
    let json = try JSONSerialization.jsonObject(with: try data(template)) as? [String: Any]
    let hooks = try XCTUnwrap(json?["hooks"] as? [String: Any])
    XCTAssertNotNil(hooks["Stop"], "A1-1 requires a Stop hook")
    XCTAssertNotNil(hooks["SessionStart"], "A1-1 requires a SessionStart hook (idle-first + crash reset)")

    // The allowlist permits the unattended choreography: ack/outbox writes and the O-7 hold shell tool.
    let permissions = try XCTUnwrap(json?["permissions"] as? [String: Any])
    let allow = try XCTUnwrap(permissions["allow"] as? [String])
    XCTAssertTrue(allow.contains { $0.contains("COMMANDOS_ACK_DROP") }, "ack-drop writes allowed")
    XCTAssertTrue(allow.contains { $0.contains("COMMANDOS_OUTBOX") }, "outbox writes allowed")
    XCTAssertTrue(allow.contains { $0.contains("sleep") }, "the O-7 hold shell tool is allowed")

    // O-5-analogous amendment (2026-08-21): the same-home Claude self-pair (O-1) sends via the official
    // cross-session tools UNATTENDED, so they are allowlisted and inbound is accepted. Without these the
    // sender would prompt (dontAsk) or the recipient would hold the message — the canary would hang.
    XCTAssertTrue(allow.contains("SendMessage"), "cross-session SendMessage allowed (O-1 sender)")
    XCTAssertTrue(allow.contains("ListAgents"), "cross-session ListAgents allowed (peer discovery)")
    XCTAssertEqual(
      json?["crossSessionInbound"] as? String, "accept",
      "the recipient accepts inbound peer messages unattended (docs: cross-session-messaging)")

    // FENCE-SEMANTICS (spare8, 2026-08-22, LIVE-PROBED — the CLI's own warning is ground truth; this
    // supersedes commit 2e975b4). File writes are gated ONLY by Edit(path) rules — an Edit(path) rule
    // covers Write/Edit/MultiEdit INCLUDING creating a new file; Write(path) rules are IGNORED by file
    // permission checks (so none is listed). CRITICAL: the path must be filesystem-ABSOLUTE, which needs a
    // DOUBLE leading slash — a single slash anchors at the project root and matches nothing. The template
    // rule is Edit(/<PLACEHOLDER>/**); the placeholder expands to an absolute path so the seeded rule
    // becomes a double-slash //abs form — the correct filesystem-absolute anchor. (The single-slash anchor
    // was the real bug behind the blocked live Claude cells; the negative-control probe confirmed the fence
    // still holds.)
    XCTAssertTrue(
      allow.contains("Edit(/<COMMANDOS_ACK_DROP>/**)"),
      "ack-drop uses Edit(/<placeholder>) → //absolute after seeding (creates .received/.ack.json, O-7)")
    XCTAssertTrue(
      allow.contains("Edit(/<COMMANDOS_OUTBOX>/**)"),
      "outbox uses Edit(/<placeholder>) → //absolute after seeding (sender origination, O-1)")
    XCTAssertFalse(
      allow.contains { $0.hasPrefix("Write(") },
      "no Write(path) rule — file permission checks ignore Write(); Edit(path) covers file creation/writes")
    // dontAsk is the fence: every tool not explicitly allowed is auto-denied. A broad deny is NOT used —
    // precedence is deny>ask>allow (deny always wins, specificity does not override), so a catch-all
    // Edit(//**) deny would block the allowed ack-drop/outbox writes, and Read(//**) the allowed inbox read.
    XCTAssertEqual(
      permissions["defaultMode"] as? String, "dontAsk",
      "recipient runs in dontAsk — the allow-list is the fence, no broad deny needed")
    let deny = permissions["deny"] as? [String] ?? []
    XCTAssertFalse(
      deny.contains { $0.contains("//**") },
      "no catch-all deny (deny-wins would block the allowed writes/reads — the old Write(//**) was theater)")
  }

  // MARK: - B2 gate i: the cross-sender template is outbox-only (no messaging tools, no inbound, no hooks).

  func testClaudeCrossSenderTemplateIsOutboxOnlyWithoutMessagingTools() throws {
    let template = try XCTUnwrap(
      SeedingManifest.templates.first { $0.role == .claudeCrossSenderAllowlist })
    let json = try JSONSerialization.jsonObject(with: try data(template)) as? [String: Any]
    let permissions = try XCTUnwrap(json?["permissions"] as? [String: Any])
    XCTAssertEqual(
      permissions["defaultMode"] as? String, "dontAsk",
      "dontAsk allow-list-only makes the omission of SendMessage/ListAgents a hard deny")
    let allow = try XCTUnwrap(permissions["allow"] as? [String])
    // Outbox write is the SOLE capability (uses the //abs Edit form after seeding, like the recipient).
    XCTAssertEqual(allow, ["Edit(/<COMMANDOS_OUTBOX>/**)"], "cross sender is outbox-only")
    XCTAssertFalse(allow.contains("SendMessage"), "cross sender must NOT allow SendMessage (harness routes)")
    XCTAssertFalse(allow.contains("ListAgents"), "cross sender must NOT allow ListAgents (harness routes)")
    // A cross sender never receives, so it needs no inbound acceptance and no ack-drop/inbox rules.
    XCTAssertNil(json?["crossSessionInbound"], "cross sender never receives — no inbound acceptance")
    XCTAssertFalse(allow.contains { $0.contains("COMMANDOS_ACK_DROP") }, "no ack-drop rule (never acks)")
    // The harness never observes a pure originator's safe boundary, so no hooks are seeded.
    XCTAssertNil(json?["hooks"], "no hooks — the harness never observes a pure originator's boundary")
  }

  // MARK: - The Codex config template uses the REAL, doctor-verified schema (no invented keys).

  func testCodexConfigTemplateUsesRealSandboxSchema() throws {
    let template = try XCTUnwrap(SeedingManifest.templates.first { $0.role == .codexApprovalConfig })
    let text = try XCTUnwrap(String(data: try data(template), encoding: .utf8))
    // Real top-level keys (verified with `codex doctor`: "config.toml parse ok"): the earlier invented
    // [model]/[sandbox]/[approval]/harness_auto_approve keys did NOT parse and are gone.
    XCTAssertTrue(text.contains("sandbox_mode = \"workspace-write\""), "real top-level sandbox_mode")
    XCTAssertTrue(text.contains("approval_policy = "), "real top-level approval_policy")
    XCTAssertTrue(text.contains("[sandbox_workspace_write]"), "real sandbox table")
    XCTAssertTrue(text.contains("network_access = false"), "no network access in the proof sandbox")
    XCTAssertTrue(text.contains("writable_roots"), "writes confined to the proof drop paths")
    XCTAssertTrue(text.contains("COMMANDOS_ACK_DROP"), "ack-drop is a writable root")
    XCTAssertFalse(text.contains("harness_auto_approve"), "no invented keys")
    XCTAssertFalse(text.contains("[approval]"), "no invented [approval] table")
    XCTAssertFalse(text.contains("[model]"), "no invented [model] table")
  }
}
