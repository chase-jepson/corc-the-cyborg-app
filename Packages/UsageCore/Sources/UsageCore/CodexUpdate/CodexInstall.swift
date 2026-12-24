import Foundation

/// The Codex CLI that Corc launches: how it was installed and its version, read from the files
/// its installer put next to it. No process runs. The executable's links are followed to the real
/// file, `<package>/bin/<name>`:
/// - Codex's release package — Homebrew's cask, and any install from the release archive — has
///   `<package>/codex-package.json` with its `version` (codex-cli 0.157.1, layoutVersion 1). In a
///   `Caskroom/codex/<version>` folder it is Homebrew's cask (Homebrew has no `codex` formula).
/// - npm's package has `<package>/package.json`, named `@openai/codex`, with its `version`. In a global
///   `lib/node_modules` folder it is npm's (bun, pnpm and Yarn keep theirs elsewhere).
///
/// Anything else is not read. A Codex whose version Corc cannot read never gets a note.
public struct CodexInstall: Sendable, Equatable {
  /// How Codex was installed, which says how to update it and where to ask for the newest version.
  public enum Kind: String, Sendable, Equatable, Codable {
    case homebrewCask
    case npm
    case other
  }

  public let kind: Kind
  public let version: CodexVersion

  public init(kind: Kind, version: CodexVersion) {
    self.kind = kind
    self.version = version
  }

  /// The shell command that updates this install: the one Codex's own update dialog offers (its
  /// codex-cli 0.157.1 binary names them). nil when Corc cannot tell which one applies.
  public var updateCommand: String? {
    switch kind {
    case .homebrewCask: "brew upgrade --cask codex"
    case .npm: "npm install -g @openai/codex"
    case .other: nil
    }
  }

  static let releaseManifestName = "codex-package.json"
  static let npmManifestName = "package.json"
  static let npmPackageName = "@openai/codex"
  /// Path endings of the package folder that name the install.
  static let caskroomFolders = ["Caskroom", "codex"]
  static let npmGlobalFolders = ["lib", "node_modules", "@openai", "codex"]
  /// A real manifest is a few hundred bytes; a larger file is not read.
  static let manifestByteLimit = 64 * 1_024

  /// The install at `executablePath` (the path Corc launches, links and all), read now; nil when
  /// its version cannot be read.
  public static func read(executablePath: String) -> CodexInstall? {
    guard !executablePath.isEmpty else { return nil }
    let executable = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
    let bin = executable.deletingLastPathComponent()
    guard bin.lastPathComponent == "bin" else { return nil }
    let package = bin.deletingLastPathComponent()
    let folders = package.pathComponents

    let release = JSONFile.object(
      at: package.appendingPathComponent(releaseManifestName), byteLimit: manifestByteLimit)
    if let version = release.flatMap(Self.version(in:)) {
      let isCask = folders.dropLast().suffix(caskroomFolders.count).elementsEqual(caskroomFolders)
      return CodexInstall(kind: isCask ? .homebrewCask : .other, version: version)
    }
    let npm = JSONFile.object(at: package.appendingPathComponent(npmManifestName), byteLimit: manifestByteLimit)
    if let npm, npm["name"] as? String == npmPackageName, let version = Self.version(in: npm) {
      let isNPM = folders.suffix(npmGlobalFolders.count).elementsEqual(npmGlobalFolders)
      return CodexInstall(kind: isNPM ? .npm : .other, version: version)
    }
    return nil
  }

  private static func version(in manifest: [String: Any]) -> CodexVersion? {
    (manifest["version"] as? String).flatMap(CodexVersion.init)
  }
}

/// Reads small JSON files and replies.
enum JSONFile {
  /// The top-level object of a regular file of at most `byteLimit` bytes; nil for anything else.
  static func object(at url: URL, byteLimit: Int) -> [String: Any]? {
    guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
      let handle = try? FileHandle(forReadingFrom: url)
    else { return nil }
    defer { try? handle.close() }
    guard let data = try? handle.read(upToCount: byteLimit + 1), data.count <= byteLimit else { return nil }
    return object(in: data)
  }

  /// The top-level object of `data`; nil when it is not a JSON object.
  static func object(in data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }
}
