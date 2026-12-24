import AppKit
import SessionPaneCore
import SnapshotCore
import SwiftTerm

/// The snapshot run's app delegate: watches that nothing reaches the screen or the front, keeps the
/// run inside its time limit, renders every shot, stops every pane it started, and exits.
@MainActor
final class SnapshotSession: NSObject, NSApplicationDelegate {
  private let run: SnapshotRun
  private let spec: SnapshotSpec
  private var manifest = SnapshotManifest()
  private var screenTimer: Timer?
  private var screenChecks = 0

  /// How often the run checks that none of its windows is on screen and it is not frontmost.
  private static let screenCheckInterval: TimeInterval = 0.1
  /// After a window closes, before the next one borrows its terminal views.
  private static let teardownPause = Duration.milliseconds(200)

  /// What a snapshot cannot show as the screen does (see `SnapshotCapture`).
  static let knownDifferences = [
    "Liquid Glass and blur materials cannot be drawn off screen: the sidebar, toolbar buttons and the Help "
      + "search field (dark mode) show the window background instead of a blur of what is behind.",
    "Vibrant sidebar text is drawn in the plain label colors; vibrant icons keep their raw color, so "
      + "sidebar icons are dim in dark mode. Colored shapes in sidebar rows (status dots) get their vibrant "
      + "color as if over the window background.",
    "The selected sidebar row is drawn as a flat selection color.",
    "The window draws as the active window, but its close, minimize and zoom buttons stay gray.",
    "Settings ▸ Notifications & Usage shows \"Checking…\" for macOS notifications: a snapshot never asks macOS.",
    "Settings windows are AppKit's toolbar tab window around each tab's real content; the Settings scene "
      + "builds the same kind of window, but its toolbar can differ in detail.",
    "Settings ▸ Agents shows the run's stand-ins, ~/.local/bin/claude and ~/.local/bin/codex.",
    "Switches that are on draw a gray track, as in an inactive window.",
    "Terminal output is laid out for an 80-column terminal, then shown at the pane's width.",
  ]

  init(run: SnapshotRun, spec: SnapshotSpec) {
    self.run = run
    self.spec = spec
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    watchScreen()
    startDeadline()
    Task { await renderAll() }
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

  private func renderAll() async {
    do {
      try FileManager.default.createDirectory(at: run.outputURL, withIntermediateDirectories: true)
      let stage = try SnapshotStage.build(run: run, spec: spec)
      if !(await stage.waitForPanes()) {
        manifest.notes.append("Some panes were still printing after \(Int(SnapshotStage.paneReadyLimit)) s.")
      }
      for shot in SnapshotPlan.shots(for: spec) {
        try await render(shot, stage: stage)
      }
      manifest.notes += Self.knownDifferences
      manifest.notes.append(
        "Checked \(screenChecks) times, every \(Int(Self.screenCheckInterval * 1000)) ms: no window on screen, "
          + "never frontmost.")
      try manifest.encoded().write(to: run.outputURL.appendingPathComponent("manifest.json"))
      finish(0, "wrote \(manifest.entries.count) PNGs to \(run.outputURL.path)")
    } catch {
      finish(SnapshotRunner.ExitCode.failed, "\(error)")
    }
  }

  private func render(_ shot: SnapshotShot, stage: SnapshotStage) async throws {
    // The shot's appearance is the theme's macOS input (themes plan A7b): a named theme forces its own.
    stage.model.theme.setSystemAppearance(isDark: shot.appearance == .dark)
    let appearance = stage.model.theme.windowAppearance(
      system: NSAppearance(named: shot.appearance == .dark ? .darkAqua : .aqua))
    NSApp.appearance = appearance
    let window = SnapshotSurfaces.window(
      for: shot, model: stage.model, scale: CGFloat(spec.scale), appearance: appearance)
    window.contentView?.layoutSubtreeIfNeeded()
    if shot.surface == .workspace, !(await stage.openFile(spec.fixture.openFile)) {
      manifest.notes.append("\(shot.fileName): the file workspace never appeared, so no file is open.")
    }
    try await Task.sleep(for: .seconds(spec.settleSeconds))

    // The terminal paints itself in draw(_:), which a window that is never on screen never runs.
    let image = try SnapshotCapture.png(of: window, redrawing: [TerminalView.self])
    try image.png.write(to: run.outputURL.appendingPathComponent(shot.fileName))
    // A capture can fail without an error: a compositor-only effect the capture cannot flatten may
    // wipe the whole window. Such a shot is one flat color; stop rather than hand it over.
    if let decoded = NSBitmapImageRep(data: image.png), CaptureDetail.share(of: decoded) < CaptureDetail.blankThreshold {
      throw SnapshotCaptureError(
        "\(shot.fileName) came out blank: an effect the capture cannot draw probably wiped it "
          + "(see docs/qa/snapshot-harness.md; --keep keeps the PNG)")
    }
    let points = window.frame.size
    manifest.entries.append(
      SnapshotManifest.Entry(
        file: shot.fileName, surface: shot.surface.rawValue, appearance: shot.appearance.rawValue,
        widthPoints: Int(points.width), heightPoints: Int(points.height), widthPixels: image.pixelWidth,
        heightPixels: image.pixelHeight))
    window.close()
    try await Task.sleep(for: Self.teardownPause)
  }

  // MARK: - Guards

  private func watchScreen() {
    let pid = getpid()
    let timer = Timer(timeInterval: Self.screenCheckInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkScreen(pid: pid) }
    }
    RunLoop.main.add(timer, forMode: .common)
    screenTimer = timer
    checkScreen(pid: pid)
  }

  private func checkScreen(pid: pid_t) {
    screenChecks += 1
    if ScreenPresence.onScreenWindowCount(pid: pid) > 0 {
      finish(SnapshotRunner.ExitCode.visible, "a window reached the screen; stopped")
    }
    if NSApp.isActive || NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
      finish(SnapshotRunner.ExitCode.visible, "the app came to the front; stopped")
    }
  }

  /// Off the main thread, so a stuck main thread still ends the run.
  private func startDeadline() {
    let seconds = spec.timeoutSeconds
    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + seconds) {
      LiveSessionRegistries.shared.shutDownAll()
      FileHandle.standardError.write(Data("Corc snapshot: timed out after \(Int(seconds)) s\n".utf8))
      exit(SnapshotRunner.ExitCode.timedOut)
    }
  }

  /// Stops every pane this run started (bounded, about 1.5 s), then exits.
  private func finish(_ code: Int32, _ message: String) -> Never {
    screenTimer?.invalidate()
    LiveSessionRegistries.shared.shutDownAll()
    let stream = code == 0 ? FileHandle.standardOutput : FileHandle.standardError
    stream.write(Data("Corc snapshot: \(message)\n".utf8))
    exit(code)
  }
}
