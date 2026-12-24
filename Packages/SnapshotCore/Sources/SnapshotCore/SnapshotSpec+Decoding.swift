import Foundation

extension SnapshotSpec {
  /// The limits a spec must stay inside.
  public static let settleRange = 0.0...30.0
  public static let timeoutRange = 10.0...900.0
  public static let scales = [1, 2]
  public static let maximumProjects = 8
  public static let maximumPanes = 8
  public static let maximumPaneLabelLength = 40

  /// Parses and checks `spec.json`. Missing fields take `standard`'s values; unknown keys, bad
  /// values and out-of-range numbers are refused with a message that names the field.
  public static func decode(from data: Data) throws -> SnapshotSpec {
    let spec: SnapshotSpec
    do {
      spec = try JSONDecoder().decode(SnapshotSpec.self, from: data)
    } catch let error as DecodingError {
      throw SnapshotSpecError(Self.describe(error))
    } catch let error as SnapshotSpecError {
      throw error
    } catch {
      throw SnapshotSpecError("spec.json is not valid JSON: \(error.localizedDescription)")
    }
    try spec.validate()
    return spec
  }

  /// Every rule a spec must meet; the first one broken is thrown.
  public func validate() throws {
    try Self.require(!surfaces.isEmpty, "surfaces must list at least one surface")
    try Self.require(Set(surfaces).count == surfaces.count, "surfaces lists a surface twice")
    try Self.require(!appearances.isEmpty, "appearances must list light, dark, or both")
    try Self.require(Set(appearances).count == appearances.count, "appearances lists an appearance twice")
    try Self.require(
      !surfaces.contains(where: \.takesWindowSizes) || !workspaceSizes.isEmpty,
      "workspaceSizes must list a size for the workspace and Playbooks")
    try Self.require(Set(workspaceSizes).count == workspaceSizes.count, "workspaceSizes lists a size twice")
    for size in workspaceSizes {
      try Self.require(
        SnapshotSize.widths.contains(size.width) && SnapshotSize.heights.contains(size.height),
        "workspace size \(size) is outside \(SnapshotSize.widths.lowerBound)...\(SnapshotSize.widths.upperBound) x "
          + "\(SnapshotSize.heights.lowerBound)...\(SnapshotSize.heights.upperBound)")
    }
    try Self.require(Self.scales.contains(scale), "scale must be 1 or 2")
    try Self.require(Self.settleRange.contains(settleSeconds), "settleSeconds must be 0...30")
    try Self.require(Self.timeoutRange.contains(timeoutSeconds), "timeoutSeconds must be 10...900")
    try Self.require(defaults.keys.allSatisfy { !$0.isEmpty }, "defaults has an empty key")
    try fixture.validate()
  }

  static func require(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw SnapshotSpecError(message()) }
  }

  private static func describe(_ error: DecodingError) -> String {
    func path(_ context: DecodingError.Context) -> String {
      let keys = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }
      return keys.isEmpty ? "spec" : keys.joined(separator: ".")
    }
    switch error {
    case .dataCorrupted(let context):
      return context.codingPath.isEmpty
        ? "spec.json is not valid JSON" : "\(path(context)): \(context.debugDescription)"
    case .typeMismatch(let type, let context):
      return "\(path(context)): expected \(type)"
    case .valueNotFound(let type, let context):
      return "\(path(context)): expected \(type), found null"
    case .keyNotFound(let key, let context):
      return "\(path(context)): missing \(key.stringValue)"
    @unknown default:
      return "spec.json could not be read: \(error)"
    }
  }
}

extension SnapshotFixtureSpec {
  func validate() throws {
    try SnapshotSpec.require(!projects.isEmpty, "fixture.projects must list at least one project")
    try SnapshotSpec.require(
      projects.count <= SnapshotSpec.maximumProjects, "fixture.projects lists more than \(SnapshotSpec.maximumProjects)")
    try SnapshotSpec.require(Set(projects).count == projects.count, "fixture.projects lists a name twice")
    for name in projects {
      try SnapshotSpec.require(
        Self.isFolderName(name), "fixture.projects: \"\(name)\" must be a plain folder name (letters, digits, . _ -)")
    }
    if let openFile {
      try SnapshotSpec.require(
        Self.isRelativeInside(openFile), "fixture.openFile must be a path inside the project, with no .. or leading /")
    }
    try SnapshotSpec.require(
      panes.count <= SnapshotSpec.maximumPanes, "fixture.panes lists more than \(SnapshotSpec.maximumPanes)")
    for pane in panes {
      let label = pane.label.trimmingCharacters(in: .whitespacesAndNewlines)
      try SnapshotSpec.require(
        !label.isEmpty && label.count <= SnapshotSpec.maximumPaneLabelLength,
        "fixture.panes: a label must be 1...\(SnapshotSpec.maximumPaneLabelLength) characters")
      try SnapshotSpec.require(
        !pane.script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "fixture.panes: a script is empty")
      if let project = pane.project {
        try SnapshotSpec.require(
          projects.contains(project), "fixture.panes: project \"\(project)\" is not one of fixture.projects")
      }
    }
  }

  /// A single path component a fixture folder can safely be named: no separators, no dot-only names.
  static func isFolderName(_ name: String) -> Bool {
    guard let first = name.unicodeScalars.first, name.unicodeScalars.count <= 64 else { return false }
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
    return name.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
      && CharacterSet.alphanumerics.contains(first)
  }

  /// A relative path that stays inside its folder.
  static func isRelativeInside(_ path: String) -> Bool {
    let components = path.split(separator: "/", omittingEmptySubsequences: false)
    return !path.isEmpty && !path.hasPrefix("/") && !components.contains("..") && !components.contains("")
  }
}

// MARK: - Strict Decodable

/// Any JSON object key, so a decoder can see (and refuse) keys it does not know.
private struct AnyKey: CodingKey {
  let stringValue: String
  var intValue: Int? { nil }

  init(_ string: String) { stringValue = string }
  init?(stringValue: String) { self.stringValue = stringValue }
  init?(intValue: Int) { nil }
}

extension KeyedDecodingContainer where Key == AnyKey {
  fileprivate func refuseUnknownKeys(_ known: [String], in place: String) throws {
    let unknown = allKeys.map(\.stringValue).filter { !known.contains($0) }.sorted()
    guard unknown.isEmpty else {
      throw SnapshotSpecError(
        "\(place): unknown key \(unknown.map { "\"\($0)\"" }.joined(separator: ", ")) "
          + "(known: \(known.joined(separator: ", ")))")
    }
  }

  fileprivate func value<T: Decodable>(_ key: String, or fallback: T) throws -> T {
    try decodeIfPresent(T.self, forKey: AnyKey(key)) ?? fallback
  }
}

extension SnapshotSpec: Decodable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: AnyKey.self)
    try container.refuseUnknownKeys(
      ["surfaces", "appearances", "workspaceSizes", "scale", "settleSeconds", "timeoutSeconds", "defaults", "fixture"],
      in: "spec")
    let standard = Self.standard
    self.init(
      surfaces: try container.value("surfaces", or: standard.surfaces),
      appearances: try container.value("appearances", or: standard.appearances),
      workspaceSizes: try container.value("workspaceSizes", or: standard.workspaceSizes),
      scale: try container.value("scale", or: standard.scale),
      settleSeconds: try container.value("settleSeconds", or: standard.settleSeconds),
      timeoutSeconds: try container.value("timeoutSeconds", or: standard.timeoutSeconds),
      defaults: try container.value("defaults", or: standard.defaults),
      fixture: try container.value("fixture", or: standard.fixture))
  }
}

extension SnapshotFixtureSpec: Decodable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: AnyKey.self)
    try container.refuseUnknownKeys(["projects", "openFile", "panes"], in: "fixture")
    let standard = SnapshotSpec.standard.fixture
    // An explicit null closes the standard file; a missing key keeps it.
    let openFile: String? =
      container.contains(AnyKey("openFile"))
      ? try container.decodeIfPresent(String.self, forKey: AnyKey("openFile")) : standard.openFile
    self.init(
      projects: try container.value("projects", or: standard.projects),
      openFile: openFile,
      panes: try container.value("panes", or: standard.panes))
  }
}

extension SnapshotPaneSpec: Decodable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: AnyKey.self)
    try container.refuseUnknownKeys(["kind", "label", "script", "project"], in: "fixture.panes")
    let kind = try container.value("kind", or: Kind.shell)
    self.init(
      kind: kind,
      label: try container.value("label", or: kind == .shell ? "zsh" : "agent"),
      script: try container.decode(String.self, forKey: AnyKey("script")),
      project: try container.decodeIfPresent(String.self, forKey: AnyKey("project")))
  }
}

extension SnapshotPaneSpec.Kind: Decodable {
  public init(from decoder: any Decoder) throws {
    self = try decodeRawValue(from: decoder, what: "pane kind")
  }
}

extension SnapshotSurface: Decodable {
  public init(from decoder: any Decoder) throws {
    self = try decodeRawValue(from: decoder, what: "surface")
  }
}

extension SnapshotAppearance: Decodable {
  public init(from decoder: any Decoder) throws {
    self = try decodeRawValue(from: decoder, what: "appearance")
  }
}

extension SnapshotSize: Decodable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    let text = try container.decode(String.self)
    guard let size = SnapshotSize(parsing: text) else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "\"\(text)\" is not a size like \"1280x820\"")
    }
    self = size
  }
}

extension SnapshotDefaultValue: Decodable {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let value = try? container.decode(Bool.self) {
      self = .bool(value)
    } else if let value = try? container.decode(Int.self) {
      self = .int(value)
    } else if let value = try? container.decode(Double.self) {
      self = .double(value)
    } else if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode([String].self) {
      self = .strings(value)
    } else {
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "a default must be a bool, number, string, or array of strings")
    }
  }
}

private func decodeRawValue<T: RawRepresentable & CaseIterable>(from decoder: any Decoder, what: String) throws -> T
where T.RawValue == String {
  let container = try decoder.singleValueContainer()
  let text = try container.decode(String.self)
  guard let value = T(rawValue: text) else {
    let known = T.allCases.map(\.rawValue).joined(separator: ", ")
    throw DecodingError.dataCorruptedError(in: container, debugDescription: "unknown \(what) \"\(text)\" (known: \(known))")
  }
  return value
}
