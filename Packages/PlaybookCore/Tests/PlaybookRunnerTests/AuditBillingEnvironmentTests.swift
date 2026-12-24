import Foundation
import OrchestrationCore
import PlaybookRunner
import XCTest

/// PP2a item 3 (G5, A10): an audit drops every name the usage probes drop. Its own strip is the
/// wider one (whole `ANTHROPIC_` / `OPENAI_` families), and it must never fall behind
/// `BillingEnvironment` when that list grows.
final class AuditBillingEnvironmentTests: XCTestCase {
  private let home = "/private/tmp/commandos-test/home"
  private let copy = URL(fileURLWithPath: "/private/tmp/commandos-test/repo.worktrees/playbook-security")

  /// ⟲ A dummy value under each billing name is absent from the audit's environment and from the
  /// stripped base a Codex audit will build on (A10).
  func testAnAuditDropsEveryBillingName() throws {
    XCTAssertFalse(BillingEnvironment.names.isEmpty)
    let base = Dictionary(uniqueKeysWithValues: BillingEnvironment.names.map { ($0, "dummy-not-a-key") })
      .merging(["HOME": home]) { kept, _ in kept }
    let audit = try AuditEnvironment.claude(
      base: base, configHome: "/private/tmp/commandos-test/work-claude", defaultConfigHome: nil, launchDirectory: copy)
    let stripped = AuditEnvironment.stripped(base)
    for name in BillingEnvironment.names.sorted() {
      XCTAssertNil(audit[name], name)
      XCTAssertNil(stripped[name], name)
    }
    XCTAssertEqual(audit["HOME"], home)
  }
}
