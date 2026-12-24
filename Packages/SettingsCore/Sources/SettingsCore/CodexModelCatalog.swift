import Foundation

/// G8 (provider parity PP7): the Codex models Settings ▸ Agents offers as presets, from the account's
/// `CODEX_HOME/models_cache.json` — the list Codex keeps of the models that account can use.
///
/// Only each model's `slug` and `visibility` are read: no other field of the cache, and no other file.
/// A model Codex hides from its own /model menu (`visibility` "hide") is not offered either. The file is
/// opened read-only, never through a link, and only when it is a regular file of at most `byteLimit`
/// bytes. A missing, unreadable, too-large or malformed cache gives `builtIn`.
public enum CodexModelCatalog {
  /// The cache's name inside `CODEX_HOME`.
  public static let fileName = "models_cache.json"

  /// Full slugs only: a ChatGPT-account Codex refuses bare names like `sol` (400 "not supported",
  /// live-verified 2026-09-27). The default first, then the other gpt-6 models.
  public static let builtIn = [SettingDefaults.codexModel, "gpt-6-astra", "gpt-6-luna"]

  /// The real cache was 353 KB on 2026-10-01; a larger one is not read at all.
  public static let byteLimit = 4 << 20
  /// The most names the picker shows. More is not a model list a person picks from.
  public static let nameLimit = 32

  /// R17: the quiet note under the Codex Custom field for a name Codex's list does not have.
  public static let notListedNote = "Not in Codex's model list"

  /// What Settings ▸ Agents reads from the account's cache in one pass.
  public struct ModelList: Sendable, Equatable {
    /// The picker's names (see `presets(codexHome:)`).
    public let presets: [String]
    /// Every slug in Codex's list, hidden ones included (R17): a hidden model is one Codex still knows
    /// and accepts — `visibility` "hide" only keeps it out of Codex's /model menu. Nil when the list
    /// could not be read, or holds no model: the presets are then Corc's own `builtIn`, which is not
    /// Codex's list.
    public let listedNames: Set<String>?

    public init(presets: [String], listedNames: Set<String>?) {
      self.presets = presets
      self.listedNames = listedNames
    }
  }

  /// The presets for the account at `codexHome`: the cache's listed slugs in its order, or `builtIn`
  /// when there is no home, no usable cache, or no usable name in it.
  public static func presets(codexHome: String?) -> [String] {
    list(codexHome: codexHome).presets
  }

  /// The presets and Codex's whole list for the account at `codexHome`, from one read of its cache.
  public static func list(codexHome: String?) -> ModelList {
    guard let codexHome,
      let data = readCache(atPath: (codexHome as NSString).appendingPathComponent(fileName)),
      let cache = try? JSONDecoder().decode(Cache.self, from: data)
    else { return ModelList(presets: builtIn, listedNames: nil) }
    let offered = slugs(in: cache)
    return ModelList(
      presets: offered.isEmpty ? builtIn : offered,
      listedNames: cache.models.isEmpty ? nil : Set(cache.models.map(\.slug)))
  }

  /// The usable slugs in a cache, first ones first, without repeats; nil when the data is not a cache:
  /// not JSON, no `models` list, or a model without a string `slug`. A hidden model, or a slug that is
  /// not a full model name (`CodexModelName.looksLikeFullSlug`) or holds other characters, is left out.
  public static func slugs(fromCache data: Data) -> [String]? {
    guard let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return nil }
    return slugs(in: cache)
  }

  private static func slugs(in cache: Cache) -> [String] {
    var seen = Set<String>()
    let usable = cache.models.filter { !$0.isHidden }.map(\.slug)
      .filter { isOfferable($0) && seen.insert($0).inserted }
    return Array(usable.prefix(nameLimit))
  }

  /// A name the picker may offer: a full slug of letters, digits, `.`, `_` and `-`, at most 64 of them.
  static func isOfferable(_ slug: String) -> Bool {
    slug.utf8.count <= 64 && CodexModelName.looksLikeFullSlug(slug)
      && slug.unicodeScalars.allSatisfy { $0.isASCII && allowed.contains($0) }
  }

  private static let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))

  /// The only keys decoded: no other key's value is decoded or used. `JSONDecoder` still checks the
  /// whole file's JSON syntax, so a malformed (or too deeply nested) value under any key gives `builtIn`.
  private struct Cache: Decodable {
    let models: [Model]

    struct Model: Decodable {
      let slug: String
      /// Codex's own /model menu leaves out `visibility` "hide". Any other value, a missing key, or a
      /// value that is not a string lists the model: an odd value never hides one the user may need.
      let isHidden: Bool

      private enum CodingKeys: String, CodingKey {
        case slug
        case visibility
      }

      init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        slug = try container.decode(String.self, forKey: .slug)
        isHidden = (try? container.decodeIfPresent(String.self, forKey: .visibility)) == "hide"
      }
    }
  }

  /// The file's bytes when it is a regular file (not a link, FIFO or folder) of at most `byteLimit`
  /// bytes; nil otherwise. Non-blocking, so a FIFO put in its place never stalls the caller.
  static func readCache(atPath path: String) -> Data? {
    let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= byteLimit else {
      return nil
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while true {
      let count = read(descriptor, &buffer, buffer.count)
      if count < 0, errno == EINTR { continue }
      guard count >= 0 else { return nil }
      guard count > 0 else { return data }
      data.append(contentsOf: buffer[..<count])
      // The file grew after `fstat`.
      guard data.count <= byteLimit else { return nil }
    }
  }
}
