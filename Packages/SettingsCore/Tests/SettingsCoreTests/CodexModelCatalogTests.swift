import Foundation
import SettingsCore
import XCTest

/// PP7 (G8): the Codex presets come from the account's `models_cache.json` — slug and visibility only,
/// read-only, never through a link, at most `byteLimit` bytes — or from a short built-in list of full
/// slugs. A model Codex hides from its own /model menu is not offered.
final class CodexModelCatalogTests: XCTestCase {
  private var homes: [URL] = []

  override func tearDownWithError() throws {
    for home in homes { try FileManager.default.removeItem(at: home) }
    homes = []
  }

  // MARK: The cache

  /// ⟲ The shape-only fixture (the real key structure, synthetic values) gives its listed slugs in its
  /// order; its one model with `visibility` "hide" (gpt-0-beta) is left out.
  func testTheCacheGivesItsListedSlugsInItsOrder() throws {
    let home = try makeHome(cache: try fixture())

    XCTAssertEqual(CodexModelCatalog.presets(codexHome: home.path), ["gpt-0-alpha", "gpt-0-gamma"])
  }

  /// ⟲ Only `models[].slug` and `visibility` are read: every other key, at the top and in each model,
  /// holds a value no field would decode, and the slugs still come through. A cache with nothing but
  /// slugs works too.
  func testNoOtherFieldOfTheCacheIsRead() throws {
    let unreadable = "[[[]]]"
    let cache = """
      {"client_version": \(unreadable), "etag": \(unreadable), "fetched_at": \(unreadable),
       "identity": \(unreadable),
       "models": [
         {"slug": "gpt-1-a", "display_name": \(unreadable), "description": \(unreadable),
          "priority": \(unreadable), "model_messages": \(unreadable)},
         {"slug": "gpt-1-b", "supported_in_api": \(unreadable), "upgrade": \(unreadable)}]}
      """
    XCTAssertEqual(CodexModelCatalog.slugs(fromCache: Data(cache.utf8)), ["gpt-1-a", "gpt-1-b"])
    XCTAssertEqual(CodexModelCatalog.slugs(fromCache: Data(#"{"models": [{"slug": "gpt-1-c"}]}"#.utf8)), ["gpt-1-c"])
  }

  /// ⟲ A model with `visibility` "hide" is not offered, as Codex's own /model menu leaves it out.
  func testAHiddenModelIsNotOffered() {
    let cache = """
      {"models": [{"slug": "gpt-1-a", "visibility": "list"}, {"slug": "gpt-1-b", "visibility": "hide"},
                  {"slug": "gpt-1-c"}]}
      """

    XCTAssertEqual(CodexModelCatalog.slugs(fromCache: Data(cache.utf8)), ["gpt-1-a", "gpt-1-c"])
  }

  /// ⟲ Fail open: any `visibility` but exactly "hide" — null, another word, another case, empty, or not
  /// a string — lists the model, and never rejects the cache.
  func testAnyOtherVisibilityListsTheModel() {
    let odd = ["null", "\"HIDE\"", "\"hidden\"", "\"\"", "7", "true", "[[[]]]", "{\"hide\": true}"]
    let models = odd.enumerated().map { "{\"slug\": \"gpt-2-\($0.offset)\", \"visibility\": \($0.element)}" }
    let cache = "{\"models\": [" + models.joined(separator: ",") + "]}"

    XCTAssertEqual(CodexModelCatalog.slugs(fromCache: Data(cache.utf8)), odd.indices.map { "gpt-2-\($0)" })
  }

  /// ⟲ The picker never offers a bare name (a ChatGPT-account Codex refuses it), a name with spaces or
  /// other characters, an over-long one, or a repeat.
  func testOnlyFullSlugsAreOfferedOnceEach() {
    let long = "gpt-" + String(repeating: "x", count: 61)
    let names = ["sol", "gpt-6-sol", "gpt 6 sol", "gpt-6-sol", "gpt-é-x", "-x", "x-", "gpt-6/sol", long, "gpt-5.5"]
    let cache = #"{"models": ["# + names.map { #"{"slug": "\#($0)"}"# }.joined(separator: ",") + "]}"

    XCTAssertEqual(CodexModelCatalog.slugs(fromCache: Data(cache.utf8)), ["gpt-6-sol", "gpt-5.5"])
  }

  /// ⟲ A cache with no name the picker may offer gives the built-in list.
  func testACacheWithNoUsableNameGivesTheBuiltInList() throws {
    let home = try makeHome(cache: Data(#"{"models": [{"slug": "sol"}, {"slug": "luna"}]}"#.utf8))
    XCTAssertEqual(CodexModelCatalog.presets(codexHome: home.path), CodexModelCatalog.builtIn)

    let empty = try makeHome(cache: Data(#"{"models": []}"#.utf8))
    XCTAssertEqual(CodexModelCatalog.presets(codexHome: empty.path), CodexModelCatalog.builtIn)
  }

  /// ⟲ More names than `nameLimit` keeps the first ones.
  func testAtMostNameLimitNamesAreOffered() {
    let slugs = (1...(CodexModelCatalog.nameLimit + 8)).map { "gpt-\($0)-x" }
    let cache = #"{"models": ["# + slugs.map { #"{"slug": "\#($0)"}"# }.joined(separator: ",") + "]}"

    XCTAssertEqual(
      CodexModelCatalog.slugs(fromCache: Data(cache.utf8)), Array(slugs.prefix(CodexModelCatalog.nameLimit)))
  }

  // MARK: Falling back to the built-in list

  /// ⟲ Strict decode: anything that is not a cache gives the built-in list, never a partial one.
  func testAMalformedCacheGivesTheBuiltInList() throws {
    let malformed = [
      "not json", "[]", "{}", #"{"models": {}}"#, #"{"models": [{"name": "gpt-1-a"}]}"#,
      #"{"models": [{"slug": 7}]}"#, #"{"models": [{"slug": "gpt-1-a"}, {"slug": null}]}"#,
      #"{"models": ["gpt-1-a"]}"#,
    ]
    for text in malformed {
      XCTAssertNil(CodexModelCatalog.slugs(fromCache: Data(text.utf8)), text)
      let home = try makeHome(cache: Data(text.utf8))
      XCTAssertEqual(CodexModelCatalog.presets(codexHome: home.path), CodexModelCatalog.builtIn, text)
    }
  }

  /// ⟲ No account, a missing home, or a home without a cache gives the built-in list.
  func testNoCacheGivesTheBuiltInList() throws {
    XCTAssertEqual(CodexModelCatalog.presets(codexHome: nil), CodexModelCatalog.builtIn)
    let home = try makeHome(cache: nil)
    XCTAssertEqual(CodexModelCatalog.presets(codexHome: home.path), CodexModelCatalog.builtIn)
    XCTAssertEqual(
      CodexModelCatalog.presets(codexHome: home.appendingPathComponent("missing").path), CodexModelCatalog.builtIn)
  }

  /// ⟲ A cache over `byteLimit` is not read; one of exactly `byteLimit` bytes is.
  func testACacheOverTheSizeCapGivesTheBuiltInList() throws {
    let cache = Data(#"{"models": [{"slug": "gpt-1-a"}]}"#.utf8)
    // Trailing spaces keep it valid JSON at any size.
    let atCap = cache + Data(repeating: UInt8(ascii: " "), count: CodexModelCatalog.byteLimit - cache.count)

    let fits = try makeHome(cache: atCap)
    XCTAssertEqual(CodexModelCatalog.presets(codexHome: fits.path), ["gpt-1-a"])
    let tooLarge = try makeHome(cache: atCap + Data(" ".utf8))
    XCTAssertEqual(CodexModelCatalog.presets(codexHome: tooLarge.path), CodexModelCatalog.builtIn)
  }

  /// ⟲ A link in place of the cache is not followed, so no other file is read through it.
  func testALinkedCacheIsNotFollowed() throws {
    let elsewhere = try makeHome(cache: try fixture())
    let home = try makeHome(cache: nil)
    try FileManager.default.createSymbolicLink(
      at: home.appendingPathComponent(CodexModelCatalog.fileName),
      withDestinationURL: elsewhere.appendingPathComponent(CodexModelCatalog.fileName))

    XCTAssertEqual(CodexModelCatalog.presets(codexHome: home.path), CodexModelCatalog.builtIn)
  }

  /// ⟲ A folder or a FIFO in place of the cache gives the built-in list, and a FIFO never stalls the
  /// read (no writer ever opens it). Bounded: the read runs on its own thread and the test fails at 5 s.
  func testAFolderOrFIFOInPlaceOfTheCacheGivesTheBuiltInList() throws {
    let folderHome = try makeHome(cache: nil)
    try FileManager.default.createDirectory(
      at: folderHome.appendingPathComponent(CodexModelCatalog.fileName), withIntermediateDirectories: false)
    XCTAssertEqual(CodexModelCatalog.presets(codexHome: folderHome.path), CodexModelCatalog.builtIn)

    let fifoHome = try makeHome(cache: nil)
    XCTAssertEqual(mkfifo(fifoHome.appendingPathComponent(CodexModelCatalog.fileName).path, 0o600), 0)
    let result = ResultBox()
    let returned = expectation(description: "the read returned")
    let path = fifoHome.path
    Thread.detachNewThread {
      result.set(CodexModelCatalog.presets(codexHome: path))
      returned.fulfill()
    }
    wait(for: [returned], timeout: 5)
    XCTAssertEqual(result.get(), CodexModelCatalog.builtIn)
  }

  // MARK: The saved model

  /// ⟲ A saved model the cache hides (or lacks) stays the current choice, as Custom with its name in the
  /// field: the picker never swaps it for a listed model.
  func testAHiddenSavedModelStaysTheCurrentChoice() throws {
    let listed = try XCTUnwrap(CodexModelCatalog.slugs(fromCache: try fixture()))
    var picker = ModelPicker(presets: CodexModelCatalog.builtIn)

    picker.replacePresets(listed, saved: "gpt-0-beta")
    XCTAssertFalse(listed.contains("gpt-0-beta"), "the fixture hides gpt-0-beta")
    XCTAssertEqual(picker.choice(saved: "gpt-0-beta"), .custom)
  }

  // MARK: The built-in list

  /// ⟲ Full slugs only, never a bare name, and the app default (still `gpt-6-sol`) first.
  func testTheBuiltInListIsFullSlugsStartingWithTheDefault() {
    XCTAssertEqual(SettingDefaults.codexModel, "gpt-6-sol")
    XCTAssertEqual(CodexModelCatalog.builtIn.first, SettingDefaults.codexModel)
    XCTAssertEqual(CodexModelCatalog.builtIn, ["gpt-6-sol", "gpt-6-astra", "gpt-6-luna"])
    for slug in CodexModelCatalog.builtIn {
      XCTAssertTrue(CodexModelName.looksLikeFullSlug(slug), slug)
    }
  }

  // MARK: Helpers

  private func fixture() throws -> Data {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "codex-models-cache", withExtension: "json", subdirectory: "Fixtures"))
    return try Data(contentsOf: url)
  }

  /// A temporary `CODEX_HOME`, with `cache` as its `models_cache.json` when given.
  private func makeHome(cache: Data?) throws -> URL {
    let home = FileManager.default.temporaryDirectory
      .appendingPathComponent("CodexModelCatalogTests.\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    homes.append(home)
    if let cache { try cache.write(to: home.appendingPathComponent(CodexModelCatalog.fileName)) }
    return home
  }
}

/// The FIFO read's result, handed from its thread to the test.
private final class ResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: [String]?

  func set(_ value: [String]) { lock.withLock { self.value = value } }
  func get() -> [String]? { lock.withLock { value } }
}
