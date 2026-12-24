import AppKit
import SnapshotCore

/// A snapshot run (`--commandos-snapshot <run folder>`; docs/qa/snapshot-harness.md). It first checks
/// that the run cannot touch the real app's state (`SnapshotIsolation`), then renders every shot in
/// the run's spec to PNG from an app that never activates and never puts a window on screen, and exits.
/// `Scripts/snapshot.sh` prepares the run folder and the isolated app copy this needs.
@MainActor
enum SnapshotRunner {
  enum ExitCode {
    /// The snapshot flag itself was malformed.
    static let usage: Int32 = 64
    /// The isolation guard or the spec refused the run; nothing was built.
    static let refused: Int32 = 65
    /// The fixture or a shot failed.
    static let failed: Int32 = 70
    /// A window reached the screen, or the app came to the front.
    static let visible: Int32 = 71
    /// The spec's `timeoutSeconds` passed.
    static let timedOut: Int32 = 72
  }

  static func run(_ run: SnapshotRun) -> Never {
    let refusals = SnapshotIsolation.refusals(run: run, facts: currentFacts(run))
    guard refusals.isEmpty else {
      stop(ExitCode.refused, "refusing to run:\n- " + refusals.joined(separator: "\n- "))
    }
    guard AppDefaults.store !== UserDefaults.standard else {
      stop(ExitCode.refused, "refusing to run: the app's defaults are the standard domain")
    }
    let spec: SnapshotSpec
    do {
      spec = try run.loadSpec()
    } catch {
      stop(ExitCode.refused, "spec.json: \(error)")
    }
    // Before anything reads a default: SettingsStore.shared and AppModel read theirs as they start.
    for (key, value) in spec.defaults {
      AppDefaults.store.set(value.propertyListValue, forKey: key)
    }

    let app = NSApplication.shared
    // Before any window exists: never in the Dock, never frontmost, never active.
    app.setActivationPolicy(.prohibited)
    NSWindow.allowsAutomaticWindowTabbing = false
    let session = SnapshotSession(run: run, spec: spec)
    app.delegate = session
    withExtendedLifetime(session) { app.run() }
    stop(ExitCode.failed, "the run loop ended before the run did")
  }

  /// Every path as the disk resolves it, so a symlink cannot carry the run's state elsewhere.
  static func currentFacts(_ run: SnapshotRun) -> SnapshotEnvironmentFacts {
    let applicationSupport =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path ?? ""
    return SnapshotEnvironmentFacts(
      bundleIdentifier: Bundle.main.bundleIdentifier,
      homeDirectory: SnapshotPaths.resolved(NSHomeDirectory()),
      applicationSupportDirectory: SnapshotPaths.resolved(applicationSupport),
      defaultsSuitePath: SnapshotPaths.resolved(AppDefaults.snapshotSuitePath ?? ""),
      resolvedRunRoot: SnapshotPaths.resolved(run.root.path),
      accountHome: SnapshotPaths.accountHome().map(SnapshotPaths.resolved) ?? "",
      symlinks: [run.root.path, NSHomeDirectory()].filter(SnapshotPaths.isSymlink),
      homeEntries: (try? FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory())) ?? [],
      preexisting: SnapshotRun.createdFolders.filter {
        var info = stat()
        return lstat(run.root.appendingPathComponent($0).path, &info) == 0
      })
  }

  static func stop(_ code: Int32, _ message: String) -> Never {
    FileHandle.standardError.write(Data("Corc snapshot: \(message)\n".utf8))
    exit(code)
  }
}
