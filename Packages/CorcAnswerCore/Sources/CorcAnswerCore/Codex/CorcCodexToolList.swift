import Foundation
@_spi(CorcAnswer) import PlaybookRunner

/// Corc's own Codex tool lists (plan §4.5, §4.5b; item 5): one locked model catalog per exact Codex
/// version, each with its provenance, in this package's own resource folder (`CorcCodexToolLists/`).
/// SEPARATE from the audit's lists: a Corc pin never counts as audit-proven, and an audit pin never
/// lets Corc call Codex — only a Corc re-check (§4.5b) adds an entry here. A version with no entry makes
/// no `codex exec`: the local Help lookup answers.
public struct CorcCodexToolList: Equatable, Sendable {
  public let version: AuditCLIVersion
  /// The catalog's file name in `CorcCodexToolLists/`.
  public let fileName: String
  /// The file's SHA-256: Codex gets only the file that was pinned, byte for byte.
  public let sha256: String
  /// The derive record (`Scripts/codex-tool-list.sh derive`, `record`), from the repository root.
  public let deriveRecord: String
  /// The dated evidence that proved Corc's fenced argv on this version, from the repository root.
  public let evidence: String

  public static let pinned = [
    CorcCodexToolList(
      version: AuditCLIVersion(major: 0, minor: 164, patch: 0), fileName: "codex-cli-0.164.0.json",
      sha256: "c6bc0f7a5a8a20d58d0048c5e219bc6307a274090102d6b8a41f7d2b9862d57c",
      deriveRecord: "docs/evidence/corc-headless-probe/codex-tool-list-0.164.0/corc-codex-cli-0.164.0.record.json",
      evidence: "docs/evidence/corc-headless-probe-2026-10-26.md"),
  ]
  /// SwiftPM's name for this package's resource bundle.
  public static let resourceBundleName = "CorcAnswerCore_CorcAnswerCore.bundle"
  public static let folderName = "CorcCodexToolLists"

  /// The app's Resources folder (the Xcode-built app), and beside the binary that links this package
  /// (`swift test`). SwiftPM's `Bundle.module` would crash when the bundle is missing; with this lookup a
  /// missing bundle gives no catalog, so the Codex call is `.failed` (the README tells I0 to ship
  /// `CorcAnswerCore_CorcAnswerCore.bundle`).
  public static var defaultSearchFolders: [URL] {
    let code = Bundle(for: BundleToken.self)
    return [Bundle.main.resourceURL, Bundle.main.bundleURL, code.resourceURL, code.bundleURL.deletingLastPathComponent()]
      .compactMap { $0 }
  }

  /// The list for the exact version a `codex --version` line names (`codex-cli x.y.z`); nil for any
  /// other line or version.
  public static func list(forVersionLine line: String, in lists: [CorcCodexToolList] = pinned) -> CorcCodexToolList? {
    let words = line.split(whereSeparator: \.isWhitespace)
    guard words.count == 2, words[0] == "codex-cli", let version = AuditCLIVersion(reported: String(words[1])) else {
      return nil
    }
    return lists.first { $0.version == version }
  }

  /// The pinned file in this package's bundle, for the seam to check byte for byte; nil when the bundle
  /// or the file is missing.
  func catalog(searching folders: [URL] = CorcCodexToolList.defaultSearchFolders) -> CorcCodexCatalog? {
    let bundles = folders.lazy.map { $0.appendingPathComponent(Self.resourceBundleName) }
    guard let bundle = bundles.first(where: { FileManager.default.fileExists(atPath: $0.path) }).flatMap(Bundle.init(url:)),
      let file = bundle.url(forResource: fileName, withExtension: nil, subdirectory: Self.folderName)
    else { return nil }
    return CorcCodexCatalog(version: version, file: file, sha256: sha256)
  }
}

/// Finds the binary this package is linked into.
private final class BundleToken {}
