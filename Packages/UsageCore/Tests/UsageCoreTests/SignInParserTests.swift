import SessionAllocation
import XCTest
@testable import UsageCore

/// PP5 — the sign-in parsers on PP0's runs (`Fixtures/signin/`, shape-only copies of
/// docs/evidence/provider-parity/): signed in, signed out, API key only, and anything unclear.
final class SignInParserTests: XCTestCase {
  private struct ClaudeRun: Decodable {
    let exit: Int32
    let stdout: [String: JSONValue]
  }

  private struct CodexRun: Decodable {
    let exit: Int32
    let stdout: String
    let stderr: String
  }

  private struct Runs<Run: Decodable>: Decodable {
    let runs: [String: Run]
  }

  /// A JSON scalar as PP0 kept it: a bool or a shape placeholder string.
  private enum JSONValue: Decodable, Encodable {
    case bool(Bool)
    case string(String)

    init(from decoder: Decoder) throws {
      let container = try decoder.singleValueContainer()
      if let bool = try? container.decode(Bool.self) {
        self = .bool(bool)
      } else {
        self = .string(try container.decode(String.self))
      }
    }

    func encode(to encoder: Encoder) throws {
      var container = encoder.singleValueContainer()
      switch self {
      case .bool(let bool): try container.encode(bool)
      case .string(let string): try container.encode(string)
      }
    }
  }

  private func claudeRun(_ name: String) throws -> (exit: Int32, stdout: Data) {
    let runs = try JSONDecoder().decode(Runs<ClaudeRun>.self, from: Fixture.data("signin/claude-auth-status.json"))
    let run = try XCTUnwrap(runs.runs[name], name)
    return (run.exit, try JSONEncoder().encode(run.stdout))
  }

  private func codexRun(_ name: String) throws -> CodexRun {
    let runs = try JSONDecoder().decode(Runs<CodexRun>.self, from: Fixture.data("signin/codex-login-status.json"))
    return try XCTUnwrap(runs.runs[name], name)
  }

  private func claudeSignal(_ name: String) throws -> SignInSignal {
    let run = try claudeRun(name)
    return ClaudeSignInParser.signal(exitCode: run.exit, stdout: run.stdout)
  }

  private func codexSignal(_ name: String) throws -> SignInSignal {
    let run = try codexRun(name)
    return CodexSignInParser.signal(exitCode: run.exit, stdout: Data(run.stdout.utf8), stderr: Data(run.stderr.utf8))
  }

  // MARK: Claude

  /// ⟲ Exit 0, `loggedIn: true`, `authMethod: "claude.ai"` → signed in.
  func testClaudeSignedInRunsReadSignedIn() throws {
    for name in ["cl1-real-json", "cl1b-real-json", "cl2-real-text", "cl6-real-json-nonessential-off"] {
      XCTAssertEqual(try claudeSignal(name), .signedIn, name)
    }
  }

  /// ⟲ Exit 1, `loggedIn: false`, `authMethod: "none"` → signed out.
  func testClaudeSignedOutRunsReadSignedOut() throws {
    for name in ["cl3-empty-json", "cl4-empty-text", "cl7-empty-json-nonessential-off"] {
      XCTAssertEqual(try claudeSignal(name), .signedOut, name)
    }
  }

  /// ⟲ A6: an API key alone also exits 0 with `loggedIn: true` — it is "not signed in to a plan",
  /// never signed in and never signed out.
  func testClaudeApiKeyOnlyReadsNotSignedInToAPlan() throws {
    XCTAssertEqual(try claudeSignal("cl5-empty-dummykey-json"), .noSubscriptionSignIn)
  }

  /// ⟲ The exit code and the JSON must agree, and `authMethod` must be one PP0 saw; anything else, or
  /// output that is not that JSON, is unknown.
  func testClaudeUnclearRepliesReadUnknown() throws {
    let signedIn = try claudeRun("cl1-real-json").stdout
    let signedOut = try claudeRun("cl3-empty-json").stdout
    let cases: [(String, Int32, Data)] = [
      ("signed in, exit 1", 1, signedIn),
      ("signed in, exit 2", 2, signedIn),
      ("signed out, exit 0", 0, signedOut),
      ("another method", 0, Data(#"{"loggedIn":true,"authMethod":"oauth_token"}"#.utf8)),
      ("loggedIn is a number", 0, Data(#"{"loggedIn":1,"authMethod":"claude.ai"}"#.utf8)),
      ("no authMethod", 0, Data(#"{"loggedIn":true}"#.utf8)),
      ("not JSON", 0, Data("Logged in\n".utf8)),
      ("a line before the JSON", 0, Data("update available\n".utf8) + signedIn),
      ("empty", 0, Data()),
    ]
    for (label, exit, stdout) in cases {
      XCTAssertEqual(ClaudeSignInParser.signal(exitCode: exit, stdout: stdout), .unknown, label)
    }
  }

  // MARK: Codex

  /// ⟲ Exit 0, "Logged in using ChatGPT" → signed in.
  func testCodexSignedInRunsReadSignedIn() throws {
    for name in ["cx1-real", "cx1b-real", "cx5-real-no-codex-home-var"] {
      XCTAssertEqual(try codexSignal(name), .signedIn, name)
    }
  }

  /// ⟲ Exit 1, "Not logged in" → signed out (a dummy API key in the environment changes nothing).
  func testCodexSignedOutRunsReadSignedOut() throws {
    for name in ["cx2-empty", "cx3-empty-dummy-openai-key", "cx4-empty-dummy-codex-key"] {
      XCTAssertEqual(try codexSignal(name), .signedOut, name)
    }
  }

  /// ⟲ A6: a saved API-key login → "not signed in to a plan", never signed out.
  func testCodexApiKeyLoginReadsNotSignedInToAPlan() throws {
    XCTAssertEqual(try codexSignal("cx7-file-api-key-login"), .noSubscriptionSignIn)
  }

  /// ⟲ Exit 1 also covers errors: only "Not logged in" is signed out. Anything else — an error line, a
  /// mismatch, more than one line — is unknown.
  func testCodexUnclearRepliesReadUnknown() throws {
    for name in ["cx6-empty-dummy-access-token", "cx8-file-api-key-login-plus-access-token"] {
      XCTAssertEqual(try codexSignal(name), .unknown, name)
    }
    let cases: [(String, Int32, String, String)] = [
      ("signed in, exit 1", 1, "", "Logged in using ChatGPT\n"),
      ("signed out, exit 0", 0, "", "Not logged in\n"),
      ("signed out, exit 2", 2, "", "Not logged in\n"),
      ("two lines", 1, "", "warning: something\nNot logged in\n"),
      ("a longer line", 1, "", "Not logged in yet\n"),
      ("empty", 1, "", ""),
    ]
    for (label, exit, stdout, stderr) in cases {
      XCTAssertEqual(
        CodexSignInParser.signal(exitCode: exit, stdout: Data(stdout.utf8), stderr: Data(stderr.utf8)), .unknown,
        label)
    }
  }

  /// The line may come on stdout instead of stderr (a later Codex): it is still read.
  func testCodexLineOnStdoutIsStillRead() {
    XCTAssertEqual(
      CodexSignInParser.signal(exitCode: 1, stdout: Data("Not logged in\n".utf8), stderr: Data()), .signedOut)
  }
}
