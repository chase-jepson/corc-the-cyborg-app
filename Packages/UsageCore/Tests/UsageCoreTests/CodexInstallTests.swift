import UsageCore
import XCTest

/// `CodexInstall` reads the files Codex's installer left, laid out as on this Mac (2026-10-02):
/// `/opt/homebrew/bin/codex` → `/opt/homebrew/Caskroom/codex/0.157.1/bin/codex`, with
/// `codex-package.json` beside `bin`; and npm's `<prefix>/bin/codex` → `../lib/node_modules/@openai/codex/bin/codex.js`.
final class CodexInstallTests: XCTestCase {
  private var root: URL!

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("CodexInstallTests.\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: root)
  }

  /// This Mac's real `codex-package.json` (Homebrew cask 0.157.1).
  static let releaseManifest = """
    {
      "layoutVersion": 1,
      "version": "0.157.1",
      "target": "aarch64-apple-darwin",
      "variant": "codex",
      "entrypoint": "bin/codex",
      "resourcesDir": "codex-resources",
      "pathDir": "codex-path"
    }
    """

  /// Makes `<root>/<package>/bin/<name>` with `manifest` beside `bin`, and a link to it at
  /// `<root>/<link>` — to `relativeDestination` when given, as npm links, else to the full path.
  /// Returns the link's path.
  @discardableResult
  static func makeInstall(
    in root: URL, package: String, name: String = "codex", manifestName: String = "codex-package.json",
    manifest: String? = releaseManifest, link: String, relativeDestination: String? = nil
  ) throws -> String {
    let packageURL = root.appendingPathComponent(package, isDirectory: true)
    let bin = packageURL.appendingPathComponent("bin", isDirectory: true)
    try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
    let executable = bin.appendingPathComponent(name)
    try Data("#!/bin/sh\n".utf8).write(to: executable)
    if let manifest { try Data(manifest.utf8).write(to: packageURL.appendingPathComponent(manifestName)) }
    let linkURL = root.appendingPathComponent(link)
    try FileManager.default.createDirectory(
      at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(
      atPath: linkURL.path, withDestinationPath: relativeDestination ?? executable.path)
    return linkURL.path
  }

  static func npmManifest(name: String = "@openai/codex", version: String = "0.160.0") -> String {
    #"{"name": "\#(name)", "version": "\#(version)", "bin": {"codex": "bin/codex.js"}}"#
  }

  /// ⟲ Homebrew's cask: the link leads into `Caskroom/codex/<version>`, and the update is the command
  /// Codex's own dialog offers.
  func testAHomebrewCaskInstall() throws {
    let link = try Self.makeInstall(in: root, package: "homebrew/Caskroom/codex/0.157.1", link: "homebrew/bin/codex")

    let install = try XCTUnwrap(CodexInstall.read(executablePath: link))

    XCTAssertEqual(install, CodexInstall(kind: .homebrewCask, version: CodexVersion(major: 0, minor: 157, patch: 1)))
    XCTAssertEqual(install.updateCommand, "brew upgrade --cask codex")
  }

  /// ⟲ The release package anywhere else is "other": CommandOS cannot tell how to update it.
  func testAReleasePackageOutsideHomebrewIsOther() throws {
    let link = try Self.makeInstall(in: root, package: "opt/codex-0.157.1", link: "local/bin/codex")

    let install = try XCTUnwrap(CodexInstall.read(executablePath: link))

    XCTAssertEqual(install.kind, .other)
    XCTAssertNil(install.updateCommand)
  }

  /// ⟲ npm's global package, through npm's relative link.
  func testAnNPMInstall() throws {
    let link = try Self.makeInstall(
      in: root, package: "node/lib/node_modules/@openai/codex", name: "codex.js", manifestName: "package.json",
      manifest: Self.npmManifest(), link: "node/bin/codex",
      relativeDestination: "../lib/node_modules/@openai/codex/bin/codex.js")

    let install = try XCTUnwrap(CodexInstall.read(executablePath: link))

    XCTAssertEqual(install, CodexInstall(kind: .npm, version: CodexVersion(major: 0, minor: 160, patch: 0)))
    XCTAssertEqual(install.updateCommand, "npm install -g @openai/codex")
  }

  /// ⟲ The same package kept by another tool (bun here) is "other", never npm's command.
  func testTheNPMPackageOutsideNPMsGlobalFolderIsOther() throws {
    let link = try Self.makeInstall(
      in: root, package: "bun/install/global/node_modules/@openai/codex", name: "codex.js",
      manifestName: "package.json", manifest: Self.npmManifest(), link: "bun/bin/codex")

    XCTAssertEqual(try XCTUnwrap(CodexInstall.read(executablePath: link)).kind, .other)
  }

  /// ⟲ Without a manifest, or with one that is not Codex's, the version is unknown.
  func testNoVersionWithoutCodexsManifest() throws {
    let bare = try Self.makeInstall(in: root, package: "bare", manifest: nil, link: "bare-link/codex")
    let otherPackage = try Self.makeInstall(
      in: root, package: "node/lib/node_modules/@openai/other", name: "codex.js", manifestName: "package.json",
      manifest: Self.npmManifest(name: "@openai/other"), link: "other-link/codex")
    let badVersion = try Self.makeInstall(
      in: root, package: "beta/Caskroom/codex/0.158.0-beta", manifest: #"{"version": "0.158.0-beta.1"}"#,
      link: "beta-link/codex")

    XCTAssertNil(CodexInstall.read(executablePath: bare))
    XCTAssertNil(CodexInstall.read(executablePath: otherPackage))
    XCTAssertNil(CodexInstall.read(executablePath: badVersion))
    XCTAssertNil(CodexInstall.read(executablePath: ""))
    XCTAssertNil(CodexInstall.read(executablePath: root.appendingPathComponent("missing/bin/codex").path))
  }

  /// ⟲ The executable must sit in `bin`, or the folder above it is not its package.
  func testAnExecutableOutsideBinIsNotRead() throws {
    let package = root.appendingPathComponent("flat", isDirectory: true)
    try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
    try Data("#!/bin/sh\n".utf8).write(to: package.appendingPathComponent("codex"))
    try Data(Self.releaseManifest.utf8).write(to: root.appendingPathComponent("codex-package.json"))

    XCTAssertNil(CodexInstall.read(executablePath: package.appendingPathComponent("codex").path))
  }

  /// ⟲ A manifest over 64 KB is not read, whatever it holds — even one that would parse, cut at the limit
  /// (the padding follows the closing brace, so the first 64 KB are valid JSON).
  func testAnOversizedManifestIsNotRead() throws {
    let padded = #"{"version": "0.157.1"}"# + String(repeating: " ", count: 64 * 1_024)
    let link = try Self.makeInstall(in: root, package: "big/Caskroom/codex/0.157.1", manifest: padded, link: "big/bin/codex")

    XCTAssertNil(CodexInstall.read(executablePath: link))
  }
}
