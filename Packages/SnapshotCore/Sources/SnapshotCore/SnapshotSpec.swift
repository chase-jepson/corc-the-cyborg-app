import Foundation

/// One snapshot run: which surfaces to render, in which appearances and window sizes, over which
/// fixture state. Read from `spec.json` in the run folder; every field is optional there and a
/// missing one takes `SnapshotSpec.standard`'s value. Unknown keys are refused, so a typo never
/// silently renders the standard set instead (`SnapshotSpec+Decoding.swift`).
public struct SnapshotSpec: Equatable, Sendable {
  public var surfaces: [SnapshotSurface]
  public var appearances: [SnapshotAppearance]
  /// Workspace and Playbooks window sizes, in points. Settings and Help use their own window sizes.
  public var workspaceSizes: [SnapshotSize]
  /// Pixels per point: 2 for Retina output, 1 for half-size files.
  public var scale: Int
  /// How long each window renders before it is captured.
  public var settleSeconds: Double
  /// The whole run's limit; past it the app stops its panes and exits with an error.
  public var timeoutSeconds: Double
  /// Values written into the run's own defaults before the app model starts — e.g. a launch default
  /// or, later, a theme. Never Chase's real defaults (`SnapshotIsolation`).
  public var defaults: [String: SnapshotDefaultValue]
  public var fixture: SnapshotFixtureSpec

  public init(
    surfaces: [SnapshotSurface], appearances: [SnapshotAppearance], workspaceSizes: [SnapshotSize], scale: Int,
    settleSeconds: Double, timeoutSeconds: Double, defaults: [String: SnapshotDefaultValue],
    fixture: SnapshotFixtureSpec
  ) {
    self.surfaces = surfaces
    self.appearances = appearances
    self.workspaceSizes = workspaceSizes
    self.scale = scale
    self.settleSeconds = settleSeconds
    self.timeoutSeconds = timeoutSeconds
    self.defaults = defaults
    self.fixture = fixture
  }

  /// Every surface, light and dark, the sized ones at the default (1280×820) and small (1024×700) sizes,
  /// over three fixture projects with two plain shell panes.
  public static let standard = SnapshotSpec(
    surfaces: SnapshotSurface.allCases,
    appearances: [.light, .dark],
    workspaceSizes: [SnapshotSize(width: 1280, height: 820), SnapshotSize(width: 1024, height: 700)],
    scale: 2,
    settleSeconds: 1.5,
    timeoutSeconds: 240,
    defaults: [:],
    fixture: SnapshotFixtureSpec(
      projects: ["cockpit-demo", "landing-page", "api-server"],
      openFile: "Sources/Demo/Model.swift",
      panes: [
        SnapshotPaneSpec(kind: .shell, label: "zsh", script: "run git status -sb\nrun git log --oneline -3"),
        SnapshotPaneSpec(kind: .shell, label: "zsh", script: "run ls Sources/Demo\nrun wc -l Sources/Demo/*.swift"),
      ]))
}

/// A window the harness can render.
public enum SnapshotSurface: String, CaseIterable, Sendable {
  case workspace
  case settingsGeneral = "settings.general"
  case settingsAgents = "settings.agents"
  case settingsAutomation = "settings.automation"
  case settingsTerminal = "settings.terminal"
  case settingsEditor = "settings.editor"
  case settingsNotifications = "settings.notifications"
  /// Settings ▸ Corc (step 6 I0: a stub until U4 fills it). Not a tab of the real Settings window yet.
  case settingsCorc = "settings.corc"
  case help
  /// The Playbooks window (`Window ▸ Playbooks`).
  case playbooks
  /// The New Session popover's content with the ask a not-ready provider gets (Chase's R11–R14), in
  /// three states side by side. A popover cannot be hosted off screen, so this shows its content.
  case launchAsk = "launch.ask"

  /// Rendered once per `workspaceSizes` entry; the others have their own fixed size.
  public var takesWindowSizes: Bool { self == .workspace || self == .playbooks }

  /// The file-name stem: `settings.general` → `settings-general`.
  public var fileStem: String { rawValue.replacingOccurrences(of: ".", with: "-") }
}

public enum SnapshotAppearance: String, CaseIterable, Sendable {
  case light
  case dark
}

/// A window size in points, written `"1280x820"` in the spec.
public struct SnapshotSize: Equatable, Hashable, Sendable, CustomStringConvertible {
  public let width: Int
  public let height: Int

  public static let widths = 600...4000
  public static let heights = 400...3000

  public init(width: Int, height: Int) {
    self.width = width
    self.height = height
  }

  /// `"1280x820"`; nil for anything else (no spaces, no units).
  public init?(parsing text: String) {
    let parts = text.split(separator: "x", omittingEmptySubsequences: false)
    guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]),
      parts.allSatisfy({ $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) })
    else { return nil }
    self.init(width: width, height: height)
  }

  public var description: String { "\(width)x\(height)" }
}

/// The fixture projects and what is open in them. The first project is the one the workspace shows;
/// the others only fill the sidebar.
public struct SnapshotFixtureSpec: Equatable, Sendable {
  /// Folder names, created fresh under the run's home as `~/projects/<name>`.
  public var projects: [String]
  /// A path inside the first project, opened in the editor; nil opens nothing.
  public var openFile: String?
  /// Session panes, in order; each starts in the first project unless it names another.
  public var panes: [SnapshotPaneSpec]

  public init(projects: [String], openFile: String?, panes: [SnapshotPaneSpec]) {
    self.projects = projects
    self.openFile = openFile
    self.panes = panes
  }
}

/// One session pane: a zsh script run in the project folder. `run <command>` prints the prompt and the
/// command, then runs it, so the pane reads like a real terminal. Never a real agent.
public struct SnapshotPaneSpec: Equatable, Sendable {
  public enum Kind: String, CaseIterable, Sendable {
    /// A shell tile; after the script it sits at a live prompt.
    case shell
    /// A stand-in shown as an agent tile (for agent-state prototypes such as Waiting). After the
    /// script it prints nothing more, so its header turns Waiting once the pane has been quiet a while.
    case agent
  }

  public var kind: Kind
  public var label: String
  public var script: String
  /// One of the fixture's project names; nil starts the pane in the first (open) project. A pane in
  /// another project shows in that project's state (e.g. its sidebar row), not in the open grid.
  public var project: String?

  public init(kind: Kind, label: String, script: String, project: String? = nil) {
    self.kind = kind
    self.label = label
    self.script = script
    self.project = project
  }
}

/// A defaults value from the spec: a JSON bool, integer, number, string, or array of strings.
public enum SnapshotDefaultValue: Equatable, Sendable {
  case bool(Bool)
  case int(Int)
  case double(Double)
  case string(String)
  case strings([String])

  /// The value as `UserDefaults.set(_:forKey:)` takes it.
  public var propertyListValue: Any {
    switch self {
    case .bool(let value): value
    case .int(let value): value
    case .double(let value): value
    case .string(let value): value
    case .strings(let value): value
    }
  }
}

public struct SnapshotSpecError: Error, Equatable, CustomStringConvertible {
  public let description: String

  public init(_ description: String) {
    self.description = description
  }
}
