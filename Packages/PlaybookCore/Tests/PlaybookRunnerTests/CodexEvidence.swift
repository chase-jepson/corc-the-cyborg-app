import Foundation
import XCTest

/// PB0's, PP0's and PP9's retained Codex evidence (`docs/evidence/playbooks/codex/`,
/// `docs/evidence/provider-parity/`, `docs/evidence/codex-audit-fence/`, redacted): what codex-cli
/// 0.157.1 actually printed and accepted.
enum CodexEvidence {
  static let pb0Runs = "docs/evidence/playbooks/codex"
  static let pp9Runs = "docs/evidence/codex-audit-fence"

  /// The `--json` lines of one run (PB0's unless `folder` says otherwise), in order.
  static func lines(_ name: String, in folder: String = pb0Runs) throws -> [Data] {
    let url = PB0Evidence.repositoryRoot.appendingPathComponent("\(folder)/\(name)")
    let text = try String(contentsOf: url, encoding: .utf8)
    return text.split(separator: "\n", omittingEmptySubsequences: true).map { Data($0.utf8) }
  }

  /// One PP0 `exec` argv (after the executable), with its placeholders as recorded.
  static func provedArgv(_ run: String) throws -> [String] {
    let url = PB0Evidence.repositoryRoot.appendingPathComponent(
      "docs/evidence/provider-parity/c1a-exec-config-acceptance.json")
    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let runs = try XCTUnwrap(object["runs"] as? [String: Any])
    let entry = try XCTUnwrap(runs[run] as? [String: Any], run)
    return try XCTUnwrap(entry["argv"] as? [String], run)
  }

  static func line(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object)
  }

  /// One cell of PP9 D3's headless skills check (`docs/evidence/codex-audit-fence/d3-skills-check.json`):
  /// `group` is `prompt_inputs` or `exec_requests`.
  static func skillsCheck(_ group: String, _ cell: String) throws -> [String: Any] {
    let url = PB0Evidence.repositoryRoot.appendingPathComponent("docs/evidence/codex-audit-fence/d3-skills-check.json")
    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let cells = try XCTUnwrap(object[group] as? [String: Any], group)
    return try XCTUnwrap(cells[cell] as? [String: Any], cell)
  }

  /// PP9.1's `wait_agent` items as the stand-in run printed them
  /// (`docs/evidence/codex-audit-fence-gaps/wait-and-spawn-shapes.json`): lossy projections, each with
  /// its event type under `event` and no id.
  static func pp91WaitAgentItems() throws -> [[String: Any]] {
    let url = PB0Evidence.repositoryRoot.appendingPathComponent(
      "docs/evidence/codex-audit-fence-gaps/wait-and-spawn-shapes.json")
    let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let spawn = try XCTUnwrap(object["spawn_agent"] as? [String: Any])
    let lines = try XCTUnwrap(spawn["wait_agent_item"] as? [String])
    return try lines.map { try XCTUnwrap(try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
      .filter { $0["type"] as? String == "collab_tool_call" }
  }
}
