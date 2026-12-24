import Foundation
import XCTest

/// corc's ruling for Send Again (lane-msg1, 2026-10-27; review-msg1 SHOULD-3): it is Chase's action only. An
/// ALLOWLIST over the source text of EVERY Swift file under `App/Sources` and `Packages/*/Sources`, comments taken
/// out:
/// - the ledger's `resend` (a call, or the method passed on) is named only inside its own declaration, and in the
///   App's `MessagingService+Actions.swift` inside U2's one wrapper, `func resend(message:)`. A declaration's body
///   ends at the first later line at its own indentation that starts anything but a closing bracket (any
///   declaration, whatever its modifiers or attributes), or at a line further out;
/// - that wrapper (`resend(message:`) is called only from the dispatchers `wrapperCallers` lists — U2's one: Corc's
///   ask dispatcher, on the owner's click on ✓ Send again;
/// - no bridge tool is one for sending a message again.
///
/// By design, any "resend" word in a Swift string literal fails the scan too: reword the string. Known gaps of the
/// comment lexer, left open because they need deliberate code: a raw string whose text holds `\"` (`#"\"#`), and
/// a quote inside an interpolation (`"\(f("x"))"`), can make it misjudge where that one line's string ends.
final class ResendOwnerOnlyTests: XCTestCase {
  static let root = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // SessionMessagingTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // SessionMessaging
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root

  /// Where `MessageLedger.resend` is defined.
  static let definition = "Packages/SessionMessaging/Sources/SessionMessaging/Ledger/MessageLedger+Resend.swift"
  /// Where U2's `MessagingService.resend(message:)` is, beside `retry`.
  static let wrapperFile = "App/Sources/Orchestration/Messaging/MessagingService+Actions.swift"
  /// The dispatchers that may call the wrapper: U2's one, Corc's ask dispatcher (the owner's click on ✓ Send again).
  static let wrapperCallers: Set<String> = ["App/Sources/Corc/Bubble/CorcAskDispatcher.swift"]
  /// The tools an agent can call: their names and their wire operations.
  static let toolTables = [
    "Packages/AgentBridgeCore/Sources/AgentBridgeCore/Wire/BridgeOperation.swift",
    "Packages/AgentBridgeCore/Sources/AgentBridgeCore/MCP/MCPTools.swift",
  ]
  /// Fewer files than this means a folder moved and the scan would see too little.
  static let fewestSources = 500

  /// The ledger's `resend`: any naming of it but the wrapper's (`resend(message: id)`, `func resend(message id:`).
  static let ledgerResend = #"\bresend\b(?!\s*\(\s*message\b)"#
  /// The wrapper's call shape.
  static let wrapperCall = #"\bresend\s*\(\s*message\s*:"#
  /// The ledger's declaration, and the wrapper's.
  static let ledgerDeclaration = #"func\s+resend\s*\((?!\s*message\b)"#
  static let wrapperDeclaration = #"func\s+resend\s*\(\s*message\b"#

  /// ⟲ The real tree: no App or package source names the ledger's `resend`, or calls the wrapper, outside the
  /// allowlist.
  func testOnlyTheAllowlistNamesResend() throws {
    let sources = try Self.allSources()
    XCTAssertGreaterThanOrEqual(sources.count, Self.fewestSources, "the scan found too few files: did a folder move?")
    XCTAssertTrue(sources.contains { $0.path == Self.definition }, "the definition moved: update the allowlist")
    XCTAssertEqual(Self.violations(in: sources), [])
  }

  /// The allowlist's rules on planted files: each place the review planted one, and the shapes U2 may write.
  func testTheAllowlistCatchesEveryPlantAndPassesTheWrapper() {
    let call = "_ = try await ledger.resend(id, book: book, search: search, now: Date())"
    let wrapper = """
      extension MessagingService {
        func retry(message id: UUID) {
          actionProblem = nil
        }

        func resend(message id: UUID) {
          Task {
            \(call)
          }
        }

        func cancel(message id: UUID) {
          actionProblem = nil
        }
      }
      """
    let ledgerFile = """
      extension MessageLedger {
        public func resend(_ id: UUID, book: AgentAddressBook) async throws -> LedgerMessage {
          try await change { _ in [] }
        }

        private static func resent(_ original: LedgerMessage) -> QueuedMessage {
          original.message
        }
      }
      """
    let good: [(path: String, text: String)] = [
      (Self.definition, ledgerFile),
      (Self.wrapperFile, wrapper),
      ("App/Sources/Corc/AskDispatch.swift", "// messaging.resend(message: id) waits for U2\n/* resend(message: id) */"),
    ]
    XCTAssertEqual(Self.violations(in: good), [])
    let multiLine = wrapper.replacingOccurrences(
      of: "  func resend(message id: UUID) {", with: "  func resend(\n    message id: UUID\n  ) async {")
    XCTAssertEqual(Self.violations(in: [(Self.wrapperFile, multiLine)]), [], "a wrapper whose signature spans lines")

    /// The wrapper's file with `member` right after the wrapper.
    func after(_ member: String) -> (path: String, text: String) {
      (Self.wrapperFile, wrapper.replacingOccurrences(
        of: "  func cancel(message id: UUID) {", with: member + "\n\n  func cancel(message id: UUID) {"))
    }
    let plants: [(String, (path: String, text: String))] = [
      ("a rotation file", ("App/Sources/Orchestration/Messaging/MessagingService+Rotation.swift", "  \(call)")),
      ("the rotation messages", ("Packages/OrchestrationCore/Sources/OrchestrationCore/Messaging/LedgerRotationMessages.swift",
        "let again = ledger.resend")),
      ("a new file", ("Packages/OrchestrationCore/Sources/OrchestrationCore/SendAgain.swift",
        "func sendAgain(_ id: UUID) async throws {\n  \(call)\n}")),
      ("the tick", ("App/Sources/Orchestration/Messaging/MessagingService.swift", "  private func tick() {\n    resend(message: id)\n  }")),
      ("a second wrapper", after("  func sendAgain(message id: UUID) {\n    \(call)\n  }")),
      ("a wrapper call in the wrapper's file", (Self.wrapperFile,
        wrapper.replacingOccurrences(of: "    actionProblem = nil\n  }\n\n  func resend", with: "    resend(message: id)\n  }\n\n  func resend"))),
      ("the definition calling the wrapper", (Self.definition, "func later() { resend(message: id) }")),
      ("a second func in the definition", (Self.definition, ledgerFile.replacingOccurrences(
        of: "  private static func resent",
        with: "  public func sendAgainNow(_ id: UUID) async throws {\n    _ = try await resend(id, book: book)\n  }\n\n  private static func resent"))),
      ("a `package func` after the wrapper", after("  package func sendAgain(message id: UUID) {\n    \(call)\n  }")),
      ("a `private(set)` member after the wrapper", after("  private(set) lazy var pending: Int = {\n    \(call)\n    return 0\n  }()")),
      ("a nested type after the wrapper", after("  struct Later {\n    func go() async throws {\n      \(call)\n    }\n  }")),
      ("an attribute line after the wrapper", after("  @MainActor\n  func later() async throws {\n    \(call)\n  }")),
    ]
    for (name, file) in plants {
      XCTAssertEqual(Self.violations(in: [file]).count, 1, "\(name) was not caught")
    }
    let listed = Self.violations(
      in: [("App/Sources/Corc/AskDispatch.swift", "messaging.resend(message: id)")], wrapperCallers: ["App/Sources/Corc/AskDispatch.swift"])
    XCTAssertEqual(listed, [], "a listed dispatcher may call the wrapper")
  }

  /// ⟲ No tool an agent can call is for sending a message again.
  func testNoBridgeToolIsForSendingAgain() throws {
    for path in Self.toolTables {
      let code = Self.code(try Self.source(path))
      for pattern in [#"\bresen[dt]"#, #"send_?again"#] {
        let found = code.range(of: pattern, options: [.regularExpression, .caseInsensitive]).map { String(code[$0]) }
        XCTAssertNil(found, "\(path) has \"\(found ?? "")\": no agent tool sends a message again")
      }
    }
  }

  /// The scan skips comments only: a call after a comment, after a string holding `//` or `/*`, after a `/*` in a
  /// line comment, or after a nested block comment, is still seen, on its own line.
  func testTheScanSkipsCommentsOnly() {
    let text = #"""
      // ledger.resend(id) in a comment
      /// and in a doc comment: resend( and managed-settings.d/*.json
      let url = "https://example.invalid" // resend
      let glob = "run wc -l Sources/Demo/*.swift"
      /* resend( /* nested resend( */ still a comment: resend( */ try await ledger.resend(id, book: book, now: now)
      let help = """
        See https://example.invalid/*here
        """
      ledger.resend(id)
      """#
    let code = Self.code(text)
    XCTAssertEqual(code.components(separatedBy: "resend").count - 1, 2, code)
    XCTAssertTrue(code.contains("\"https://example.invalid\""), code)
    XCTAssertTrue(code.contains("Sources/Demo/*.swift"), code)
    XCTAssertEqual(code.split(separator: "\n", omittingEmptySubsequences: false).count, 9, "line breaks kept")
    XCTAssertEqual(
      Self.violations(in: [("App/Sources/Planted.swift", text)]).map { $0.components(separatedBy: ": ")[0] },
      ["App/Sources/Planted.swift:5", "App/Sources/Planted.swift:9"])
  }

  // MARK: The rules

  /// Every line of `files` that breaks the allowlist, as "path:line: code".
  static func violations(
    in files: [(path: String, text: String)], wrapperCallers: Set<String> = wrapperCallers
  ) -> [String] {
    files.flatMap { file -> [String] in
      let code = code(file.text)
      let body: Range<String.Index>? =
        switch file.path {
        case definition: declarationBody(in: code, ledgerDeclaration)
        case wrapperFile: declarationBody(in: code, wrapperDeclaration)
        default: nil
        }
      let ledger = matches(ledgerResend, in: code).filter { match in
        !(body.map { $0.contains(match.lowerBound) } ?? false)
      }
      let wrapper = matches(wrapperCall, in: code).filter { match in
        if file.path == wrapperFile { return !isDeclaration(match, in: code) }
        return !wrapperCallers.contains(file.path)
      }
      return (ledger + wrapper).sorted { $0.lowerBound < $1.lowerBound }.map { describe($0, in: code, path: file.path) }
    }
  }

  /// The declaration `pattern` finds first in `code`, with its body: up to the first later line at the
  /// declaration's own indentation that starts anything but a closing bracket — another declaration, whatever its
  /// modifiers (`package`, `private(set)`, an attribute line, a nested type) — or the first line further out.
  static func declarationBody(in code: String, _ pattern: String) -> Range<String.Index>? {
    guard let start = code.range(of: pattern, options: .regularExpression) else { return nil }
    let lineStart = code[..<start.lowerBound].lastIndex(of: "\n").map { code.index(after: $0) } ?? code.startIndex
    let indent = code[lineStart...].prefix { $0 == " " }.count
    var lineEnd = code[start.upperBound...].firstIndex(of: "\n") ?? code.endIndex
    while lineEnd < code.endIndex {
      let next = code.index(after: lineEnd)
      let end = code[next...].firstIndex(of: "\n") ?? code.endIndex
      let line = code[next..<end]
      let depth = line.prefix { $0 == " " }.count
      if let first = line.dropFirst(depth).first, depth < indent || (depth == indent && !"})]".contains(first)) {
        return start.lowerBound..<lineEnd
      }
      lineEnd = end
    }
    return start.lowerBound..<code.endIndex
  }

  private static func isDeclaration(_ match: Range<String.Index>, in code: String) -> Bool {
    code[..<match.lowerBound].range(of: #"func\s+$"#, options: .regularExpression) != nil
  }

  private static func matches(_ pattern: String, in code: String) -> [Range<String.Index>] {
    var found: [Range<String.Index>] = []
    var from = code.startIndex
    while let match = code.range(of: pattern, options: .regularExpression, range: from..<code.endIndex) {
      found.append(match)
      from = match.upperBound
    }
    return found
  }

  private static func describe(_ match: Range<String.Index>, in code: String, path: String) -> String {
    let line = code[..<match.lowerBound].filter { $0 == "\n" }.count + 1
    let text = code[code.lineRange(for: match)].trimmingCharacters(in: .whitespacesAndNewlines)
    return "\(path):\(line): \(text) — Send Again is Chase's action only (corc, lane-msg1)"
  }

  // MARK: Reading

  /// Every Swift file under `App/Sources` and each `Packages/<package>/Sources`, as (repository path, text).
  static func allSources() throws -> [(path: String, text: String)] {
    let packages = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("Packages").path)
    let folders = ["App/Sources"] + packages.sorted().map { "Packages/\($0)/Sources" }
    var paths: [String] = []
    for folder in folders {
      let url = root.appendingPathComponent(folder, isDirectory: true)
      guard FileManager.default.fileExists(atPath: url.path) else { continue }
      let walker = try XCTUnwrap(
        FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]), folder)
      for case let file as URL in walker where file.pathExtension == "swift" {
        paths.append(String(file.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1)))
      }
    }
    return try paths.map { ($0, try source($0)) }
  }

  static func source(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
  }

  /// `text` without its comments, in one pass that knows strings: `//` to the end of the line and `/* … */` blocks
  /// (nested, as Swift has them) go; a `//` or `/*` inside a string literal (one line or `"""`) is text, not a
  /// comment, and a `/*` inside a line comment opens nothing. Line breaks stay, so line numbers hold.
  static func code(_ text: String) -> String {
    let characters = Array(text)
    var out = ""
    var (index, blockDepth) = (0, 0)
    var (isInLineComment, isInString, isInMultilineString) = (false, false, false)
    func at(_ token: String) -> Bool {
      var at = index
      for character in token {
        guard at < characters.count, characters[at] == character else { return false }
        at += 1
      }
      return true
    }
    while index < characters.count {
      let character = characters[index]
      if character == "\n", !isInMultilineString || blockDepth > 0 {
        out.append(character)
        (isInLineComment, isInString, index) = (false, false, index + 1)
        continue
      }
      if isInLineComment {
        index += 1
      } else if blockDepth > 0 {
        if at("/*") { (blockDepth, index) = (blockDepth + 1, index + 2) }
        else if at("*/") { (blockDepth, index) = (blockDepth - 1, index + 2) }
        else { index += 1 }
      } else if isInMultilineString {
        if at("\"\"\"") { (isInMultilineString, index) = (false, index + 3); out += "\"\"\"" }
        else { out.append(character); index += 1 }
      } else if isInString {
        out.append(character)
        if character == "\\", index + 1 < characters.count, characters[index + 1] != "\n" {
          out.append(characters[index + 1])
          index += 2
        } else {
          if character == "\"" { isInString = false }
          index += 1
        }
      } else if at("//") {
        (isInLineComment, index) = (true, index + 2)
      } else if at("/*") {
        (blockDepth, index) = (1, index + 2)
      } else if at("\"\"\"") {
        (isInMultilineString, index) = (true, index + 3)
        out += "\"\"\""
      } else {
        if character == "\"" { isInString = true }
        out.append(character)
        index += 1
      }
    }
    return out
  }
}
