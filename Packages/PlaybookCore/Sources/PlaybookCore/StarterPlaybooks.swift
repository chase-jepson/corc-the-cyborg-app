import Foundation

/// A starter playbook that ships in PlaybookCore's resource bundle (plan §4): `Starters/<id>/PLAYBOOK.md`.
public struct StarterPlaybook: Equatable, Sendable {
  /// The folder name it is added under.
  public let id: String
  /// The `PLAYBOOK.md` bytes, written as they are.
  public let contents: Data
}

public enum StarterPlaybooksError: Error, Equatable, CustomStringConvertible {
  /// No `PlaybookCore_PlaybookCore.bundle` next to the app or the code that links PlaybookCore.
  case resourceBundleMissing
  case starterMissing(String)

  public var description: String {
    switch self {
    case .resourceBundleMissing: "The starter playbooks bundle (\(StarterPlaybooks.resourceBundleName)) is missing from the app."
    case .starterMissing(let id): "The starter playbook \(id) is missing from the app."
    }
  }
}

/// The 4 starters (plan §4, D4). Adding one writes a file only; its state starts Off (D11) because
/// state is never in the file.
public enum StarterPlaybooks {
  /// SwiftPM's name for PlaybookCore's resource bundle.
  public static let resourceBundleName = "PlaybookCore_PlaybookCore.bundle"
  /// In the plan's order.
  public static let ids = ["architecture-scalability", "security", "new-engineer-review", "docs-drift"]

  /// The app's Resources folder (the Xcode-built app), and beside the binary that links PlaybookCore
  /// (`swift test`). SwiftPM's `Bundle.module` would crash when the bundle is missing; this makes it
  /// an error the Add Starter sheet can show.
  public static var defaultSearchFolders: [URL] {
    let code = Bundle(for: BundleToken.self)
    return [Bundle.main.resourceURL, Bundle.main.bundleURL, code.resourceURL, code.bundleURL.deletingLastPathComponent()]
      .compactMap { $0 }
  }

  public static func bundled(searching folders: [URL] = defaultSearchFolders) throws -> [StarterPlaybook] {
    let bundles = folders.lazy.map { $0.appendingPathComponent(resourceBundleName) }
    guard let bundle = bundles.first(where: { FileManager.default.fileExists(atPath: $0.path) }).flatMap(Bundle.init(url:)),
      let folder = bundle.url(forResource: "Starters", withExtension: nil)
    else { throw StarterPlaybooksError.resourceBundleMissing }
    return try ids.map { id in
      let file = folder.appendingPathComponent(id).appendingPathComponent(PlaybookParser.fileName)
      guard let contents = FileManager.default.contents(atPath: file.path) else {
        throw StarterPlaybooksError.starterMissing(id)
      }
      return StarterPlaybook(id: id, contents: contents)
    }
  }
}

/// Finds the binary PlaybookCore is linked into.
private final class BundleToken {}
