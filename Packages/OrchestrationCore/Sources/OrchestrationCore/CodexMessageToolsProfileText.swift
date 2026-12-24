import Foundation

/// What a Codex launch does with Corc's message tools now, for Settings ▸ Automation's words: they follow what the launch
/// will really do (`AutomationLaunchArguments.Parts.forLaunch`, B11). Pure.
public enum CodexFileTools: Sendable, Equatable {
  /// A launch gets the tools.
  case available
  /// Codex typing is off: no launch has them.
  case automationOff
  /// Settings ▸ Messages is off.
  case messagesOff
  /// The write gate holds this Codex version.
  case versionPaused
  /// B11: the user's own setup has a server of that name, or Corc couldn't check. That launch gets none.
  case userServer(UserServerCheck)

  /// `serverCheck` is read only when it can change the answer, as the planner reads it only then.
  public static func of(
    codexWritesEnabled: Bool, messagesEnabled: Bool, writeGateAllows: Bool, serverCheck: () -> UserServerCheck
  ) -> CodexFileTools {
    guard codexWritesEnabled else { return .automationOff }
    guard messagesEnabled else { return .messagesOff }
    guard writeGateAllows else { return .versionPaused }
    let check = serverCheck()
    return check.mayDefineServer ? .userServer(check) : .available
  }
}

/// Settings ▸ Automation's words for Corc's file in a Codex folder (`CodexMessageToolsProfile`, owner ruling G2: "Yes, with
/// clear wording"; new words ship on corc's call, plan §5). Pure.
public enum CodexMessageToolsProfileText {
  public static let sectionTitle = "Codex File"
  public static let addButton = "Add the File Again"
  public static let removeButton = "Remove Corc's Codex File"

  /// Under the rows: what Codex does with the file, so nobody is surprised (G2, the lane's D3).
  public static let footer =
    "In Codex sessions that use this file, Codex saves your /model and notice choices and the folders you trust in it, "
    + "not in your config.toml. A plain codex doesn't read it, so a folder you trust in Corc can ask again there. "
    + "Remove won't delete a file that holds those lines. It shows them, so you can move or delete them first."

  static let toolsWithoutRecap =
    "Codex sessions still get Corc's message tools, but /recap and conversation titles fail in them."
  static let serverFound =
    "Codex sessions get no message tools: your Codex setup, or this file, has a server named commandos."
  static let serverUnchecked =
    "Codex sessions get no message tools: Corc couldn't check your Codex setup for a server named commandos."

  /// The row's one status line.
  static func status(_ state: CodexMessageToolsProfile, path: String, tools: CodexFileTools) -> String {
    switch state {
    case .notWritten:
      switch tools {
      case .available: return "No file yet. Corc writes it when a Codex session next starts with the message tools."
      case .automationOff: return "No file. Corc writes none while Codex typing is off."
      case .messagesOff, .versionPaused, .userServer: return "No file. Corc writes it only for a Codex session with the message tools."
      }
    case .ours(let userLines):
      let lead = "Corc's file is at \(path). " + effectOfCorcsFile(tools)
      return userLines.isEmpty ? lead : lead + " It also holds lines Corc did not write:"
    case .notOurs:
      return "A file Corc did not write is at \(path), so Corc leaves it alone." + effectWithoutTheFile(tools)
    case .removedByUser:
      return "You removed Corc's file, so Corc won't write it again." + effectWithoutTheFile(tools)
    case .unwritable(let why):
      return "Corc can't use its file at \(path): \(why)" + effectWithoutTheFile(tools)
    }
  }

  private static func effectOfCorcsFile(_ tools: CodexFileTools) -> String {
    switch tools {
    case .available: return "Codex sessions have the message tools, and /recap and conversation titles work."
    case .automationOff: return "Codex sessions don't use it while Codex typing is off."
    case .messagesOff: return "Codex sessions don't use it while Messages between agents is off."
    case .versionPaused: return "Codex sessions don't use it while Corc can't type into this Codex version."
    case .userServer(.defined): return "Codex sessions get no message tools: your Codex setup has a server named commandos."
    case .userServer: return serverUnchecked
    }
  }

  /// With no file in use: only what is true of a session. With no tools for a reason of Settings', it says nothing of them.
  private static func effectWithoutTheFile(_ tools: CodexFileTools) -> String {
    switch tools {
    case .available: return " " + toolsWithoutRecap
    case .userServer(.defined): return " " + serverFound
    case .userServer: return " " + serverUnchecked
    case .automationOff, .messagesOff, .versionPaused: return ""
    }
  }

  /// What a click on Remove says when it did something other than the plain thing; nil when it worked, because the status
  /// line then says so.
  public static func note(for removal: CodexProfileRemoval) -> String? {
    switch removal {
    case .removed: return nil
    case .removedAndNewFileAppeared:
      return "Corc removed its file. A Codex session then saved a choice, which made a new file. Corc leaves that one alone."
    case .refused: return "Corc didn't remove the file: it holds the lines above. Move or delete them, then try again."
    case .notOurs: return "Corc didn't remove the file: Corc did not write it."
    case .setAside(let path, let lines):
      guard !lines.isEmpty else {
        return "A new file took the name of the file Corc was checking. Corc kept both. The older one is at \(path)."
      }
      return "Corc's file held lines it did not write, and a new file took its name while Corc was checking. "
        + "Corc kept both. Your lines are in \(path)."
    case .nothingThere: return "There is no file to remove."
    case .failed(let why): return "Corc couldn't remove the file: \(why)"
    }
  }

  /// What a click on Add the File Again says when it wrote nothing; nil when it worked.
  public static func note(forAdd state: CodexMessageToolsProfile) -> String? {
    switch state {
    case .ours: return nil
    case .notOurs: return "Corc didn't add the file: a file Corc did not write is already there."
    case .unwritable(let why): return "Corc couldn't add the file: \(why)"
    case .notWritten, .removedByUser: return "Corc didn't add the file."
    }
  }

  /// A set-aside file with the user's lines, which Corc never sweeps.
  static func setAsideLine(_ path: String) -> String {
    "A file Corc set aside still holds your lines: \(path). Move them where you want them, then delete that file."
  }
}

/// One Codex folder's row in Settings ▸ Automation. Pure, so the App's view has no decisions in it.
public struct CodexFileRow: Sendable, Equatable, Identifiable {
  /// The Codex folder.
  public let codexHome: String
  public let accountName: String
  public let status: String
  /// The lines Corc did not write: Remove refuses while there are any, and says what is there (G2).
  public let userLines: [String]
  /// Set-aside files that still hold the user's lines (`CodexMessageToolsProfileStore.setAsideFiles`).
  public let setAsideNotes: [String]
  /// Add the File Again shows: the file is gone, or a write failed; and in a Debug test-home run with Codex automation off,
  /// where nothing else writes it (the lane's D1). Never with a file there: it never writes over one.
  public let showsAdd: Bool
  /// Remove shows only for Corc's own file.
  public let showsRemove: Bool

  public var id: String { codexHome }

  /// The row for one folder; nil when there is nothing to do: with Codex automation off, outside a Debug test-home run,
  /// only Corc's own file and a file it set aside show, and Settings otherwise looks as it did before the file existed.
  public init?(
    state: CodexMessageToolsProfile, codexHome: String, accountName: String, codexWritesEnabled: Bool, testHome: String?,
    tools: CodexFileTools, setAsideFiles: [String] = []
  ) {
    let mayAdd = CodexMessageToolsProfile.mayAddByHand(codexWritesEnabled: codexWritesEnabled, testHome: testHome)
    if !mayAdd, !state.isOurs, setAsideFiles.isEmpty { return nil }
    self.codexHome = codexHome
    self.accountName = accountName
    status = CodexMessageToolsProfileText.status(
      state, path: CodexMessageToolsProfile.path(codexHome: codexHome), tools: tools)
    if case .ours(let lines) = state { userLines = lines } else { userLines = [] }
    setAsideNotes = setAsideFiles.map(CodexMessageToolsProfileText.setAsideLine)
    switch state {
    case .removedByUser, .unwritable: showsAdd = mayAdd
    case .notWritten: showsAdd = mayAdd && !codexWritesEnabled
    case .ours, .notOurs: showsAdd = false
    }
    showsRemove = state.isOurs
  }
}
