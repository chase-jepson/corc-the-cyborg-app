import Foundation

/// The quiet note Settings ▸ Agents shows when a newer Codex is out (R25, Chase 2026-10-02). Codex's own
/// update dialog is off in the sessions Corc starts (R10), so Corc says it instead. It never
/// updates Codex.
public struct CodexUpdateNote: Sendable, Equatable {
  public let latest: CodexVersion
  public let install: CodexInstall

  public init(latest: CodexVersion, install: CodexInstall) {
    self.latest = latest
    self.install = install
  }

  /// One line, like "Codex 0.160.0 is available. Update from a shell: brew upgrade --cask codex."
  public var text: String {
    guard let command = install.updateCommand else {
      return "Codex \(latest) is available. Update it the way you installed it."
    }
    return "Codex \(latest) is available. Update from a shell: \(command)."
  }
}

/// Corc's own last look at the index, kept so that a relaunch does not look again the same day.
public struct CodexLatestCheck: Sendable, Equatable, Codable {
  /// The install the index was chosen for: a different install asks its own index.
  public let kind: CodexInstall.Kind
  /// nil when no look has given an answer yet.
  public let latest: CodexVersion?
  public let checkedAt: Date

  public init(kind: CodexInstall.Kind, latest: CodexVersion?, checkedAt: Date) {
    self.kind = kind
    self.latest = latest
    self.checkedAt = checkedAt
  }
}

/// Keeps `CodexLatestCheck` in Corc's defaults, under a key that Settings' reset does not own.
public struct CodexLatestCheckStore: @unchecked Sendable {
  public static let key = "commandos.codexUpdate.lastCheck"
  // `UserDefaults` is thread-safe.
  private let defaults: UserDefaults

  public init(defaults: UserDefaults) {
    self.defaults = defaults
  }

  /// nil when nothing is saved, or what is saved cannot be read.
  public func load() -> CodexLatestCheck? {
    defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(CodexLatestCheck.self, from: $0) }
  }

  public func save(_ check: CodexLatestCheck) {
    guard let data = try? JSONEncoder().encode(check) else { return }
    defaults.set(data, forKey: Self.key)
  }
}

/// Decides the note. The newest version known is the newer of two answers:
/// - Codex's own cache (`CodexOwnUpdateCache`) in each account folder: a local file, free to read, but
///   only as fresh as the last Codex started outside Corc.
/// - Corc's own look at the install's index (`CodexReleaseIndex`): at most once a day, with a
///   timeout. A failed look is silent, keeps the last answer and waits a day.
///
/// For a Homebrew cask install, once the index has answered, its answer is the newest version: Codex's
/// cache may come from another install of Codex (npm, GitHub) that is ahead of the cask, and the note
/// must never name a version `brew upgrade` cannot install yet (review-cun LOW-5).
///
/// Neither depends on usage being on: the cache is a local file, and the look is one public request,
/// the one Codex itself made each day before R10 turned its check off (corc kept it so, 2026-10-02). Codex's version comes from its install's files (`CodexInstall`). When that cannot be
/// read, nothing is looked up. A version skipped with "Skip until next version" in Codex's own dialog,
/// in any account's cache, gets no note, as in Codex; a newer one does.
public actor CodexUpdateCheck {
  /// "At most once a day".
  public static let checkInterval: TimeInterval = 24 * 60 * 60

  private let executablePath: String
  private let codexHomes: [String]
  private let store: CodexLatestCheckStore
  private let fetcher: any CodexReleaseFetching
  private let now: @Sendable () -> Date
  private var running: Task<CodexUpdateNote?, Never>?

  /// `executablePath`: the codex Corc launches ("" when none was found). `codexHomes`: every Codex
  /// account folder found.
  public init(
    executablePath: String, codexHomes: [String], store: CodexLatestCheckStore,
    fetcher: any CodexReleaseFetching, now: @escaping @Sendable () -> Date = Date.init
  ) {
    self.executablePath = executablePath
    self.codexHomes = codexHomes
    self.store = store
    self.fetcher = fetcher
    self.now = now
  }

  /// The note, or nil when Codex is current or Corc cannot tell. A call while one runs joins it,
  /// so two Settings windows never look twice.
  public func note() async -> CodexUpdateNote? {
    if let running { return await running.value }
    let task = Task { await self.decide() }
    running = task
    let note = await task.value
    running = nil
    return note
  }

  private func decide() async -> CodexUpdateNote? {
    guard let install = CodexInstall.read(executablePath: executablePath) else { return nil }
    let caches = codexHomes.compactMap { CodexOwnUpdateCache.read(codexHome: $0) }
    let cached = caches.compactMap(\.latest).max()
    let dismissed = Set(caches.compactMap(\.dismissed))
    let looked = await indexLatest(for: install.kind)
    guard let latest = Self.newest(cached: cached, looked: looked, kind: install.kind), latest > install.version,
      !dismissed.contains(latest)
    else { return nil }
    return CodexUpdateNote(latest: latest, install: install)
  }

  /// The newer of the two answers; for a cask install, the index's answer once there is one.
  static func newest(cached: CodexVersion?, looked: CodexVersion?, kind: CodexInstall.Kind) -> CodexVersion? {
    if kind == .homebrewCask, let looked { return looked }
    return [cached, looked].compactMap { $0 }.max()
  }

  /// The index's answer: the saved one when it is less than a day old and for this kind of install,
  /// else a new look, saved whether or not it answers.
  private func indexLatest(for kind: CodexInstall.Kind) async -> CodexVersion? {
    let last = store.load().flatMap { $0.kind == kind ? $0 : nil }
    let time = now()
    if let last, Self.isRecent(last.checkedAt, now: time) { return last.latest }
    let reply = await fetcher.data(from: CodexReleaseIndex.url(for: kind))
    let latest = reply.flatMap { CodexReleaseIndex.latestVersion(for: kind, from: $0) } ?? last?.latest
    store.save(CodexLatestCheck(kind: kind, latest: latest, checkedAt: time))
    return latest
  }

  /// Under a day old. A time ahead of now (the clock went back) is not recent: look again.
  static func isRecent(_ checkedAt: Date, now: Date) -> Bool {
    let age = now.timeIntervalSince(checkedAt)
    return age >= 0 && age < checkInterval
  }
}
