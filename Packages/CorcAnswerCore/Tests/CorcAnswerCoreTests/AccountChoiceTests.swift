import Foundation
import SessionAllocation
import XCTest

@testable import CorcAnswerCore
@_spi(CorcAnswer) @testable import PlaybookRunner

/// Item 1 (plan §4.5, SHOULD-4): which account answers, for every readiness of both providers; and
/// the chosen account's home in the call's environment.
final class AccountChoiceTests: XCTestCase {
  private func account(
    _ provider: Provider, _ readiness: AccountReadiness, workspace: Workspace = .personal,
    limit: CorcLimitReading = .belowLimit
  ) -> CorcAccount {
    CorcAccount(
      subscription: Subscription(provider: provider, workspace: workspace),
      executablePath: "/private/tmp/corc-choice/bin/\(provider.rawValue)",
      configHome: "/private/tmp/corc-choice/\(provider.rawValue)-\(workspace.rawValue)", readiness: readiness,
      limit: limit)
  }

  /// One row per Claude readiness × Codex readiness: a ready Claude account wins; else a ready Codex
  /// one; an unknown one gets its try only after every ready one, Claude first; the rest never.
  func testTheChoiceTableForBothProviders() {
    let notCalled: [AccountReadiness] = [.signedOut, .noSubscriptionSignIn, .noAccount, .notInstalled]
    for claude in AccountReadiness.allCases {
      for codex in AccountReadiness.allCases {
        let accounts = [account(.claude, claude), account(.codex, codex)]
        let choice = CorcAccountChoice.choose(accounts, isCodexOpen: true)
        let expected: CorcAccountChoice
        if claude == .ready {
          expected = .claude(accounts[0])
        } else if codex == .ready {
          expected = .codex(accounts[1])
        } else if claude == .unknown {
          expected = .claude(accounts[0])
        } else if codex == .unknown {
          expected = .codex(accounts[1])
        } else {
          XCTAssertTrue(notCalled.contains(claude) && notCalled.contains(codex))
          expected = .none(.noModel)
        }
        XCTAssertEqual(choice, expected, "Claude \(claude), Codex \(codex)")
      }
    }
  }

  /// ⟲ The account's own limit: a ready account at its limit is passed over, for the next ready one of
  /// the same provider, then the other provider; with every account at its limit, nobody is called.
  func testAnAccountAtItsOwnLimitIsPassedOver() {
    let full = account(.claude, .ready, limit: .atLimit)
    let work = account(.claude, .ready, workspace: .work)
    let codex = account(.codex, .ready)
    XCTAssertEqual(CorcAccountChoice.choose([full, work, codex], isCodexOpen: true), .claude(work))
    XCTAssertEqual(CorcAccountChoice.choose([full, codex], isCodexOpen: true), .codex(codex))
    let codexFull = account(.codex, .ready, limit: .atLimit)
    XCTAssertEqual(CorcAccountChoice.choose([full, codexFull], isCodexOpen: true), .none(.atLimit))
    XCTAssertEqual(CorcAccountChoice.choose([full], isCodexOpen: false), .none(.atLimit))
    XCTAssertEqual(CorcAccountChoice.choose([full, codexFull], isCodexOpen: false), .none(.atLimit))
    let unknownLimit = account(.claude, .ready, limit: .unknown)
    XCTAssertEqual(CorcAccountChoice.choose([unknownLimit, codex], isCodexOpen: true), .claude(unknownLimit))
  }

  /// The first account in the App's order wins among equals (`AgentToolchain.accounts`: personal first).
  func testTheFirstEqualAccountWins() {
    let personal = account(.claude, .ready)
    let work = account(.claude, .ready, workspace: .work)
    XCTAssertEqual(CorcAccountChoice.choose([personal, work], isCodexOpen: true), .claude(personal))
    XCTAssertEqual(CorcAccountChoice.choose([work, personal], isCodexOpen: true), .claude(work))
  }

  /// ⟲ While the audit gate keeps Corc's Codex leg off, no Codex account is picked; a Claude account
  /// whose readiness is unknown still gets its try, and with none the lookup says Codex is off for
  /// answers (not "no model", not the version words).
  func testAClosedGateSkipsCodex() {
    let codex = account(.codex, .ready)
    XCTAssertEqual(CorcAccountChoice.choose([codex], isCodexOpen: false), .none(.codexOff))
    let claudeFull = account(.claude, .ready, limit: .atLimit)
    XCTAssertEqual(CorcAccountChoice.choose([claudeFull, codex], isCodexOpen: false), .none(.codexOff))
    let unknown = account(.claude, .unknown)
    XCTAssertEqual(CorcAccountChoice.choose([unknown, codex], isCodexOpen: false), .claude(unknown))
    let signedOut = account(.codex, .signedOut)
    XCTAssertEqual(CorcAccountChoice.choose([signedOut], isCodexOpen: false), .none(.noModel))
  }

  /// ⟲ The chosen account's home: a non-default Claude account gets its `CLAUDE_CONFIG_DIR`, the
  /// default one none (it would read as signed out), and no inherited one survives; the billing
  /// variables go.
  func testTheChosenClaudeHomeIsInTheEnvironment() throws {
    let work = CorcWorkFolder.Prepared(
      work: URL(fileURLWithPath: "/private/tmp/corc-choice/data/corc/work"),
      reportFile: URL(fileURLWithPath: "/private/tmp/corc-choice/data/corc/reply/agent-report.txt"),
      gitCeiling: "/private/tmp/corc-choice/data/corc")
    let places = CorcPlaces(
      dataFolder: URL(fileURLWithPath: "/private/tmp/corc-choice/data"), homeFolder: URL(fileURLWithPath: "/private/tmp/corc-choice/home"),
      openProjectFolders: [], defaultClaudeConfigHome: "/private/tmp/corc-choice/claude-personal",
      baseEnvironment: [
        "HOME": "/private/tmp/corc-choice/home", "PATH": "/usr/bin:/bin", "CLAUDE_CONFIG_DIR": "/private/tmp/other",
        "ANTHROPIC_API_KEY": "dummy", "CLAUDE_CODE_USE_BEDROCK": "1", "OPENAI_API_KEY": "dummy",
      ])
    let other = try CorcClaudeLeg.environment(for: account(.claude, .ready, workspace: .work), places: places, work: work)
    XCTAssertEqual(other["CLAUDE_CONFIG_DIR"], "/private/tmp/corc-choice/claude-work")
    let main = try CorcClaudeLeg.environment(for: account(.claude, .ready), places: places, work: work)
    XCTAssertNil(main["CLAUDE_CONFIG_DIR"])
    for environment in [other, main] {
      for name in ["ANTHROPIC_API_KEY", "CLAUDE_CODE_USE_BEDROCK", "OPENAI_API_KEY"] {
        XCTAssertNil(environment[name], name)
      }
      XCTAssertEqual(environment["CLAUDE_CODE_DISABLE_AUTO_MEMORY"], "1")
      XCTAssertEqual(environment["PWD"], work.work.path)
      XCTAssertEqual(environment["GIT_CEILING_DIRECTORIES"], "/private/tmp/corc-choice/data/corc")
      XCTAssertNil(environment[AuditEnvironment.runTagVariable])
    }
  }
}
