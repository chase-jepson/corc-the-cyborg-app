import Foundation

/// The vendored Corc runtime: five design files and the manifest that pins them, in the package's
/// resource bundle under `Runtime/`.
public enum CorcRuntime {
  /// SwiftPM's name for this package's resource bundle.
  public static let resourceBundleName = "CorcAvatarCore_CorcAvatarHost.bundle"

  /// The shipped files in load order. The four scripts are classic browser scripts that each set a
  /// `window` global, so the order matters; the SVG is inserted inline. `corc-capture.js` is not shipped.
  public static let fileNames = [
    "corc-vector.svg",
    "corc-arm-3d.js",
    "corc-renderer.js",
    "corc-animations.js",
    "corc-controller.js",
  ]

  public static let manifestFileName = "MANIFEST.json"

  /// The animations the design defines. The manifest lists 18 today.
  public struct Animation: Decodable, Equatable, Sendable {
    public let name: String
    /// `one-shot` or `continuous`.
    public let kind: String
    public let enabled: Bool
  }

  /// One shipped file as the manifest records it.
  public struct FileEntry: Decodable, Equatable, Sendable {
    public let name: String
    public let sourceSha256: String
    public let vendoredSha256: String
    public let bytes: Int
  }

  public struct Manifest: Decodable, Equatable, Sendable {
    public let schema: Int
    public let sourceCommit: String
    public let sourceFilesDifferFromCommit: Bool
    public let copiedOn: String
    public let files: [FileEntry]
    public let animations: [Animation]
  }

  public enum LoadError: Error, Equatable, CustomStringConvertible {
    case resourceBundleMissing
    /// The resource bundle has no folder of that name (Runtime, Host or Audio).
    case folderMissing(String)
    case unreadable(String)

    public var description: String {
      switch self {
      case .resourceBundleMissing: "The Corc runtime bundle (\(CorcRuntime.resourceBundleName)) is missing from the app."
      case .folderMissing(let name): "The Corc resource bundle has no \(name) folder."
      case .unreadable(let file): "\(file) could not be read from the Corc runtime."
      }
    }
  }

  /// Where the resource bundle can be: the app's Resources folder, and beside the binary that links this
  /// package (`swift test` puts it next to the test bundle). SwiftPM's `Bundle.module` would crash when the
  /// bundle is missing; this lookup makes that a thrown error the host can answer with the still pose.
  public static var defaultSearchFolders: [URL] {
    let code = Bundle(for: BundleToken.self)
    return [Bundle.main.resourceURL, Bundle.main.bundleURL, code.resourceURL, code.bundleURL.deletingLastPathComponent()]
      .compactMap { $0 }
  }

  /// The `Runtime/` folder inside the resource bundle.
  public static func runtimeFolder(searching folders: [URL] = defaultSearchFolders) throws -> URL {
    try resourceFolder(named: "Runtime", searching: folders)
  }

  /// The `Host/` folder (our own page and bridge, outside the vendored set).
  public static func hostFolder(searching folders: [URL] = defaultSearchFolders) throws -> URL {
    try resourceFolder(named: "Host", searching: folders)
  }

  static func resourceFolder(named name: String, searching folders: [URL]) throws -> URL {
    let bundles = folders.lazy.map { $0.appendingPathComponent(resourceBundleName) }
    guard let bundle = bundles.first(where: { FileManager.default.fileExists(atPath: $0.path) }).flatMap(Bundle.init(url:))
    else {
      throw LoadError.resourceBundleMissing
    }
    guard let folder = bundle.url(forResource: name, withExtension: nil) else {
      throw LoadError.folderMissing(name)
    }
    return folder
  }

  public static func manifest(searching folders: [URL] = defaultSearchFolders) throws -> Manifest {
    let url = try runtimeFolder(searching: folders).appendingPathComponent(manifestFileName)
    do {
      return try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url))
    } catch {
      throw LoadError.unreadable(manifestFileName)
    }
  }

  private final class BundleToken {}
}
