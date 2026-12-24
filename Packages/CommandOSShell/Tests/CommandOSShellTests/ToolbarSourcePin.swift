import Foundation

/// Reads `ContentView`'s source for the toolbar pins (`TrailingToolbarItemsSourceTests`): the app has
/// no test target. Comments are removed before anything is matched, so a comment can neither trip a pin
/// nor satisfy one.
enum ToolbarSourcePin {
  struct SourceError: Error {
    let message: String
  }

  /// What a root-level `.toolbar` may build: the title menu and its menu, the waiting-elsewhere item.
  static let rootToolbarContent: Set<String> = [
    "WindowTitleMenu", "ProjectMenu", "RemeasuredToolbarItem", "WaitingElsewhereMenu",
  ]

  /// Words that may start a statement in a toolbar builder without building anything themselves.
  private static let builderKeywords: Set<String> = ["if", "else", "switch", "case", "default", "#if", "#else", "#endif"]

  /// `source` without `//` and `/* */` comments; string literals are kept whole.
  static func withoutComments(_ source: String) -> String {
    var output = ""
    var index = source.startIndex
    var isInString = false
    func next(_ offset: Int = 1) -> Character? {
      source.index(index, offsetBy: offset, limitedBy: source.endIndex).flatMap { $0 < source.endIndex ? source[$0] : nil }
    }
    while index < source.endIndex {
      let character = source[index]
      if isInString {
        output.append(character)
        if character == "\\", let escaped = next() {
          output.append(escaped)
          index = source.index(index, offsetBy: 2)
          continue
        }
        if character == "\"" { isInString = false }
      } else if character == "\"" {
        isInString = true
        output.append(character)
      } else if character == "/", next() == "/" {
        while index < source.endIndex, source[index] != "\n" { index = source.index(after: index) }
        continue
      } else if character == "/", next() == "*" {
        guard let end = source.range(of: "*/", range: index..<source.endIndex) else { break }
        index = end.upperBound
        continue
      } else {
        output.append(character)
      }
      index = source.index(after: index)
    }
    return output
  }

  /// The index of the bracket that closes the one at `open` (`{` or `(`), skipping string literals.
  static func closing(_ open: String.Index, in source: String) throws -> String.Index {
    let (opener, closer): (Character, Character) = source[open] == "(" ? ("(", ")") : ("{", "}")
    var depth = 0
    var isInString = false
    var isEscaped = false
    for index in source[open...].indices {
      let character = source[index]
      if isInString {
        if isEscaped { isEscaped = false } else if character == "\\" { isEscaped = true } else if character == "\"" { isInString = false }
        continue
      }
      if character == "\"" { isInString = true }
      if character == opener { depth += 1 }
      if character == closer {
        depth -= 1
        if depth == 0 { return index }
      }
    }
    throw SourceError(message: "unbalanced \(opener) in the source")
  }

  /// The text inside the braces that open at the first `{` after `anchor`.
  static func block(after anchor: String, in source: String) throws -> String {
    guard let start = source.range(of: anchor) else { throw SourceError(message: "\(anchor) moved; re-pin") }
    guard let open = source[start.upperBound...].firstIndex(of: "{") else { throw SourceError(message: "no { after \(anchor)") }
    return String(source[source.index(after: open)..<(try closing(open, in: source))])
  }

  /// `ContentView.body` after the detail column's closure, comments removed: the window's root modifiers.
  static func rootModifiers(ofContentView source: String) throws -> String {
    let body = try block(after: "var body: some View", in: withoutComments(source))
    guard let detail = body.range(of: "} detail: {") else { throw SourceError(message: "the split view moved; re-pin") }
    let open = body.index(before: detail.upperBound)
    return String(body[body.index(after: try closing(open, in: body))...])
  }

  /// The content of every `.toolbar` modifier in `code`: `.toolbar { … }` and `.toolbar(…) { … }`.
  /// Other `.toolbar…` modifiers (`.toolbarBackgroundVisibility(…)`, `.toolbar(removing: .title)`)
  /// build no items and are passed over.
  static func toolbarBlocks(in code: String) throws -> [String] {
    let modifier = try NSRegularExpression(pattern: #"\.toolbar(?=[\s{(])"#)
    var blocks: [String] = []
    var cursor = code.startIndex
    while let match = modifier.firstMatch(in: code, range: NSRange(cursor..<code.endIndex, in: code)),
      let found = Range(match.range, in: code)
    {
      guard var open = code[found.upperBound...].firstIndex(where: { !$0.isWhitespace }) else { break }
      if code[open] == "(" {
        let closeParen = try closing(open, in: code)
        if code[open..<closeParen].contains("content:") {
          throw SourceError(message: "a root .toolbar(content:) this pin cannot read; re-pin it")
        }
        guard let after = code[code.index(after: closeParen)...].firstIndex(where: { !$0.isWhitespace }),
          code[after] == "{"
        else {
          cursor = closeParen
          continue
        }
        open = after
      }
      guard code[open] == "{" else { throw SourceError(message: "a root .toolbar this pin cannot read; re-pin it") }
      let close = try closing(open, in: code)
      blocks.append(String(code[code.index(after: open)..<close]))
      cursor = close
    }
    return blocks
  }

  /// The type names `code` builds: a capitalized name before `(`, `{` or `<`.
  static func builtTypes(in code: String) throws -> Set<String> {
    let pattern = try NSRegularExpression(pattern: #"\b[A-Z][A-Za-z0-9_]*(?=\s*[({<])"#)
    let matches = pattern.matches(in: code, range: NSRange(code.startIndex..., in: code))
    return Set(matches.compactMap { Range($0.range, in: code).map { String(code[$0]) } })
  }

  /// The statements of a toolbar builder block that start with neither a type, a modifier nor a builder
  /// keyword: references to content built elsewhere (`rootExtras`, `self.items`, `extras()`), which
  /// the type check cannot see into. Item closures (a type's trailing `{ … }`) hold views, not toolbar
  /// content, and are skipped.
  static func bareReferences(inToolbarBlock block: String) throws -> [String] {
    var references: [String] = []
    var statement = ""
    var index = block.startIndex
    func finishStatement() {
      let text = statement.trimmingCharacters(in: .whitespaces)
      statement = ""
      guard let first = text.first, !text.hasPrefix(".") else { return }
      let word = String(text.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "#" })
      if first.isUppercase || builderKeywords.contains(word) { return }
      references.append(text)
    }
    while index < block.endIndex {
      let character = block[index]
      switch character {
      case "(":
        let close = try closing(index, in: block)
        statement += block[index...close]
        index = block.index(after: close)
        continue
      case "{":
        let opener = statement.trimmingCharacters(in: .whitespaces)
        let word = String(opener.prefix { $0.isLetter || $0 == "#" || $0 == "}" })
        if builderKeywords.contains(word) || opener.hasPrefix("}") {
          // A builder scope: its statements are checked like the block's own.
          statement = ""
        } else {
          // An item's closure: views, not toolbar content.
          index = block.index(after: try closing(index, in: block))
          continue
        }
      case "}":
        finishStatement()
        statement = "}"
      case "\n":
        finishStatement()
      default:
        statement.append(character)
      }
      index = block.index(after: index)
    }
    finishStatement()
    return references.filter { $0 != "}" }
  }

  /// Every keyed item in `code` must sit beside the title: `placement: .navigation`, however spelled.
  static func keyedItemsAwayFromTheTitle(in code: String) throws -> [String] {
    let navigation = try NSRegularExpression(pattern: #"placement:\s*(ToolbarItemPlacement)?\.navigation\b"#)
    var away: [String] = []
    var cursor = code.startIndex
    while let call = code.range(of: "RemeasuredToolbarItem(", range: cursor..<code.endIndex) {
      let open = code.index(before: call.upperBound)
      let close = try closing(open, in: code)
      let arguments = String(code[open...close])
      if navigation.firstMatch(in: arguments, range: NSRange(arguments.startIndex..., in: arguments)) == nil {
        away.append(arguments)
      }
      cursor = close
    }
    return away
  }

  /// Everything a root-level `.toolbar` must not hold, in words; empty when it builds only the title items.
  static func rootToolbarProblems(ofContentView source: String) throws -> [String] {
    let blocks = try toolbarBlocks(in: try rootModifiers(ofContentView: source))
    let code = blocks.joined(separator: "\n")
    var problems: [String] = []
    if !code.contains("WindowTitleMenu(") { problems.append("no WindowTitleMenu in the root toolbar: re-pin") }
    let unexpected = try builtTypes(in: code).subtracting(rootToolbarContent)
    if !unexpected.isEmpty { problems.append("builds \(unexpected.sorted())") }
    for block in blocks {
      problems += try bareReferences(inToolbarBlock: block).map { "holds \($0), content built elsewhere" }
    }
    problems += try keyedItemsAwayFromTheTitle(in: code).map { "a keyed item away from the title: \($0)" }
    return problems
  }

  /// The `@State` and `@StateObject` declarations in `source`, comments removed.
  static func stateDeclarations(in source: String) throws -> [String] {
    let declaration = try NSRegularExpression(pattern: #"@State(Object)?\s+(?:[a-z]+\s+)*(var|let)\s+\w+"#)
    let code = withoutComments(source)
    return declaration.matches(in: code, range: NSRange(code.startIndex..., in: code))
      .compactMap { Range($0.range, in: code).map { String(code[$0]) } }
  }
}
