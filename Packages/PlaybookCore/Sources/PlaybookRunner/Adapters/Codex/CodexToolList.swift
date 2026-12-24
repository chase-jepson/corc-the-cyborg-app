import CryptoKit
import Foundation

/// Codex's locked tool list for audits (Chase's R29, 2026-10-03): a model catalog pinned per exact
/// Codex version and passed as `-c model_catalog_json`. It is that version's own catalog (`codex debug
/// models --bundled`) with `tool_mode` and `multi_agent_version` null on every model, and nothing else
/// changed (`docs/evidence/codex-tool-lock-2026-10-03.md`). With both null, PP9.1's headless run saw no
/// code mode (its host runs outside Seatbelt, gap 1) and no collaboration tools (`spawn_agent` prints no
/// stream item, gap 3): only the shell tools, offered directly and run under `sandbox-exec`
/// (`docs/evidence/codex-audit-fence-gaps/code-mode-and-collab-off.json`).
///
/// A Codex version with no list here does not run an audit: each update needs a new list, re-derived
/// and pinned with its argv re-proved.
public struct CodexToolList: Equatable, Sendable {
  public let version: AuditCLIVersion
  /// The catalog's file name in the resource bundle's `CodexToolLists` folder.
  public let fileName: String
  /// The file's SHA-256: a run passes Codex only the file that was pinned, byte for byte.
  public let sha256: String

  /// One list per exact version.
  public static let pinned = [
    CodexToolList(
      version: AuditCLIVersion(major: 0, minor: 157, patch: 1), fileName: "codex-cli-0.157.1.json",
      sha256: "9a1c0b23124d746e11c59b7f9d84bae6fee236eac6a66870c36eee608db8d1fc"),
  ]
  /// Whether `sha256` is an audit pin's file. Corc's seam (`CorcCodexFence`) refuses such a catalog, so an
  /// audit pin never enables Corc's Codex leg.
  static func isAuditPin(sha256: String) -> Bool {
    pinned.contains { $0.sha256 == sha256 }
  }

  /// The catalog fields a locked model has, each JSON null.
  public static let lockedFields = ["tool_mode", "multi_agent_version"]
  /// SwiftPM's name for PlaybookRunner's resource bundle.
  public static let resourceBundleName = "PlaybookCore_PlaybookRunner.bundle"
  public static let folderName = "CodexToolLists"

  /// The app's Resources folder (the Xcode-built app), and beside the binary that links PlaybookRunner
  /// (`swift test`). SwiftPM's `Bundle.module` would crash when the bundle is missing; this lookup makes
  /// it a refused run.
  public static var defaultSearchFolders: [URL] {
    let code = Bundle(for: BundleToken.self)
    return [Bundle.main.resourceURL, Bundle.main.bundleURL, code.resourceURL, code.bundleURL.deletingLastPathComponent()]
      .compactMap { $0 }
  }

  /// The catalog file to pass Codex for `model`: found in the resource bundle, its SHA-256 the pinned
  /// one, and `model` in it once with every locked field null. Anything else refuses the run (fail
  /// closed): Codex runs a model it has no entry for on fallback settings, which nothing here locks.
  func catalogFile(for model: String, searching folders: [URL]) throws(AuditCommandError) -> URL {
    let bundles = folders.lazy.map { $0.appendingPathComponent(Self.resourceBundleName) }
    guard let bundle = bundles.first(where: { FileManager.default.fileExists(atPath: $0.path) }).flatMap(Bundle.init(url:)),
      let file = bundle.url(forResource: fileName, withExtension: nil, subdirectory: Self.folderName)
    else { throw .toolListUnreadable(version.description) }
    return try Self.checkedCatalog(file, sha256: sha256, model: model, version: version)
  }

  /// The lock check (R29) on one catalog file, the one code path for an audit list (`catalogFile`) and
  /// for a Corc list (`CorcCodexFence`, step 6 K1, whose lists live in CorcAnswerCore): its SHA-256 is
  /// `sha256`, and `model` is in it once with every locked field null. Anything else refuses.
  static func checkedCatalog(
    _ file: URL, sha256: String, model: String, version: AuditCLIVersion
  ) throws(AuditCommandError) -> URL {
    guard let data = FileManager.default.contents(atPath: file.path), Self.sha256(of: data) == sha256,
      let models = Self.models(in: data)
    else { throw .toolListUnreadable(version.description) }
    let entries = models.filter { $0["slug"] as? String == model }
    guard entries.count == 1, Self.isLocked(entries[0]) else { throw .modelNotInToolList(model, version.description) }
    return file
  }

  /// The catalog's `models` list; nil when the file is not that shape.
  static func models(in data: Data) -> [[String: Any]]? {
    let catalog = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    return catalog?["models"] as? [[String: Any]]
  }

  /// Every locked field is there and null: a missing one is not taken as null.
  static func isLocked(_ model: [String: Any]) -> Bool {
    lockedFields.allSatisfy { model[$0] is NSNull }
  }

  static func sha256(of data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

/// Finds the binary PlaybookRunner is linked into.
private final class BundleToken {}
