import Foundation
import SwiftTerm

// TH4a probe (unpublished plan "themes" A3, A12). Usage: run.sh <scenario> <outdir> <cwd>
// Runs one agent CLI in a PTY. SwiftTerm's headless `Terminal` answers every query (as the app's view
// would); the probe logs every byte both ways (events.jsonl), dumps the screen at checkpoints, and can
// inject extra bytes (duplicate OSC 11 replies, mode-2031 reports, focus events) and resize.

func rgb8(_ hex: String) -> Color {
  let v = UInt32(hex, radix: 16)!
  return Color(red: UInt16((v >> 16) & 0xFF) * 257, green: UInt16((v >> 8) & 0xFF) * 257, blue: UInt16(v & 0xFF) * 257)
}

struct Palette { let name: String; let fg: String; let bg: String }
let harborLight = Palette(name: "harborLight", fg: "0f1a33", bg: "f7f8fb")
let claudeDark = Palette(name: "claudeDark", fg: "e8e6e3", bg: "16161a")
let systemDark = Palette(name: "systemDark", fg: "8a8a8a", bg: "000000")

enum Action {
  case switchPalette(Palette, report: String?)  // re-color the terminal, then inject a report
  case inject(String, label: String)
  case snapshot(String)
  case resize(cols: Int, rows: Int)
  /// Codex's "Update available" dialog: choose 2 (Skip, not persisted), and press Enter only when the
  /// selection is visibly on "2. Skip" (Enter on option 1 would run brew upgrade).
  case codexSkipUpdate
  case quit
}

struct Scenario {
  let executable: String
  let args: [String]
  let palette: Palette
  let extraEnv: [String: String]
  let duplicateOSC11: Bool
  let timeline: [(Double, Action)]
  let deadline: Double
}

/// Resolved by `run.sh` (`command -v claude` / `command -v codex`), never hard-coded.
let claudeExe = ProcessInfo.processInfo.environment["PROBE_CLAUDE_BIN"] ?? "/usr/bin/false"
let codexExe = ProcessInfo.processInfo.environment["PROBE_CODEX_BIN"] ?? "/usr/bin/false"

func scenario(_ name: String, out: String, cwd: String) -> Scenario? {
  let debug = ["--debug-file", out + "/claude-debug.log"]
  let auto = ["--settings", "{\"theme\":\"auto\"}"]
  let model = ["--model", "haiku"]
  let quitTail: [(Double, Action)] = [(28, .snapshot("final")), (29, .quit)]
  switch name {
  case "claude-light":
    return Scenario(
      executable: claudeExe, args: model + auto + debug, palette: harborLight, extraEnv: [:],
      duplicateOSC11: true,
      timeline: [(10, .snapshot("start")), (12, .switchPalette(claudeDark, report: "\u{1B}[?997;1n")),
                 (18, .snapshot("after-push"))] + quitTail, deadline: 36)
  case "claude-dark":
    return Scenario(
      executable: claudeExe, args: model + auto + debug, palette: claudeDark, extraEnv: [:],
      duplicateOSC11: true,
      timeline: [(10, .snapshot("start")), (12, .switchPalette(harborLight, report: "\u{1B}[?997;2n")),
                 (18, .snapshot("after-push"))] + quitTail, deadline: 36)
  case "claude-black":
    return Scenario(
      executable: claudeExe, args: model + auto + debug, palette: systemDark, extraEnv: [:],
      duplicateOSC11: false, timeline: [(10, .snapshot("start")), (11, .quit)], deadline: 20)
  case "claude-colorfgbg":
    return Scenario(
      executable: claudeExe, args: model + auto + debug, palette: harborLight, extraEnv: ["COLORFGBG": "0;15"],
      duplicateOSC11: false, timeline: [(10, .snapshot("start")), (11, .quit)], deadline: 20)
  case "claude-bogus":
    return Scenario(
      executable: claudeExe, args: model + ["--settings", "{\"theme\":\"bogus\"}"] + debug, palette: claudeDark,
      extraEnv: [:], duplicateOSC11: false, timeline: [(10, .snapshot("start")), (11, .quit)], deadline: 20)
  case "claude-resume":
    return Scenario(
      executable: claudeExe,
      args: ["--resume", UUID().uuidString.lowercased()] + model + auto + debug, palette: claudeDark,
      extraEnv: [:], duplicateOSC11: false, timeline: [(8, .snapshot("start")), (9, .quit)], deadline: 16)
  case "codex-main":
    // A one-run trust override (`-c`), never saved: the probe must not write Codex's config.
    return Scenario(
      executable: codexExe,
      args: ["-m", "gpt-6-sol", "-c", "notify=[]",
             "-c", "projects.\(cwd).trust_level=\"trusted\""], palette: harborLight, extraEnv: [:],
      duplicateOSC11: false,
      timeline: [(6, .codexSkipUpdate), (10, .snapshot("main")),
                 (11, .inject("\u{1B}[O", label: "focus-out")), (12, .inject("\u{1B}[I", label: "focus-in")),
                 (14, .switchPalette(claudeDark, report: nil)),
                 (15, .inject("\u{1B}[O", label: "focus-out")), (16, .inject("\u{1B}[I", label: "focus-in")),
                 (18, .resize(cols: 110, rows: 32)), (22, .snapshot("after-resize")), (23, .quit)],
      deadline: 32)
  case "codex-light":
    return Scenario(
      executable: codexExe, args: ["-m", "gpt-6-sol", "-c", "notify=[]"], palette: harborLight, extraEnv: [:],
      duplicateOSC11: false,
      timeline: [(8, .snapshot("start")),
                 (9, .inject("\u{1B}[O", label: "focus-out")), (10, .inject("\u{1B}[I", label: "focus-in")),
                 (12, .switchPalette(claudeDark, report: nil)),
                 (13, .inject("\u{1B}[O", label: "focus-out")), (14, .inject("\u{1B}[I", label: "focus-in")),
                 (16, .resize(cols: 110, rows: 32)), (20, .snapshot("after-resize")), (21, .quit)],
      deadline: 30)
  default:
    return nil
  }
}

/// Dropped from the child's environment, exactly as `AgentLaunchResolver.removedEnvironmentPrefixes`.
let removedPrefixes = [
  "GIT_", "CLAUDECODE", "CLAUDE_CODE_", "CLAUDE_EFFORT", "CLAUDE_PID", "CLAUDE_PLUGIN_", "AI_AGENT",
  "NoDefaultCurrentDirectoryInExePath", "VSCODE_", "TERM_PROGRAM", "CODEX_COMPANION_", "CODEX_SANDBOX",
  "CODEX_THREAD_ID", "CLAUDE_CONFIG_DIR", "COLORFGBG", "PROBE_",
]

final class Probe: TerminalDelegate, LocalProcessDelegate {
  let queue = DispatchQueue(label: "probe")
  var terminal: Terminal!
  var process: LocalProcess!
  let start = Date()
  let out: String
  let events: FileHandle
  let scenario: Scenario
  var osc11Answers = 0
  var done = DispatchSemaphore(value: 0)
  var finished = false
  var exitCode: Int32?? = nil

  init(scenario: Scenario, out: String) {
    self.scenario = scenario
    self.out = out
    FileManager.default.createFile(atPath: out + "/events.jsonl", contents: nil)
    events = FileHandle(forWritingAtPath: out + "/events.jsonl")!
    var options = TerminalOptions.default
    options.cols = 100
    options.rows = 30
    terminal = Terminal(delegate: self, options: options)
    apply(scenario.palette)
    process = LocalProcess(delegate: self, dispatchQueue: queue)
  }

  var elapsed: Double { Date().timeIntervalSince(start) }

  func log(_ kind: String, _ bytes: [UInt8], note: String = "") {
    let hex = bytes.map { String(format: "%02x", $0) }.joined()
    let note = note.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    let line = "{\"t\":\(String(format: "%.4f", elapsed)),\"k\":\"\(kind)\",\"n\":\"\(note)\",\"h\":\"\(hex)\"}\n"
    events.write(line.data(using: .utf8)!)
  }

  func apply(_ palette: Palette) {
    terminal.foregroundColor = rgb8(palette.fg)
    terminal.backgroundColor = rgb8(palette.bg)
  }

  // MARK: LocalProcessDelegate
  func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
    self.exitCode = .some(exitCode)
    log("exit", [], note: "\(exitCode.map(String.init) ?? "nil")")
    finish()
  }

  func dataReceived(slice: ArraySlice<UInt8>) {
    log("out", Array(slice))
    terminal.feed(buffer: slice)
  }

  func getWindowSize() -> winsize {
    winsize(ws_row: UInt16(terminal.rows), ws_col: UInt16(terminal.cols), ws_xpixel: 16, ws_ypixel: 16)
  }

  // MARK: TerminalDelegate
  func send(source: Terminal, data: ArraySlice<UInt8>) {
    let bytes = Array(data)
    log("ans", bytes)
    process.send(data: data)
    let text = String(decoding: bytes, as: UTF8.self)
    if scenario.duplicateOSC11, text.contains("]11;"), osc11Answers < 2 {
      osc11Answers += 1
      for delay in [0.0, 0.5, 2.0] {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
          guard let self, !self.finished else { return }
          self.inject(bytes, label: "dup-osc11+\(delay)")
        }
      }
    }
  }

  func inject(_ bytes: [UInt8], label: String) {
    log("inj", bytes, note: label)
    process.send(data: bytes[...])
  }

  func screenText() -> String {
    (0..<terminal.rows).map { terminal.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }
      .joined(separator: "\n")
  }

  func snapshot(_ label: String) {
    var lines: [String] = []
    for row in 0..<terminal.rows {
      lines.append(terminal.getLine(row: row)?.translateToString(trimRight: true) ?? "")
    }
    let text = lines.joined(separator: "\n") + "\n"
    try? text.write(toFile: out + "/screen-\(label).txt", atomically: true, encoding: .utf8)
    log("snap", [], note: label)
  }

  func run(_ action: Action) {
    guard !finished else { return }
    switch action {
    case .switchPalette(let palette, let report):
      apply(palette)
      log("switch", [], note: palette.name)
      if let report { inject(Array(report.utf8), label: "report") }
    case .inject(let text, let label):
      inject(Array(text.utf8), label: label)
    case .snapshot(let label):
      snapshot(label)
    case .resize(let cols, let rows):
      terminal.resize(cols: cols, rows: rows)
      var size = getWindowSize()
      _ = ioctl(process.childfd, TIOCSWINSZ, &size)
      kill(process.shellPid, SIGWINCH)
      log("resize", [], note: "\(cols)x\(rows)")
    case .codexSkipUpdate:
      guard screenText().contains("Update available") else {
        log("skip-update", [], note: "no dialog")
        return
      }
      inject(Array("2".utf8), label: "choose-2")
      queue.asyncAfter(deadline: .now() + 0.6) { [weak self] in
        guard let self, !self.finished else { return }
        let selected = self.screenText().split(separator: "\n").first { $0.contains("\u{203A}") } ?? ""
        if selected.contains("2. Skip") {
          self.inject([0x0D], label: "enter-skip")
        } else {
          self.log("skip-update", [], note: "selection not on Skip; no Enter")
        }
      }
    case .quit:
      inject([0x03], label: "ctrl-c")
      queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
        guard let self, !self.finished else { return }
        self.inject([0x03], label: "ctrl-c")
      }
      queue.asyncAfter(deadline: .now() + 3) { [weak self] in
        guard let self, !self.finished else { return }
        self.log("term", [])
        kill(self.process.shellPid, SIGTERM)
      }
      queue.asyncAfter(deadline: .now() + 5) { [weak self] in
        guard let self, !self.finished else { return }
        self.log("kill", [])
        kill(self.process.shellPid, SIGKILL)
      }
    }
  }

  func finish() {
    guard !finished else { return }
    snapshot("exit")
    finished = true
    done.signal()
  }

  func launch(cwd: String) {
    var env = ProcessInfo.processInfo.environment.filter { key, _ in
      !removedPrefixes.contains(where: { key.hasPrefix($0) })
    }
    env["TERM"] = "xterm-256color"
    env["COLORTERM"] = "truecolor"
    for (key, value) in scenario.extraEnv { env[key] = value }
    let envList = env.map { "\($0.key)=\($0.value)" }
    queue.async {
      self.log("start", [], note: ([self.scenario.executable] + self.scenario.args).joined(separator: " "))
      self.process.startProcess(
        executable: self.scenario.executable, args: self.scenario.args, environment: envList,
        execName: nil, currentDirectory: cwd)
      for (time, action) in self.scenario.timeline {
        self.queue.asyncAfter(deadline: .now() + time) { self.run(action) }
      }
      self.queue.asyncAfter(deadline: .now() + self.scenario.deadline) {
        guard !self.finished else { return }
        self.log("deadline", [])
        kill(self.process.shellPid, SIGKILL)
        self.finish()
      }
    }
  }
}

let arguments = CommandLine.arguments
guard arguments.count == 4, let chosen = scenario(arguments[1], out: arguments[2], cwd: arguments[3]) else {
  FileHandle.standardError.write("usage: ThemeProbe <scenario> <outdir> <cwd>\n".data(using: .utf8)!)
  exit(2)
}
try FileManager.default.createDirectory(atPath: arguments[2], withIntermediateDirectories: true)
let probe = Probe(scenario: chosen, out: arguments[2])
probe.launch(cwd: arguments[3])
probe.done.wait()
Thread.sleep(forTimeInterval: 0.3)
print("scenario \(arguments[1]) finished; exit \(String(describing: probe.exitCode))")
exit(0)
