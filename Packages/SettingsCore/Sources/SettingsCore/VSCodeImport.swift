import Foundation

/// Where VS Code keeps its user settings, and how a file is loaded (#73). Pure: the caller gives the home folder.
public enum VSCodeSettingsLocation {
  /// `~/Library/Application Support/Code/User/settings.json` for `home`.
  public static func defaultURL(home: URL) -> URL {
    home.appendingPathComponent("Library/Application Support/Code/User/settings.json")
  }

  /// The file's top-level settings, or why they cannot be read. Refuses a file over 1 MB before reading it.
  public static func load(_ url: URL) -> Result<[String: JSONCValue], JSONCReadError> {
    // Follow links first, so the checks see the real file. Only a regular file is read: a FIFO or a
    // device would block or never end.
    let resolved = url.resolvingSymlinksInPath()
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path),
      attributes[.type] as? FileAttributeType == .typeRegular
    else { return .failure(.malformed) }
    if let size = attributes[.size] as? Int, size > JSONCReader.maxBytes { return .failure(.tooLarge) }
    guard let data = try? Data(contentsOf: resolved) else { return .failure(.malformed) }
    return JSONCReader.read(data)
  }
}

/// A value the import will write through a Corc setter.
public enum VSCodeImportValue: Equatable, Sendable {
  case number(Int)
  case flag(Bool)
  case family(String)

  var shown: String {
    switch self {
    case .number(let value): "\(value)"
    case .flag(let on): on ? "On" : "Off"
    case .family(let name): name
    }
  }
}

/// One row of the preview: a Corc setting, what it is now and what Import would set.
public struct VSCodeImportChange: Equatable, Sendable {
  public let key: SettingKey
  public let name: String
  public let current: String
  public let new: String
  let value: VSCodeImportValue

  /// The font family this row sets, for the view's "not installed" check.
  public var familyName: String? {
    if case .family(let name) = value { return name }
    return nil
  }
}

/// What Import would do: the changed settings, and how many of the file's settings it leaves alone.
/// Only the allowlisted keys are ever looked at; no other key's value is kept here.
public struct VSCodeImportPlan: Equatable, Sendable {
  public let changes: [VSCodeImportChange]
  public let notImportedCount: Int
  /// Allowlisted keys the file sets to a value Corc can read, changed or not. Zero means the file has nothing to import.
  public let importableCount: Int

  public var isEmpty: Bool { changes.isEmpty }

  public var notImportedNote: String? {
    switch notImportedCount {
    case 0: nil
    case 1: "1 other setting was not imported."
    default: "\(notImportedCount) other settings were not imported."
    }
  }

  /// Writes every change through the store's own setters (they clamp). Returns how many were applied.
  @MainActor
  @discardableResult
  public func apply(to store: SettingsStore) -> Int {
    for change in changes {
      switch (change.key, change.value) {
      case (.editorFontSize, .number(let n)): store.editorFontSize = n
      case (.terminalFontSize, .number(let n)): store.terminalFontSize = n
      case (.editorWrapLines, .flag(let on)): store.editorWrapsLines = on
      case (.editorLineNumbers, .flag(let on)): store.editorShowsLineNumbers = on
      case (.terminalFontFamily, .family(let name)): store.terminalFont = .family(name)
      case (.editorFontFamily, .family(let name)): store.editorFont = .family(name)
      case (.editorTabSize, .number(let n)): store.editorTabSize = n
      case (.editorInsertSpaces, .flag(let on)): store.editorInsertSpaces = on
      case (.editorDetectIndentation, .flag(let on)): store.editorDetectIndentation = on
      default: break
      }
    }
    return changes.count
  }

  @MainActor
  /// `installedFamily` gives the installed spelling of a font family on this Mac ("menlo" gives
  /// "Menlo"), or nil. An editor font that is not installed is skipped and counted with the other
  /// settings left out (CT-262/263).
  public static func make(
    from settings: [String: JSONCValue], current store: SettingsStore,
    installedFamily: @Sendable (String) -> String?
  ) -> VSCodeImportPlan {
    make(
      from: settings,
      current: Current(
        editorFontSize: store.editorFontSize, terminalFontSize: store.terminalFontSize,
        wrapsLines: store.editorWrapsLines, showsLineNumbers: store.editorShowsLineNumbers,
        terminalFont: store.terminalFont, editorFont: store.editorFont, tabSize: store.editorTabSize,
        insertsSpaces: store.editorInsertSpaces, detectsIndentation: store.editorDetectIndentation),
      installedFamily: installedFamily)
  }

  /// The current Corc values the plan compares against.
  public struct Current: Equatable, Sendable {
    public let editorFontSize: Int
    public let terminalFontSize: Int
    public let wrapsLines: Bool
    public let showsLineNumbers: Bool
    public let terminalFont: TerminalFontSetting
    public let editorFont: EditorFontSetting
    public let tabSize: Int
    public let insertsSpaces: Bool
    public let detectsIndentation: Bool

    public init(
      editorFontSize: Int, terminalFontSize: Int, wrapsLines: Bool, showsLineNumbers: Bool,
      terminalFont: TerminalFontSetting, editorFont: EditorFontSetting, tabSize: Int, insertsSpaces: Bool,
      detectsIndentation: Bool
    ) {
      self.editorFontSize = editorFontSize
      self.terminalFontSize = terminalFontSize
      self.wrapsLines = wrapsLines
      self.showsLineNumbers = showsLineNumbers
      self.terminalFont = terminalFont
      self.editorFont = editorFont
      self.tabSize = tabSize
      self.insertsSpaces = insertsSpaces
      self.detectsIndentation = detectsIndentation
    }
  }

  public static func make(
    from settings: [String: JSONCValue], current: Current, installedFamily: @Sendable (String) -> String?
  ) -> VSCodeImportPlan {
    var changes: [VSCodeImportChange] = []
    var notImported = 0
    var importable = 0
    for (vsKey, raw) in settings.sorted(by: { $0.key < $1.key }) {
      guard let entry = VSCodeImportMap.entry(for: vsKey), var converted = entry.convert(raw) else {
        notImported += 1
        continue
      }
      if entry.key == .editorFontFamily, case .family(let name) = converted {
        guard let installed = installedFamily(name) else {
          notImported += 1
          continue
        }
        converted = .family(installed)
      }
      importable += 1
      if entry.currentValue(current) == converted { continue }
      changes.append(
        VSCodeImportChange(
          key: entry.key, name: entry.name, current: entry.currentText(current), new: converted.shown,
          value: converted))
    }
    return VSCodeImportPlan(changes: changes.sorted { $0.name < $1.name }, notImportedCount: notImported, importableCount: importable)
  }
}

/// The allowlist (#73, Chase's ruling Q8): a VS Code key, the Corc setting it means exactly, and the
/// exact value conversion. A key not here is ignored. VS Code theme names do not match a Corc theme,
/// so they are not mapped.
enum VSCodeImportMap {
  struct Entry: Sendable {
    let key: SettingKey
    let name: String
    let convert: @Sendable (JSONCValue) -> VSCodeImportValue?
    let currentText: @Sendable (VSCodeImportPlan.Current) -> String
    /// What Corc holds now, as the converted kind; nil for Automatic (never equal to an import).
    let currentValue: @Sendable (VSCodeImportPlan.Current) -> VSCodeImportValue?
  }

  static func entry(for vsCodeKey: String) -> Entry? { table[vsCodeKey] }

  static let table: [String: Entry] = [
    "editor.fontSize": Entry(
      key: .editorFontSize, name: "Editor font size", convert: fontSize,
      currentText: { "\($0.editorFontSize)" }, currentValue: { .number($0.editorFontSize) }),
    "terminal.integrated.fontSize": Entry(
      key: .terminalFontSize, name: "Terminal font size", convert: fontSize,
      currentText: { "\($0.terminalFontSize)" }, currentValue: { .number($0.terminalFontSize) }),
    "editor.wordWrap": Entry(
      key: .editorWrapLines, name: "Editor wrap lines", convert: onOff,
      currentText: { $0.wrapsLines ? "On" : "Off" }, currentValue: { .flag($0.wrapsLines) }),
    "editor.lineNumbers": Entry(
      key: .editorLineNumbers, name: "Editor line numbers", convert: onOff,
      currentText: { $0.showsLineNumbers ? "On" : "Off" }, currentValue: { .flag($0.showsLineNumbers) }),
    "editor.fontFamily": Entry(
      key: .editorFontFamily, name: "Editor font", convert: firstFamily,
      currentText: { current in
        if case .family(let name) = current.editorFont { return name }
        return "Automatic"
      },
      currentValue: { current in
        if case .family(let name) = current.editorFont { return .family(name) }
        return nil
      }),
    "editor.tabSize": Entry(
      key: .editorTabSize, name: "Editor tab size", convert: tabSize,
      currentText: { "\($0.tabSize)" }, currentValue: { .number($0.tabSize) }),
    "editor.insertSpaces": Entry(
      key: .editorInsertSpaces, name: "Editor insert spaces", convert: boolean,
      currentText: { $0.insertsSpaces ? "On" : "Off" }, currentValue: { .flag($0.insertsSpaces) }),
    "editor.detectIndentation": Entry(
      key: .editorDetectIndentation, name: "Editor detect indentation", convert: boolean,
      currentText: { $0.detectsIndentation ? "On" : "Off" }, currentValue: { .flag($0.detectsIndentation) }),
    "terminal.integrated.fontFamily": Entry(
      key: .terminalFontFamily, name: "Terminal font", convert: family,
      currentText: { current in
        if case .family(let name) = current.terminalFont { return name }
        return "Automatic"
      },
      currentValue: { current in
        if case .family(let name) = current.terminalFont { return .family(name) }
        return nil
      }),
  ]

  /// A whole number, clamped as the setter clamps it. A fraction is not a point size Corc keeps: skipped.
  private static func fontSize(_ raw: JSONCValue) -> VSCodeImportValue? {
    guard case .number(let value) = raw, value == value.rounded(), value > 0, value < 1e9 else { return nil }
    let range = SettingDefaults.fontSizeRange
    return .number(min(max(Int(value), range.lowerBound), range.upperBound))
  }

  /// `"on"` and `"off"` only. VS Code's other values (`"wordWrapColumn"`, `"relative"`) have no Corc meaning.
  private static func onOff(_ raw: JSONCValue) -> VSCodeImportValue? {
    guard case .string(let text) = raw else { return nil }
    switch text {
    case "on": return .flag(true)
    case "off": return .flag(false)
    default: return nil
    }
  }

  /// A whole number of spaces, clamped as the setter clamps it. VS Code's `"auto"` has no Corc meaning: skipped.
  private static func tabSize(_ raw: JSONCValue) -> VSCodeImportValue? {
    guard case .number(let value) = raw, value == value.rounded(), value > 0, value < 1e9 else { return nil }
    let range = SettingDefaults.tabSizeRange
    return .number(min(max(Int(value), range.lowerBound), range.upperBound))
  }

  /// A JSON `true` or `false`. VS Code's other values (`"auto"`) have no Corc meaning.
  private static func boolean(_ raw: JSONCValue) -> VSCodeImportValue? {
    guard case .bool(let on) = raw else { return nil }
    return .flag(on)
  }

  /// The first name of a font list: `"Menlo, Monaco, 'Courier New', monospace"` gives `Menlo`. A name in
  /// quotes may hold a comma. A generic name (`monospace`) is not an installed family: skipped.
  private static func firstFamily(_ raw: JSONCValue) -> VSCodeImportValue? {
    guard case .string(let text) = raw else { return nil }
    return family(.string(firstListEntry(of: text)))
  }

  private static func firstListEntry(of text: String) -> String {
    var quote: Character?
    var entry = ""
    for character in text {
      if let open = quote {
        if character == open { quote = nil }
      } else if character == "'" || character == "\"" {
        quote = character
      } else if character == "," {
        break
      }
      entry.append(character)
    }
    return entry
  }

  private static let maxFamilyLength = 128
  /// CSS generic names are not an installed family.
  private static let genericFamilies: Set<String> = [
    "monospace", "serif", "sans-serif", "ui-monospace", "system-ui", "cursive", "fantasy",
  ]

  /// One family name. A list (`"Menlo, monospace"`) is a fallback chain Corc cannot keep: skipped.
  private static func family(_ raw: JSONCValue) -> VSCodeImportValue? {
    guard case .string(let text) = raw else { return nil }
    var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
    if name.count >= 2, let first = name.first, first == "'" || first == "\"", name.last == first {
      name = String(name.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard !name.isEmpty, name.count <= maxFamilyLength, !name.contains(","), !name.contains("'"),
      !name.contains("\""), !genericFamilies.contains(name.lowercased()),
      !name.unicodeScalars.contains(where: { [.control, .format].contains($0.properties.generalCategory) })
    else { return nil }
    return .family(name)
  }
}
