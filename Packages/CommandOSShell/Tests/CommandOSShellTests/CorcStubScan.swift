import Foundation

/// The allow-list a still-marked I0 stub must pass (step 6 I0b fix round 1, SHOULD-4). A stub does nothing:
/// - every `init` (convenience too) and `attach(bubble:)` holds only `[self.]name = rhs`, where rhs is a parameter
///   name, a literal, `nil`, an empty collection, or one of two pure constructors;
/// - a stored-property default is a literal, `nil`, an empty collection or one of those constructors;
/// - every other function body is empty, `[]` or `AnyView(EmptyView())`;
/// - no `;`, no `didSet`, `willSet` or `lazy`;
/// - and the banned-token list and the settings-write patterns stay as a second net.
/// Operates on source text, so a fixture file in `/private/tmp` can prove each hole fails.
enum StubScan {
  enum Kind { case initialization, other }
  struct Violation {
    let kind: Kind
    let message: String
  }

  /// Constructors of pure values a stub may call: the cue policy with the silent player (no sound), and the
  /// asks book (CorcAsksCore is pure: no actor, timer, clock or I/O).
  static let allowedConstructors = ["CorcCuePolicy(player: CorcSilentSoundPlayer())", "CorcAskBook()"]
  static let allowedBodies: Set<String> = ["", "[]", "AnyView(EmptyView())"]

  /// Words a stub must not name (a second net behind the allow-list).
  static let forbiddenTokens: [String] = [
    "NSPanel", "NSWindow", "WKWebView", "CorcWebHost(", "Process(", "BoundedProcess",
    "UNUserNotificationCenter", "UNNotificationRequest", "AgentNotice", "Timer", "DispatchQueue", "DispatchSource",
    "DispatchGroup", "FileManager", "URLSession", ".answer(", "CorcAnswerService(", "CorcHelp", "NSEvent",
    "WindowInputWatch", "NotificationCenter", "addObserver", "NSApp", "NSAlert", "NSStatusItem", "UserDefaults",
    "RunLoop", "CFRunLoop", "OperationQueue", "perform(", "withTaskGroup", "withThrowingTaskGroup",
    "withObservationTracking", "Combine", ".sink", ".onChange(of:", ".onAppear", ".onReceive", ".onDisappear", ".notify", "AppDefaults", "SettingsStore.shared",
    // The sound names are joined at run time: CorcSoundGuardTests scans this package's tests for them.
    "AV" + "Audio", "AV" + "Player", "AV" + "QueuePlayer", "NS" + "Sound", "NS" + "Beep", "CorcLive" + "SoundPlayer",
  ]

  /// Patterns a stub must not match: any `Task`, and a write through `settings` (assignment, mutating call, commit).
  static let forbiddenPatterns: [(name: String, pattern: String)] = [
    ("Task", #"\bTask\s*(\{|\(|<|\.)"#),
    ("a .task modifier", #"\.task\s*(\{|\()"#),
    ("string interpolation (it can call)", #"\\\("#),
    ("a settings write", #"\b\w*[sS]ettings\w*\.[\w\.]*\s*((?<![=!<>])=(?!=)|\+=|-=)"#),
    (
      "a settings write (call)",
      #"\b\w*[sS]ettings\w*\.(?:[\w\.]*\.)?(toggle|set\w*|commit|apply|reset\w*|remove\w*|update\w*)\("#
    ),
  ]

  // MARK: Scanner

  /// Removes `//` and `/* */` comments outside string literals. With `blankStrings`, a string literal's contents
  /// become `_` (same length), so braces, parentheses and `;` inside strings never count.
  static func strip(_ source: String, blankStrings: Bool) -> String {
    let chars = Array(source)
    var output = ""
    var index = 0
    while index < chars.count {
      let c = chars[index]
      if c == "\"" {
        let isMultiline = index + 2 < chars.count && chars[index + 1] == "\"" && chars[index + 2] == "\""
        let quote = isMultiline ? "\"\"\"" : "\""
        output += quote
        index += quote.count
        while index < chars.count {
          if chars[index] == "\\" && index + 1 < chars.count {
            output += blankStrings ? "__" : String(chars[index...index + 1])
            index += 2
            continue
          }
          if isMultiline {
            if chars[index] == "\"" && index + 2 < chars.count && chars[index + 1] == "\"" && chars[index + 2] == "\"" {
              break
            }
          } else if chars[index] == "\"" || chars[index] == "\n" {
            break
          }
          output += blankStrings && chars[index] != "\n" ? "_" : String(chars[index])
          index += 1
        }
        if index < chars.count {
          output += quote
          index += quote.count
        }
        continue
      }
      if c == "/" && index + 1 < chars.count && chars[index + 1] == "/" {
        while index < chars.count && chars[index] != "\n" { index += 1 }
        continue
      }
      if c == "/" && index + 1 < chars.count && chars[index + 1] == "*" {
        index += 2
        while index + 1 < chars.count && !(chars[index] == "*" && chars[index + 1] == "/") { index += 1 }
        index += 2
        continue
      }
      output.append(c)
      index += 1
    }
    return output
  }

  /// The text between the `open` bracket at `start` and its match (exclusive), and the index after the match.
  private static func balanced(_ text: [Character], from start: Int, open: Character, close: Character) -> (String, Int)? {
    guard start < text.count, text[start] == open else { return nil }
    var depth = 0
    var index = start
    while index < text.count {
      if text[index] == open { depth += 1 }
      if text[index] == close {
        depth -= 1
        if depth == 0 { return (String(text[(start + 1)..<index]), index + 1) }
      }
      index += 1
    }
    return nil
  }

  private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
    let expression = try! NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)  // swiftlint:disable:this force_try
    return expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
  }

  private static func isLiteral(_ rhs: String) -> Bool {
    matches(#"^(-?\d+(\.\d+)?|true|false|nil|\[\]|\[:\]|"[^"\\]*")$"#, in: rhs).count == 1
  }

  private static func isAllowedValue(_ rhs: String, parameters: Set<String>) -> Bool {
    parameters.contains(rhs) || isLiteral(rhs) || allowedConstructors.contains(rhs)
  }

  /// The internal names of a parameter list: for `a b: T, c: U` -> {b, c}.
  private static func parameterNames(_ list: String) -> Set<String> {
    var names = Set<String>()
    var depth = 0
    var current = ""
    for c in list + "," {
      if "([<{".contains(c) { depth += 1 }
      if ")]>}".contains(c) { depth -= 1 }
      if c == "," && depth == 0 {
        if let colon = current.firstIndex(of: ":") {
          let words = current[..<colon].split(whereSeparator: { $0 == " " || $0 == "\n" })
          if let name = words.last { names.insert(String(name)) }
        }
        current = ""
      } else {
        current.append(c)
      }
    }
    return names
  }

  // MARK: Check

  static func violations(in source: String) -> [Violation] {
    guard source.contains(CorcPin.marker) else { return [] }
    var found: [Violation] = []
    let code = strip(source, blankStrings: false)
    let masked = strip(source, blankStrings: true)
    if masked.contains(";") { found.append(Violation(kind: .other, message: "has a semicolon")) }
    for token in forbiddenTokens where code.contains(token) {
      found.append(Violation(kind: .other, message: "names \(token)"))
    }
    for (name, pattern) in forbiddenPatterns where !matches(pattern, in: code).isEmpty {
      found.append(Violation(kind: .other, message: "has \(name)"))
    }
    for word in ["didSet", "willSet", "lazy"] where !matches(#"\b\#(word)\b"#, in: masked).isEmpty {
      found.append(Violation(kind: .initialization, message: "has \(word) (a hidden side effect)"))
    }
    found += functionViolations(masked: masked)
    found += propertyViolations(masked: masked)
    found += accessorViolations(masked: masked)
    return found
  }

  /// Any run of attributes and modifier words, with arguments: `@MainActor`, `private(set)`, `nonisolated(unsafe)`.
  private static let modifiers = #"(?:@?\w+(?:\([^)\n]*\))?\s+)*"#

  private static func functionViolations(masked: String) -> [Violation] {
    var found: [Violation] = []
    let chars = Array(masked)
    let declaration = #"^[ \t]*"# + modifiers + #"(init|func\s+(\w+))\s*(?:<[^>\n]*>)?\s*\("#
    for match in matches(declaration, in: masked) {
      guard let whole = Range(match.range, in: masked) else { continue }
      let afterOpen = masked.distance(from: masked.startIndex, to: whole.upperBound)
      guard let (list, afterList) = balanced(chars, from: afterOpen - 1, open: "(", close: ")") else { continue }
      let head = Range(match.range(at: 1), in: masked).map { String(masked[$0]) } ?? ""
      let name = Range(match.range(at: 2), in: masked).map { String(masked[$0]) }
      // The body: the first `{` after the parameter list, before any newline-then-declaration. A declaration with
      // no body (a protocol requirement) is not in a stub.
      var open = afterList
      while open < chars.count && chars[open] != "{" { open += 1 }
      guard let (body, _) = balanced(chars, from: open, open: "{", close: "}") else {
        found.append(Violation(kind: .initialization, message: "\(head) has no readable body"))
        continue
      }
      let isInit = head == "init"
      if list.contains("=") {
        found.append(Violation(kind: .initialization, message: "\(head) has a default argument (it can call)"))
      }
      if isInit || name == "attach" {
        let parameters = parameterNames(list)
        for line in body.split(separator: "\n", omittingEmptySubsequences: true) {
          let statement = line.trimmingCharacters(in: .whitespaces)
          if statement.isEmpty { continue }
          let parts = matches(#"^(?:self\.)?[A-Za-z]\w*\s*=\s*(.+)$"#, in: statement)
          guard let part = parts.first, let rhsRange = Range(part.range(at: 1), in: statement),
            isAllowedValue(String(statement[rhsRange]).trimmingCharacters(in: .whitespaces), parameters: parameters)
          else {
            found.append(
              Violation(
                kind: .initialization,
                message: "\(isInit ? "an init" : "attach") does more than assign a parameter or a literal: \(statement)"))
            continue
          }
        }
      } else if !allowedBodies.contains(body.trimmingCharacters(in: .whitespacesAndNewlines)) {
        found.append(
          Violation(
            kind: .other,
            message: "func \(name ?? "?") has a body (a stub's functions are empty): "
              + body.trimmingCharacters(in: .whitespacesAndNewlines)))
      }
    }
    return found
  }

  /// Computed properties and property shapes that can hide a call: `get`/`set`/`_modify` blocks, tuple patterns,
  /// attributes on stored properties, and a computed body that is not a plain read (`a.b.c`). A View's `body` is free.
  private static func accessorViolations(masked: String) -> [Violation] {
    var found: [Violation] = []
    let chars = Array(masked)
    if !matches(#"\b(get|set|_modify|_read)\s*(async\s*|throws\s*)?\{"#, in: masked).isEmpty {
      found.append(Violation(kind: .initialization, message: "has a get/set/_modify block (it can run code)"))
    }
    if !matches(#"\b(let|var)\s*\("#, in: masked).isEmpty {
      found.append(Violation(kind: .initialization, message: "has a tuple-pattern property"))
    }
    for match in matches(#"^ {2}@(\w+)"#, in: masked) {
      let name = Range(match.range(at: 1), in: masked).map { String(masked[$0]) } ?? ""
      if !["MainActor", "ObservationIgnored", "unchecked"].contains(name) {
        found.append(Violation(kind: .initialization, message: "has the attribute @\(name) on a member"))
      }
    }
    let computed = #"^ {2}"# + modifiers + #"(?:var)\s+(\w+)\s*:\s*[^=\n{]+\{"#
    for match in matches(computed, in: masked) {
      guard let whole = Range(match.range, in: masked), let nameRange = Range(match.range(at: 1), in: masked) else {
        continue
      }
      let name = String(masked[nameRange])
      let open = masked.distance(from: masked.startIndex, to: whole.upperBound) - 1
      guard let (body, _) = balanced(chars, from: open, open: "{", close: "}") else { continue }
      let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
      let isPlainRead = matches(#"^[A-Za-z_][\w\.]*$"#, in: trimmed).count == 1
      if name != "body" && !isPlainRead {
        found.append(
          Violation(kind: .initialization, message: "computed property \(name) is not a plain read: \(trimmed)"))
      }
    }
    return found
  }

  private static func propertyViolations(masked: String) -> [Violation] {
    var found: [Violation] = []
    let declaration = #"^ {2}"# + modifiers + #"(?:var|let)\s+\w+[^\n=]*=\s*([^\n]+)$"#
    for match in matches(declaration, in: masked) {
      guard let range = Range(match.range(at: 1), in: masked) else { continue }
      let rhs = String(masked[range]).trimmingCharacters(in: .whitespaces)
      if !(isLiteral(rhs) || allowedConstructors.contains(rhs)) {
        found.append(
          Violation(kind: .initialization, message: "a stored-property default is not a literal or a pure value: \(rhs)"))
      }
    }
    return found
  }
}
