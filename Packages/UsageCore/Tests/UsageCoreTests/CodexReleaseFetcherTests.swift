import UsageCore
import XCTest

/// The real fetcher's rules, against a stub protocol that answers in-process: never the network. Every
/// stub answer ends on its own within seconds, so no test can wait long, even against a mutant.
final class CodexReleaseFetcherTests: XCTestCase {
  private static let url = URL(string: "https://formulae.brew.sh/api/cask/codex.json")!

  override func setUp() {
    StubIndexProtocol.reset()
  }

  override func tearDown() {
    StubIndexProtocol.reset()
  }

  private func fetcher(timeout: TimeInterval = 5, byteLimit: Int = URLSessionCodexReleaseFetcher.defaultByteLimit)
    -> URLSessionCodexReleaseFetcher
  {
    URLSessionCodexReleaseFetcher(timeout: timeout, byteLimit: byteLimit, protocolClasses: [StubIndexProtocol.self])
  }

  func testAReplyOf200IsTheData() async throws {
    let reply = try Fixture.data("codex-update/homebrew-cask-codex.json")
    StubIndexProtocol.answer(Self.url, .reply(status: 200, body: reply))

    let data = await fetcher().data(from: Self.url)

    XCTAssertEqual(data, reply)
    XCTAssertEqual(StubIndexProtocol.seen.first?.request.value(forHTTPHeaderField: "Accept"), "application/json")
  }

  /// ⟲ Any other status is no answer, whatever the body says.
  func testAnotherStatusIsNoAnswer() async throws {
    StubIndexProtocol.answer(Self.url, .reply(status: 403, body: try Fixture.data("codex-update/homebrew-cask-codex.json")))

    let data = await fetcher().data(from: Self.url)

    XCTAssertNil(data)
  }

  /// ⟲ A body over the limit is no answer.
  func testAnOversizedBodyIsNoAnswer() async {
    StubIndexProtocol.answer(
      Self.url, .reply(status: 200, body: Data(count: URLSessionCodexReleaseFetcher.defaultByteLimit + 1)))

    let data = await fetcher().data(from: Self.url)

    XCTAssertNil(data)
  }

  /// ⟲ The body is given up as soon as it passes the limit: it is never read to its end first. The
  /// stub sends 512 bytes every 10 ms for 20 s; a 1 KB limit stops it within the first chunks.
  func testABodyIsGivenUpAtTheLimit() async {
    StubIndexProtocol.answer(Self.url, .trickle(chunk: Data(count: 512), interval: 0.01, count: 2_000))
    let started = Date()

    let data = await fetcher(timeout: 60, byteLimit: 1_024).data(from: Self.url)

    XCTAssertNil(data)
    XCTAssertLessThan(Date().timeIntervalSince(started), 5, "read to the end before the limit was checked")
  }

  func testATransportFailureIsNoAnswer() async {
    StubIndexProtocol.answer(Self.url, .failure(URLError(.notConnectedToInternet)))

    let data = await fetcher().data(from: Self.url)

    XCTAssertNil(data)
  }

  /// ⟲ An index that never answers is given up at the timeout, without waiting for connectivity.
  func testAnIndexThatNeverAnswersTimesOut() async {
    StubIndexProtocol.answer(Self.url, .never)
    let started = Date()

    let data = await fetcher(timeout: 0.5).data(from: Self.url)

    XCTAssertNil(data)
    XCTAssertLessThan(Date().timeIntervalSince(started), 4)
  }

  /// ⟲ A reply that keeps trickling is cut off by the whole-request limit, not only the wait between
  /// bytes: one byte every 0.3 s never lets a 1 s wait run out, and would end with a whole body at 6 s.
  func testATrickleIsCutOffByTheWholeRequestLimit() async {
    StubIndexProtocol.answer(Self.url, .trickle(chunk: Data("{".utf8), interval: 0.3, count: 20))
    let started = Date()

    let data = await fetcher(timeout: 1).data(from: Self.url)

    XCTAssertNil(data)
    XCTAssertLessThan(Date().timeIntervalSince(started), 4)
  }

  /// ⟲ A redirect to another host is refused: no request goes there, and its false answer never counts.
  func testARedirectToAnotherHostIsRefused() async throws {
    let elsewhere = URL(string: "https://evil.example/codex.json")!
    StubIndexProtocol.answer(Self.url, .redirect(to: elsewhere))
    StubIndexProtocol.answer(elsewhere, .reply(status: 200, body: Data(#"{"token": "codex", "version": "99.0.0"}"#.utf8)))

    let data = await fetcher().data(from: Self.url)

    XCTAssertNil(data)
    XCTAssertEqual(StubIndexProtocol.seen.map { $0.request.url?.host }, ["formulae.brew.sh"])
  }

  /// ⟲ A redirect within the index's own host is followed.
  func testARedirectWithinTheHostIsFollowed() async throws {
    let moved = URL(string: "https://formulae.brew.sh/api/cask/codex-moved.json")!
    let reply = try Fixture.data("codex-update/homebrew-cask-codex.json")
    StubIndexProtocol.answer(Self.url, .redirect(to: moved))
    StubIndexProtocol.answer(moved, .reply(status: 200, body: reply))

    let data = await fetcher().data(from: Self.url)

    XCTAssertEqual(data, reply)
  }

  /// ⟲ No cookie store, no cookies set, no URL cache. Pinned on the configuration: an in-process
  /// `URLProtocol` stub bypasses the system's HTTP cookie and cache handling, so a stub reply that sets a
  /// cookie or asks to be cached shows nothing either way (lane revert-checks R07–R10, 2026-10-02: with
  /// each line removed, the stub saw no Cookie header and was offered no cached reply).
  func testNoCookieOrCacheIsUsed() {
    let configuration = URLSessionCodexReleaseFetcher.configuration(timeout: 5)

    XCTAssertNil(configuration.httpCookieStorage, "a cookie store")
    XCTAssertFalse(configuration.httpShouldSetCookies, "cookies set on requests")
    XCTAssertNil(configuration.urlCache, "a URL cache")
  }
}

/// Answers each URL with its `Answer`, in-process, and records what it saw.
private final class StubIndexProtocol: URLProtocol, @unchecked Sendable {
  enum Answer {
    case reply(status: Int, body: Data)
    case redirect(to: URL)
    case failure(URLError)
    case never
    /// Status 200, then `chunk` every `interval`, `count` times, then the end.
    case trickle(chunk: Data, interval: TimeInterval, count: Int)
  }

  struct Seen {
    let request: URLRequest
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var answers: [String: Answer] = [:]
  nonisolated(unsafe) private static var seenRequests: [Seen] = []

  static func answer(_ url: URL, _ answer: Answer) {
    lock.withLock { answers[url.absoluteString] = answer }
  }

  static var seen: [Seen] { lock.withLock { seenRequests } }

  static func reset() {
    lock.withLock {
      answers = [:]
      seenRequests = []
    }
  }

  private let stopLock = NSLock()
  private var isStopped = false

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let client, let url = request.url else { return }
    let answer = Self.lock.withLock {
      Self.seenRequests.append(Seen(request: request))
      return Self.answers[url.absoluteString]
    }
    switch answer {
    case .reply(let status, let body)?:
      let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!
      client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client.urlProtocol(self, didLoad: body)
      client.urlProtocolDidFinishLoading(self)
    case .redirect(let destination)?:
      let response = HTTPURLResponse(
        url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": destination.absoluteString])!
      client.urlProtocol(self, wasRedirectedTo: URLRequest(url: destination), redirectResponse: response)
      client.urlProtocolDidFinishLoading(self)
    case .failure(let error)?:
      client.urlProtocol(self, didFailWithError: error)
    case .trickle(let chunk, let interval, let count)?:
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
      client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      DispatchQueue.global().async { [self] in
        for _ in 0..<count {
          Thread.sleep(forTimeInterval: interval)
          if stopLock.withLock({ isStopped }) { return }
          client.urlProtocol(self, didLoad: chunk)
        }
        client.urlProtocolDidFinishLoading(self)
      }
    case .never?, nil:
      break
    }
  }

  override func stopLoading() {
    stopLock.withLock { isStopped = true }
  }
}
