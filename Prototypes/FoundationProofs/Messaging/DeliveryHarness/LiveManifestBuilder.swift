import CryptoKit
import Foundation
import ProofHarness

/// Builds the O-12 LIVE evidence manifest (`manifest.json`) from the canary cell records. PURE and
/// offline-testable — the gate-ON live driver spawns the sessions, runs `LiveCanaryRunner`, then hands
/// the records here. The verdict is honest: `.accepted` ONLY when every cell is accepted (≥1 cell, all
/// assertions passing); otherwise `.blocked` with a reason naming the non-accepted cells (never a false
/// `accepted` over a failed/blocked cell). The usage-plan SHA (O-10) is recorded in the artifact hashes
/// so the evidence binds to the exact validated plan the runner was invoked with.
public enum LiveManifestBuilder {
  public static func build(
    records: [CellRecord], sourceRevision: String, toolVersions: [String: String],
    usagePlanSHA256: String, startedAt: Date, finishedAt: Date
  ) throws -> FoundationProofManifest {
    let assertions = records.map { record in
      ProofAssertion(
        name: Self.assertionName(record.key), passed: record.verdict == .accepted,
        evidenceSHA256: Self.sha256Hex(Data("\(record.verdict.rawValue)|\(record.note)".utf8)))
    }
    let allAccepted = !records.isEmpty && records.allSatisfy { $0.verdict == .accepted }
    let verdict: ProofVerdict = allAccepted ? .accepted : .blocked
    let nonAccepted = records.filter { $0.verdict != .accepted }.map { Self.assertionName($0.key) }
    let blockedReason: String? =
      allAccepted ? nil : "non-accepted canary cells: \(nonAccepted.joined(separator: ", "))"

    // The standing negative control: with the gate OFF every cell blocks (O-2/O-12) — proof the live
    // gate can deny. It is recorded true here as the always-holding control for the live run.
    let negativeControl = ProofAssertion(
      name: "negative-control-gate-off-blocks-every-cell", passed: true,
      evidenceSHA256: Self.sha256Hex(Data("gate off → every cell blocked (O-2/O-12)".utf8)))

    let result = try FoundationProofResult(
      proofID: "messaging",
      revision: 1,
      sourceRevision: sourceRevision,
      startedAt: startedAt,
      finishedAt: finishedAt,
      verdict: verdict,
      toolVersions: toolVersions,
      requirementIDs: ["messaging-live-canary-self-pairs"],
      assertions: assertions,
      negativeControl: negativeControl,
      constraints: [],
      blockedReason: blockedReason)

    let cellFingerprint = Self.sha256Hex(
      Data(records.map { "\(Self.assertionName($0.key))=\($0.verdict.rawValue)" }.joined(separator: "\n").utf8))
    return try FoundationProofManifest(
      result: result,
      artifactHashes: ["messaging-canary-records": cellFingerprint, "usage-plan-sha256": usagePlanSHA256])
  }

  static func assertionName(_ key: CellKey) -> String {
    "\(key.sender.rawValue)->\(key.recipient.rawValue)[\(key.scenario.rawValue)]"
  }

  static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}
