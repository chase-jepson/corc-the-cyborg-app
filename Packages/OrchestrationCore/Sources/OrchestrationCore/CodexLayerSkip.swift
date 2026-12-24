import Darwin

/// What the readers of a folder's `.codex/config.toml` layer skip (CX0 review MED-1). A walk from a launch folder up
/// passes the owner's home folder when the launch is under it, and there `.codex` is not a project's layer: it is the
/// owner's real Codex account home. A Debug run's test home (`AgentToolchain.codexTestHome`) must never read it, so
/// such a run skips a `<folder>/.codex` that IS one of `realHomes`: compared by device and inode through every link,
/// never by spelling. Every other run has no `realHomes` and skips nothing. Reads no file, only stats.
public struct CodexLayerSkip: Sendable, Equatable {
  public let realHomes: [String]

  /// Every run but a Debug test-home run.
  public static let none = CodexLayerSkip(realHomes: [])

  public init(realHomes: [String]) {
    self.realHomes = realHomes
  }

  /// Whether `<folder>/.codex` is a real Codex account home. A path that can't be stat'ed is no home: it holds no
  /// layer either, as the readers find themselves.
  public func skips(folder: String) -> Bool {
    guard !realHomes.isEmpty else { return false }
    let path = folder == "/" ? "/.codex" : folder + "/.codex"
    var layer = stat()
    guard stat(path, &layer) == 0 else { return false }
    return realHomes.contains { home in
      var real = stat()
      return stat(home, &real) == 0 && real.st_dev == layer.st_dev && real.st_ino == layer.st_ino
    }
  }
}
