import CommandOSShell
import Darwin
import Foundation
import SessionAllocation
import XCTest

@testable import CorcAnswerCore
@_spi(CorcAnswer) @testable import PlaybookRunner

/// A throwaway folder under /private/tmp for one test: the data folder, a HOME, an open project, the
/// account homes and fake CLIs (`/bin/sh` scripts that print P0's stream shapes and record what they
/// were given). `finish()` ends what is left of every fake's process group, then removes the folder.
final class CorcScratch {
  let root: URL
  private var ran: [ProcessStartIdentity] = []

  init() throws {
    root = URL(fileURLWithPath: "/private/tmp/corc-k1-\(UUID().uuidString.prefix(8).lowercased())", isDirectory: true)
    for folder in ["data", "home", "projects/secret-repo-7f3a", "claude-home", "codex-home", "bin", "calls"] {
      try FileManager.default.createDirectory(at: url(folder), withIntermediateDirectories: true)
    }
  }

  func finish() {
    try? FileManager.default.removeItem(at: root)
  }

  func url(_ relative: String) -> URL { root.appendingPathComponent(relative) }
  func text(_ relative: String) -> String { (try? String(contentsOf: url(relative), encoding: .utf8)) ?? "" }
  func exists(_ relative: String) -> Bool { FileManager.default.fileExists(atPath: url(relative).path) }

  /// Every call a fake got, in order: its arguments.
  var calls: [[String]] {
    let names = ((try? FileManager.default.contentsOfDirectory(atPath: url("calls").path)) ?? [])
      .compactMap { Int($0.replacingOccurrences(of: ".args", with: "")) }.sorted()
    return names.map { text("calls/\($0).args").split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init) }
  }

  /// A fake CLI at `bin/<name>`. Every call writes its arguments to `calls/<n>.args`. `--version` runs
  /// `version`, `login status` runs `login`; any other call saves its stdin, environment and folder,
  /// then runs `body`.
  func fake(
    _ name: String, version: String = "echo 'codex-cli 0.164.0'", login: String = "exit 0", body: String
  ) throws -> URL {
    let dir = root.path
    let script = """
      #!/bin/sh
      n=$(ls '\(dir)/calls' | wc -l | tr -d ' ')
      printf '%s\\n' "$@" > '\(dir)/calls/'"$n"'.args'
      case "$1" in
        --version) \(version); exit $? ;;
        login) \(login); exit $? ;;
      esac
      cat > '\(dir)/stdin.txt'
      env > '\(dir)/env.txt'
      pwd -P > '\(dir)/cwd.txt'
      \(body)
      """
    let file = url("bin/\(name)")
    try Data(script.utf8).write(to: file)
    chmod(file.path, 0o700)
    return file
  }

  /// A fake `claude` at `bin/<name>` that prints `lines` (`__CWD__` becomes its real working folder),
  /// then runs `after`.
  func fakeClaude(_ lines: [String], name: String = "claude", after: String = "exit 0") throws -> URL {
    try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url("\(name).jsonl"))
    return try fake(name, body: "sed \"s#__CWD__#$(pwd -P)#g\" '\(root.path)/\(name).jsonl'\n\(after)")
  }

  /// A fake `codex`: `--version` prints `version`, `login status` exits `loginExit`; `exec` prints
  /// `lines`, runs `after`, writes `report` to its `--output-last-message` file.
  func fakeCodex(
    version: String = "codex-cli 0.164.0", loginExit: Int = 0, lines: [String], after: String = "",
    report: String? = nil
  ) throws -> URL {
    try Data(lines.map { $0 + "\n" }.joined().utf8).write(to: url("codex.jsonl"))
    let write = report.map { "printf '%s' '\($0)' > \"$out\"" } ?? ""
    return try fake(
      "codex", version: "echo '\(version)'", login: "echo 'Not logged in' >&2; exit \(loginExit)",
      body: """
        out=""; prev=""; for a in "$@"; do [ "$prev" = "--output-last-message" ] && out="$a"; prev="$a"; done
        cat '\(root.path)/codex.jsonl'
        \(after)
        \(write)
        exit 0
        """)
  }

  func claudeAccount(_ executable: URL, readiness: AccountReadiness = .ready) -> CorcAccount {
    CorcAccount(
      subscription: Subscription(provider: .claude, workspace: .personal), executablePath: executable.path,
      configHome: url("claude-home").path, readiness: readiness, limit: .belowLimit)
  }

  func codexAccount(_ executable: URL, readiness: AccountReadiness = .ready) -> CorcAccount {
    CorcAccount(
      subscription: Subscription(provider: .codex, workspace: .personal), executablePath: executable.path,
      configHome: url("codex-home").path, readiness: readiness, limit: .belowLimit)
  }

  /// The planted strings every prompt test looks for: none may reach a model.
  static let planted = [
    "secret-repo-7f3a", "owner-7f3a@example.com", "6F1C2B3A-4D5E-4F60-8A9B-0C1D2E3F4A5B", "HANDOFF-BODY-7f3a",
    "MESSAGE-BODY-7f3a", "chase-7f3a",
  ]

  /// The places, with planted names in every string Corc sees besides the question.
  var places: CorcPlaces {
    CorcPlaces(
      dataFolder: url("data"), homeFolder: url("home"), openProjectFolders: [url("projects/secret-repo-7f3a")],
      defaultClaudeConfigHome: url("claude-home").path,
      baseEnvironment: [
        "HOME": url("home").path, "PATH": "/usr/bin:/bin", "USER": "chase-7f3a",
        "GIT_AUTHOR_EMAIL": "owner-7f3a@example.com", "TERM_SESSION_ID": "6F1C2B3A-4D5E-4F60-8A9B-0C1D2E3F4A5B",
        "COMMANDOS_HANDOFF": "HANDOFF-BODY-7f3a", "LAST_MESSAGE": "MESSAGE-BODY-7f3a",
        "ANTHROPIC_API_KEY": "dummy", "OPENAI_API_KEY": "dummy", "CLAUDE_CONFIG_DIR": "/private/tmp/elsewhere",
        "CLAUDECODE": "1", "GIT_DIR": "/private/tmp/repo/.git",
      ])
  }

  /// The work folder as a call uses it.
  var work: String { url("data/corc/work").path }
}

enum CorcFixtures {
  static let repositoryRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // CorcAnswerCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // CorcAnswerCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()

  static let p0 = "docs/evidence/corc-headless-probe"

  /// A P0 stream, line by line, with its work folder as `__CWD__`.
  static func p0Lines(_ name: String) throws -> [String] {
    let text = try String(contentsOf: repositoryRoot.appendingPathComponent("\(p0)/\(name)"), encoding: .utf8)
    let folder = "/private/tmp/corc-p0/work/" + name.split(separator: "/").last!.replacingOccurrences(of: ".stdout.jsonl", with: "")
    return text.split(separator: "\n").map { $0.replacingOccurrences(of: folder, with: "__CWD__") }
  }

  /// P0 row C9's argv after the executable.
  static func p0ClaudeArgv() throws -> [String] {
    let data = try Data(contentsOf: repositoryRoot.appendingPathComponent("\(p0)/claude/c-live-sysprompt-toolask-1.run.json"))
    let run = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    return Array(try XCTUnwrap(run["argv"] as? [String]).dropFirst())
  }

  /// A clean P0 answer stream (row C9) whose text is `text`.
  static func claudeAnswer(_ text: String) throws -> [String] {
    try p0Lines("claude/c-live-sysprompt-toolask-1.stdout.jsonl").map { line in
      guard line.contains(#""type": "text""#) || line.hasPrefix(#"{"duration_api_ms""#) else { return line }
      var event = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
      if var message = event["message"] as? [String: Any] {
        message["content"] = [["type": "text", "text": text]]
        event["message"] = message
      } else {
        event["result"] = text
      }
      return String(decoding: try JSONSerialization.data(withJSONObject: event), as: UTF8.self)
    }
  }

  static let codexOpening = [#"{"type":"thread.started","thread_id":"<thread-id>"}"#, #"{"type":"turn.started"}"#]
  static let codexCompleted =
    #"{"type":"turn.completed","usage":{"input_tokens":20,"cached_input_tokens":0,"output_tokens":4,"reasoning_output_tokens":0}}"#

  static func codexMessage(_ text: String) throws -> String {
    let item: [String: Any] = ["type": "item.completed", "item": ["id": "item_0", "type": "agent_message", "text": text]]
    return String(decoding: try JSONSerialization.data(withJSONObject: item), as: UTF8.self)
  }

  static let counts = CorcCounts(
    panes: [
      CorcPaneCount(activity: .working, isAtLimit: false, isNearFull: false),
      CorcPaneCount(activity: .waiting, isAtLimit: false, isNearFull: true),
      CorcPaneCount(activity: .idle, isAtLimit: true, isNearFull: false),
    ],
    openAsks: [CorcAskCount(kind: .waiting, count: 1), CorcAskCount(kind: .contextFull, count: 1)],
    usage: [CorcAccountUsage(subscription: Subscription(provider: .claude, workspace: .personal), fiveHourPercent: 42, weeklyPercent: 61)],
    readiness: ProviderReadiness(accounts: [
      Subscription(provider: .claude, workspace: .personal): .ready,
      Subscription(provider: .codex, workspace: .personal): .signedOut,
    ]),
    settings: CorcSettingsState(rotation: .ask, limitPolicy: .waitAndResume, isMessagesOn: true, isWaitingAlertsOn: true, isUsageOn: true))
}

extension CorcCallLimits {
  /// Short limits for fake CLIs: seconds, not fractions, under load.
  static let test = CorcCallLimits(claudeTimeLimit: 10, codexTimeLimit: 10, checkTimeLimit: 5, killGrace: 1, outputLimit: 1 << 20)
}

extension CorcCodexFenceAccess {
  /// Past the gate, for tests only: the real seam's parts and run (`@testable`), against a fake `codex`.
  static let openForTests = CorcCodexFenceAccess(
    isOpen: { true },
    run: { request, control in
      do throws(AuditCommandError) {
        let parts = try CorcCodexFence.parts(request)
        return .success(await CorcCodexFence.run(parts, control: control, process: BoundedProcess(), inspector: .live))
      } catch {
        return .failure(error)
      }
    })

  /// The gate open, but no call may happen: a test fails if one does.
  static let refusingForTests = CorcCodexFenceAccess(
    isOpen: { true },
    run: { _, _ in
      XCTFail("the seam was called")
      return .failure(.providerOff(.codex))
    })
}

extension CorcAnswerEngine {
  static func test(
    help: CorcHelp, fence: CorcCodexFenceAccess = .openForTests, limits: CorcCallLimits = .test,
    lists: [CorcCodexToolList] = CorcCodexToolList.pinned
  ) -> CorcAnswerEngine {
    CorcAnswerEngine(
      help: help, limits: limits, codexLists: lists, codexListFolders: CorcCodexToolList.defaultSearchFolders,
      fence: fence, process: BoundedProcess())
  }
}

enum CorcTestHelp {
  /// The bundled Help, read once.
  static let help: CorcHelp = {
    do { return try CorcHelp.bundled() } catch { fatalError("the bundled Help did not load: \(error)") }
  }()
}

/// Whether a process with this pid is still alive (a zombie counts as gone).
func isAlive(_ pid: Int32) -> Bool {
  guard pid > 0, kill(pid, 0) == 0 else { return false }
  var info = proc_bsdinfo()
  let size = Int32(MemoryLayout<proc_bsdinfo>.size)
  return !(proc_pidinfo(pid, PROC_PIDTBSDINFO, 1, &info, size) == size && info.pbi_status == UInt32(SZOMB))
}
