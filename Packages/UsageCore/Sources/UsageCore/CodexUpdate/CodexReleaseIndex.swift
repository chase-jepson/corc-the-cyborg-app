import Foundation

/// Where Corc asks for the newest Codex: the public index that Codex's own update check asks for
/// that install (its codex-cli 0.157.1 binary names all three). Homebrew's cask for a Homebrew install
/// — and once it has answered, a cask install's note never names a newer version than it does
/// (`CodexUpdateCheck`), so never one that `brew upgrade` cannot install yet; npm's `latest` for npm (the
/// small `latest` document, not the whole package history Codex reads); GitHub's latest release
/// otherwise. Each shape is from one read on 2026-10-02, when all three said 0.160.0.
public enum CodexReleaseIndex {
  static let homebrewCaskURL = URL(string: "https://formulae.brew.sh/api/cask/codex.json")!
  static let npmLatestURL = URL(string: "https://registry.npmjs.org/@openai/codex/latest")!
  static let githubLatestReleaseURL = URL(string: "https://api.github.com/repos/openai/codex/releases/latest")!
  /// GitHub tags a Codex release `rust-v0.160.0`.
  static let githubTagPrefix = "rust-v"

  public static func url(for kind: CodexInstall.Kind) -> URL {
    switch kind {
    case .homebrewCask: homebrewCaskURL
    case .npm: npmLatestURL
    case .other: githubLatestReleaseURL
    }
  }

  /// The newest version in the index's reply for `kind`; nil when the reply is not the expected
  /// document (another package, a draft or pre-release, no release number).
  public static func latestVersion(for kind: CodexInstall.Kind, from data: Data) -> CodexVersion? {
    guard let reply = JSONFile.object(in: data) else { return nil }
    switch kind {
    case .homebrewCask:
      guard reply["token"] as? String == "codex" else { return nil }
      return (reply["version"] as? String).flatMap(CodexVersion.init)
    case .npm:
      guard reply["name"] as? String == CodexInstall.npmPackageName else { return nil }
      return (reply["version"] as? String).flatMap(CodexVersion.init)
    case .other:
      guard reply["draft"] as? Bool == false, reply["prerelease"] as? Bool == false,
        let tag = reply["tag_name"] as? String, tag.hasPrefix(githubTagPrefix)
      else { return nil }
      return CodexVersion(String(tag.dropFirst(githubTagPrefix.count)))
    }
  }
}

/// Reads one index page for the version check. Any failure is nil, so the check fails silently.
public protocol CodexReleaseFetching: Sendable {
  func data(from url: URL) async -> Data?
}

/// The real fetch: one HTTPS GET, bounded by `timeout` from start to end. No cookies are kept or sent and
/// no cache is used (`configuration`). A redirect is followed only within the index's own host
/// (`SameHostRedirects`): any other is refused, so its 3xx is the reply. The body is read as it arrives
/// and given up as soon as it passes `byteLimit`. No network, a timeout, a status other than 200, or a
/// body over the limit is nil.
public final class URLSessionCodexReleaseFetcher: CodexReleaseFetching {
  public static let defaultTimeout: TimeInterval = 10
  /// GitHub's release page is the largest reply, about 360 KB (2026-10-02).
  public static let defaultByteLimit = 4 * 1_024 * 1_024

  private let session: URLSession
  private let byteLimit: Int

  /// `protocolClasses` is for tests: a stub that answers without the network.
  public init(
    timeout: TimeInterval = URLSessionCodexReleaseFetcher.defaultTimeout,
    byteLimit: Int = URLSessionCodexReleaseFetcher.defaultByteLimit, protocolClasses: [AnyClass]? = nil
  ) {
    session = URLSession(configuration: Self.configuration(timeout: timeout, protocolClasses: protocolClasses))
    self.byteLimit = byteLimit
  }

  /// No cookie store, no cookies set, no cache; `timeout` for each wait and for the whole request.
  public static func configuration(timeout: TimeInterval, protocolClasses: [AnyClass]? = nil) -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = timeout
    configuration.timeoutIntervalForResource = timeout
    configuration.waitsForConnectivity = false
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCache = nil
    if let protocolClasses { configuration.protocolClasses = protocolClasses }
    return configuration
  }

  public func data(from url: URL) async -> Data? {
    var request = URLRequest(url: url)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    do {
      let (bytes, response) = try await session.bytes(for: request, delegate: SameHostRedirects())
      // Stops a body that is still coming; does nothing once it has ended.
      defer { bytes.task.cancel() }
      let status = (response as? HTTPURLResponse)?.statusCode
      guard status == 200 else {
        NSLog("Corc: the Codex version check got status \(status.map(String.init) ?? "none")")
        return nil
      }
      var data = Data()
      for try await byte in bytes {
        data.append(byte)
        guard data.count <= byteLimit else {
          NSLog("Corc: the Codex version check's reply passed \(byteLimit) bytes")
          return nil
        }
      }
      return data
    } catch {
      NSLog("Corc: the Codex version check failed: \(error.localizedDescription)")
      return nil
    }
  }

  static func isSameHost(_ lhs: URL?, _ rhs: URL?) -> Bool {
    guard let left = lhs?.host?.lowercased(), let right = rhs?.host?.lowercased() else { return false }
    return left == right
  }
}

/// Follows a redirect only to the host first asked (review-cun LOW-2: a redirect elsewhere could name a
/// false version). Any other redirect is refused, so no request goes to the other host.
private final class SameHostRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    URLSessionCodexReleaseFetcher.isSameHost(request.url, task.originalRequest?.url) ? request : nil
  }
}
