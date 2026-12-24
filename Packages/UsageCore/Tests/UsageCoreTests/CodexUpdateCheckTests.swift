import UsageCore
import XCTest

/// R25: the note, from Codex's own cache and CommandOS's daily look at the index. Real install files and
/// defaults in temporary folders; the index answers from fixtures through a fake, never the network.
final class CodexUpdateCheckTests: XCTestCase {
  private var root: URL!
  private var codexHome: URL!
  private var testDefaults: TestDefaults!
  private var store: CodexLatestCheckStore!
  private let clock = TestClock(Date(timeIntervalSince1970: 1_790_900_000))

  private static let installed = CodexVersion(major: 0, minor: 157, patch: 1)
  private static let cached = CodexVersion(major: 0, minor: 159, patch: 2)
  private static let indexed = CodexVersion(major: 0, minor: 160, patch: 0)

  override func setUpWithError() throws {
    root = FileManager.default.temporaryDirectory
      .appendingPathComponent("CodexUpdateCheckTests.\(UUID().uuidString)", isDirectory: true)
    codexHome = root.appendingPathComponent("codex-home", isDirectory: true)
    try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
    testDefaults = try TestDefaults("CodexUpdateCheckTests")
    store = CodexLatestCheckStore(defaults: testDefaults.defaults)
  }

  override func tearDownWithError() throws {
    testDefaults.remove()
    try FileManager.default.removeItem(at: root)
  }

  // MARK: Helpers

  /// Homebrew's cask 0.157.1, as on this Mac.
  private func caskInstall() throws -> String {
    try CodexInstallTests.makeInstall(in: root, package: "homebrew/Caskroom/codex/0.157.1", link: "homebrew/bin/codex")
  }

  /// Codex's own cache saying 0.159.2 (the real 0.157.1 file).
  private func writeOwnCache() throws {
    try Fixture.data("codex-update/version.json").write(to: codexHome.appendingPathComponent("version.json"))
  }

  private func check(_ executablePath: String, fetcher: any CodexReleaseFetching) -> CodexUpdateCheck {
    CodexUpdateCheck(
      executablePath: executablePath, codexHomes: [codexHome.path], store: store, fetcher: fetcher,
      now: { [clock] in clock.now })
  }

  private static func caskReply() throws -> Data { try Fixture.data("codex-update/homebrew-cask-codex.json") }

  // MARK: Where the version comes from

  /// ⟲ Codex's own cache alone makes the note, even when the index cannot be reached.
  func testCodexsOwnCacheMakesTheNoteWhenTheIndexFails() async throws {
    try writeOwnCache()
    let fetcher = FakeFetcher(replies: [nil])

    let note = await check(try caskInstall(), fetcher: fetcher).note()

    XCTAssertEqual(note?.latest, Self.cached)
    XCTAssertEqual(note?.text, "Codex 0.159.2 is available. Update from a shell: brew upgrade --cask codex.")
    XCTAssertEqual(fetcher.urls, [URL(string: "https://formulae.brew.sh/api/cask/codex.json")!])
  }

  /// ⟲ The index's newer answer wins over Codex's older cache.
  func testTheNewerOfTheTwoAnswersWins() async throws {
    try writeOwnCache()

    let note = await check(try caskInstall(), fetcher: FakeFetcher(replies: [try Self.caskReply()])).note()

    XCTAssertEqual(note, CodexUpdateNote(latest: Self.indexed, install: CodexInstall(kind: .homebrewCask, version: Self.installed)))
    XCTAssertEqual(note?.text, "Codex 0.160.0 is available. Update from a shell: brew upgrade --cask codex.")
  }

  /// ⟲ No note when the installed Codex is the newest known.
  func testNoNoteWhenCodexIsCurrent() async throws {
    try writeOwnCache()
    let current = try CodexInstallTests.makeInstall(
      in: root, package: "current/Caskroom/codex/0.160.0", manifest: #"{"version": "0.160.0"}"#,
      link: "current/bin/codex")

    let note = await check(current, fetcher: FakeFetcher(replies: [try Self.caskReply()])).note()

    XCTAssertNil(note)
  }

  /// ⟲ A Codex whose version cannot be read gets no note, and nothing is looked up for it.
  func testAnUnreadableInstallLooksNothingUp() async throws {
    try writeOwnCache()
    let bare = try CodexInstallTests.makeInstall(in: root, package: "bare", manifest: nil, link: "bare-link/codex")
    let fetcher = FakeFetcher(replies: [try Self.caskReply()])

    let bareNote = await check(bare, fetcher: fetcher).note()
    let missingNote = await check("", fetcher: fetcher).note()

    XCTAssertNil(bareNote)
    XCTAssertNil(missingNote)
    XCTAssertEqual(fetcher.urls, [])
  }

  /// ⟲ With two accounts, the newer cache answer counts, wherever it is.
  func testTheNewestCacheAnswerOfAllAccountsCounts() async throws {
    let otherHome = root.appendingPathComponent("codex-work", isDirectory: true)
    try FileManager.default.createDirectory(at: otherHome, withIntermediateDirectories: true)
    try Data(#"{"latest_version":"0.158.0","dismissed_version":null}"#.utf8)
      .write(to: codexHome.appendingPathComponent("version.json"))
    try Fixture.data("codex-update/version.json").write(to: otherHome.appendingPathComponent("version.json"))
    let check = CodexUpdateCheck(
      executablePath: try caskInstall(), codexHomes: [codexHome.path, otherHome.path], store: store,
      fetcher: FakeFetcher(replies: [nil]), now: { [clock] in clock.now })

    let note = await check.note()

    XCTAssertEqual(note?.latest, Self.cached)
  }

  /// ⟲ A cask install's note never names a newer version than the cask index has, once it has
  /// answered: Codex's cache may come from an npm or GitHub install that is ahead of Homebrew.
  func testACaskNoteNeverPassesTheCaskIndex() async throws {
    try Data(#"{"latest_version":"0.161.0","dismissed_version":null}"#.utf8)
      .write(to: codexHome.appendingPathComponent("version.json"))

    let note = await check(try caskInstall(), fetcher: FakeFetcher(replies: [try Self.caskReply()])).note()

    XCTAssertEqual(note?.latest, Self.indexed)
  }

  /// ⟲ Any other install still takes the newer of the two answers.
  func testAnNPMNoteTakesTheNewerAnswer() async throws {
    try Data(#"{"latest_version":"0.161.0","dismissed_version":null}"#.utf8)
      .write(to: codexHome.appendingPathComponent("version.json"))
    let npm = try CodexInstallTests.makeInstall(
      in: root, package: "node/lib/node_modules/@openai/codex", name: "codex.js", manifestName: "package.json",
      manifest: CodexInstallTests.npmManifest(version: "0.157.1"), link: "node/bin/codex")
    let reply = try Fixture.data("codex-update/npm-codex-latest.json")

    let note = await check(npm, fetcher: FakeFetcher(replies: [reply])).note()

    XCTAssertEqual(note?.latest, CodexVersion(major: 0, minor: 161, patch: 0))
    XCTAssertEqual(note?.install.kind, .npm)
  }

  /// ⟲ A version skipped with "Skip until next version" in Codex's own dialog gets no note — from any
  /// account's cache, even when the index is the one that names it.
  func testAVersionSkippedInCodexGetsNoNote() async throws {
    let otherHome = root.appendingPathComponent("codex-work", isDirectory: true)
    try FileManager.default.createDirectory(at: otherHome, withIntermediateDirectories: true)
    try writeOwnCache()
    try Data(#"{"latest_version":"0.160.0","last_checked_at":"2026-10-02T15:00:00Z","dismissed_version":"0.160.0"}"#.utf8)
      .write(to: otherHome.appendingPathComponent("version.json"))
    let check = CodexUpdateCheck(
      executablePath: try caskInstall(), codexHomes: [codexHome.path, otherHome.path], store: store,
      fetcher: FakeFetcher(replies: [try Self.caskReply()]), now: { [clock] in clock.now })

    let note = await check.note()

    XCTAssertNil(note)
  }

  /// ⟲ A version newer than the skipped one gets its note, as in Codex.
  func testAVersionNewerThanTheSkippedOneGetsANote() async throws {
    try Data(#"{"latest_version":"0.159.2","last_checked_at":"2026-09-30T14:53:52Z","dismissed_version":"0.159.2"}"#.utf8)
      .write(to: codexHome.appendingPathComponent("version.json"))
    let path = try caskInstall()

    let skipped = await check(path, fetcher: FakeFetcher(replies: [nil])).note()
    clock.advance(CodexUpdateCheck.checkInterval)
    let newer = await check(path, fetcher: FakeFetcher(replies: [try Self.caskReply()])).note()

    XCTAssertNil(skipped, "only the skipped 0.159.2 is known")
    XCTAssertEqual(newer?.latest, Self.indexed)
  }

  // MARK: At most once a day

  /// ⟲ One look a day, saved across relaunches (a new check on the same defaults).
  func testTheIndexIsAskedAtMostOnceADay() async throws {
    let path = try caskInstall()
    let fetcher = FakeFetcher(replies: [try Self.caskReply(), try Self.caskReply()])

    _ = await check(path, fetcher: fetcher).note()
    clock.advance(CodexUpdateCheck.checkInterval - 1)
    let relaunched = await check(path, fetcher: fetcher).note()

    XCTAssertEqual(relaunched?.latest, Self.indexed, "the saved answer")
    XCTAssertEqual(fetcher.urls.count, 1)
    clock.advance(1)
    _ = await check(path, fetcher: fetcher).note()
    XCTAssertEqual(fetcher.urls.count, 2, "a day later")
  }

  /// ⟲ A failed look keeps the last answer and waits a day too.
  func testAFailedLookKeepsTheLastAnswerAndWaitsADay() async throws {
    let path = try caskInstall()
    let fetcher = FakeFetcher(replies: [try Self.caskReply(), nil])
    let check = check(path, fetcher: fetcher)

    _ = await check.note()
    clock.advance(CodexUpdateCheck.checkInterval)
    let afterFailure = await check.note()
    clock.advance(60 * 60)
    _ = await check.note()

    XCTAssertEqual(afterFailure?.latest, Self.indexed)
    XCTAssertEqual(fetcher.urls.count, 2)
    XCTAssertEqual(store.load(), CodexLatestCheck(kind: .homebrewCask, latest: Self.indexed, checkedAt: clock.now - 60 * 60))
  }

  /// ⟲ A saved look from the future (the clock went back) is not trusted: look again.
  func testALookFromTheFutureIsDoneAgain() async throws {
    store.save(CodexLatestCheck(kind: .homebrewCask, latest: nil, checkedAt: clock.now + 60))
    let fetcher = FakeFetcher(replies: [try Self.caskReply()])

    let note = await check(try caskInstall(), fetcher: fetcher).note()

    XCTAssertEqual(note?.latest, Self.indexed)
    XCTAssertEqual(fetcher.urls.count, 1)
  }

  /// ⟲ A look made for another kind of install does not count: this install asks its own index.
  func testALookForAnotherInstallDoesNotCount() async throws {
    store.save(CodexLatestCheck(kind: .npm, latest: CodexVersion(major: 9, minor: 9, patch: 9), checkedAt: clock.now))
    let fetcher = FakeFetcher(replies: [nil])

    let note = await check(try caskInstall(), fetcher: fetcher).note()

    XCTAssertNil(note, "npm's answer is not Homebrew's")
    XCTAssertEqual(fetcher.urls, [URL(string: "https://formulae.brew.sh/api/cask/codex.json")!])
  }

  /// ⟲ Saved data CommandOS cannot read is no look at all.
  func testUnreadableSavedDataIsNoLook() async throws {
    testDefaults.defaults.set(Data("garbage".utf8), forKey: CodexLatestCheckStore.key)
    let fetcher = FakeFetcher(replies: [try Self.caskReply()])

    _ = await check(try caskInstall(), fetcher: fetcher).note()

    XCTAssertEqual(fetcher.urls.count, 1)
  }

  /// ⟲ Two Settings windows asking at once share one look.
  func testCallsWhileALookRunsShareIt() async throws {
    let fetcher = HeldFetcher()
    let check = check(try caskInstall(), fetcher: fetcher)

    let first = Task { await check.note() }
    try await waitUntil { await fetcher.calls == 1 }
    let second = Task { await check.note() }
    // A second look would start within milliseconds; give it time to show.
    try? await waitUntil(timeout: 0.5) { await fetcher.calls > 1 }
    await fetcher.release(try Self.caskReply())
    let notes = await [first.value, second.value]

    XCTAssertEqual(notes.map { $0?.latest }, [Self.indexed, Self.indexed])
    let calls = await fetcher.calls
    XCTAssertEqual(calls, 1)
  }

  // MARK: The note's words

  func testTheNoteNamesTheCommandForTheInstall() {
    func text(_ kind: CodexInstall.Kind) -> String {
      CodexUpdateNote(latest: Self.indexed, install: CodexInstall(kind: kind, version: Self.installed)).text
    }

    XCTAssertEqual(text(.homebrewCask), "Codex 0.160.0 is available. Update from a shell: brew upgrade --cask codex.")
    XCTAssertEqual(text(.npm), "Codex 0.160.0 is available. Update from a shell: npm install -g @openai/codex.")
    XCTAssertEqual(text(.other), "Codex 0.160.0 is available. Update it the way you installed it.")
  }

  /// Polls `condition` every 10 ms; throws when `timeout` passes first.
  private func waitUntil(timeout: TimeInterval = 5, _ condition: @Sendable () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while await !condition() {
      guard Date() < deadline else { throw CancellationError() }
      try await Task.sleep(nanoseconds: 10_000_000)
    }
  }
}

/// Answers each look with the next reply (nil once they run out), and records the URLs asked.
private final class FakeFetcher: CodexReleaseFetching, @unchecked Sendable {
  private let lock = NSLock()
  private var replies: [Data?]
  private var asked: [URL] = []

  init(replies: [Data?]) {
    self.replies = replies
  }

  var urls: [URL] { lock.withLock { asked } }

  func data(from url: URL) async -> Data? {
    lock.withLock {
      asked.append(url)
      return replies.isEmpty ? nil : replies.removeFirst()
    }
  }
}

/// Holds every look until `release`.
private actor HeldFetcher: CodexReleaseFetching {
  private var waiting: [CheckedContinuation<Data?, Never>] = []
  private(set) var calls = 0

  func data(from url: URL) async -> Data? {
    calls += 1
    return await withCheckedContinuation { waiting.append($0) }
  }

  func release(_ reply: Data?) {
    waiting.forEach { $0.resume(returning: reply) }
    waiting = []
  }
}
