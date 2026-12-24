import CommandOSShell
import Foundation
import SessionPaneCore
import SnapshotCore

/// What every shot shows: fresh fixture projects in the sidebar (the first one open), and the spec's
/// panes running in it. Built once per run, over a real `AppModel` that starts no background services.
@MainActor
struct SnapshotStage {
  let model: AppModel
  let project: ProjectContext
  let paneIDs: [UUID]

  /// How long the panes get to print their output and go quiet (a quiet pane's header reads Idle or
  /// Waiting instead of Working).
  static let paneReadyLimit: TimeInterval = 20
  static let pollInterval = Duration.milliseconds(200)

  static func build(run: SnapshotRun, spec: SnapshotSpec) throws -> SnapshotStage {
    let environment = launchEnvironment(run)
    // Spelled the way the app spells its home (NSHomeDirectory() says /tmp for /private/tmp), so the
    // window subtitle reads ~/projects/<name>, as it does for a real project.
    let projects = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
      .appendingPathComponent("projects", isDirectory: true)
    for folder in [projects, run.root.appendingPathComponent("tmp", isDirectory: true)] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let folders = try spec.fixture.projects.map {
      try SnapshotFixture.createProject(named: $0, in: projects, environment: environment.baseEnvironment)
    }
    // Before AppModel: the toolchain is discovered once, when the first agent launcher is built.
    try installAgentStandIns(home: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true))
    let model = AppModel(launchEnvironment: environment, startsBackgroundServices: false)
    // Newest recent first: open the first project last.
    for folder in folders.reversed() {
      model.open(folder)
    }
    guard let project = model.selectedProject, project.url.path == folders.first?.path else {
      throw SnapshotFixtureError("the first fixture project did not open")
    }
    let projectsByName = Dictionary(
      uniqueKeysWithValues: zip(spec.fixture.projects, folders.map { ProjectContext(url: $0) }))
    let paneIDs = try spec.fixture.panes.map { pane in
      try launch(pane, in: pane.project.flatMap { projectsByName[$0] } ?? project, model: model)
    }
    return SnapshotStage(model: model, project: project, paneIDs: paneIDs)
  }

  /// The run's home gets what Settings ▸ Agents looks for, so it reads like a set-up Mac: a Claude and a
  /// Codex account folder, and a `claude` and `codex` in `~/.local/bin` — the only place a snapshot
  /// looks (`AgentToolchainConfiguration`), so a real CLI is never the one found. Each stand-in only
  /// says what it is and exits; nothing in a snapshot runs them.
  static func installAgentStandIns(home: URL) throws {
    for folder in [".claude", ".codex", ".local/bin"] {
      try FileManager.default.createDirectory(
        at: home.appendingPathComponent(folder, isDirectory: true), withIntermediateDirectories: true)
    }
    for name in ["claude", "codex"] {
      let standIn = home.appendingPathComponent(".local/bin/\(name)", isDirectory: false)
      try Data("#!/bin/sh\necho 'snapshot stand-in, not \(name)' >&2\nexit 1\n".utf8).write(to: standIn)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: standIn.path)
    }
  }

  /// A fixed environment instead of the login shell's: the run's home, system tools only, and a short
  /// prompt, so pane output is the same on every Mac and every run.
  static func launchEnvironment(_ run: SnapshotRun) -> ProcessLaunchEnvironment {
    ProcessLaunchEnvironment(base: [
      "HOME": run.homeURL.path,
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
      "SHELL": "/bin/zsh",
      "TERM": "xterm-256color",
      "LANG": "en_US.UTF-8",
      "USER": "snapshot",
      "LOGNAME": "snapshot",
      "TMPDIR": run.root.appendingPathComponent("tmp", isDirectory: true).path,
      "PS1": "%1~ %# ",
      // A pager would wait for a key that never comes.
      "PAGER": "cat",
    ])
  }

  /// The pane's script under `zsh -f`, with `run` defined, then an idle tail: a live prompt for a
  /// shell, silence for an agent stand-in. No PROMPT_SP: its end-of-line mark showed as a stray `%`.
  static func script(for pane: SnapshotPaneSpec) -> String {
    let idle = pane.kind == .shell ? "exec /bin/zsh -f -o no_prompt_sp -i" : "exec /bin/sleep 86400"
    return """
      run() { print -rn -- "${(%)PS1}"; print -r -- "$*"; eval "$*"; }
      \(pane.script)
      \(idle)
      """
  }

  private static func launch(_ pane: SnapshotPaneSpec, in project: ProjectContext, model: AppModel) throws -> UUID {
    let request = SessionLaunchRequest(
      commandName: "zsh", configuredExecutablePath: "/bin/zsh", arguments: ["-f", "-c", script(for: pane)],
      projectDirectory: project.url.path)
    switch pane.kind {
    case .shell:
      guard let sessions = model.sessionHost as? SessionsLane else {
        throw SnapshotFixtureError("the Sessions pane is not wired")
      }
      return try sessions.launchScripted(request, label: pane.label, project: project)
    case .agent:
      guard let agents = model.agentLauncher else { throw SnapshotFixtureError("the agent launcher is not wired") }
      return try agents.launchStandIn(request, label: pane.label, project: project)
    }
  }

  /// Waits until every pane has printed something and gone quiet; false if `paneReadyLimit` passed.
  func waitForPanes() async -> Bool {
    let deadline = Date().addingTimeInterval(Self.paneReadyLimit)
    while Date() < deadline {
      if paneIDs.allSatisfy(isReady) { return true }
      try? await Task.sleep(for: Self.pollInterval)
    }
    return false
  }

  private func isReady(_ id: UUID) -> Bool {
    let shells = (model.sessionHost as? SessionsLane)?.shellPanes ?? []
    guard let pane = shells.first(where: { $0.id == id }) ?? model.agentLauncher?.pane(id) else { return false }
    let activity = pane.activity.snapshot()
    guard activity.lastOutputAtNanos != nil else { return false }
    if case .working = PaneStatusClassifier.classify(activity, kind: pane.metadata.kind, nowNanos: PaneClock.nowNanos()) {
      return false
    }
    return true
  }

  /// Opens the spec's file in every live file workspace of the project — a new workspace window builds
  /// its own. Waits a moment for the workspace to appear; false if it never did.
  func openFile(_ relativePath: String?) async -> Bool {
    guard let relativePath else { return true }
    let url = project.url.appendingPathComponent(relativePath, isDirectory: false)
    for _ in 0..<15 {
      let workspaces = FileWorkspaceViewModel.liveWorkspaces.filter { $0.project.id == project.id }
      if !workspaces.isEmpty {
        workspaces.forEach { $0.open(url) }
        return true
      }
      try? await Task.sleep(for: Self.pollInterval)
    }
    return false
  }
}
