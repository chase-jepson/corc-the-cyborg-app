import AgentStateCore
import Foundation

/// What `commandos-agent` is asked to do (plan §3.1).
public enum HelperSubcommand: String, Sendable, CaseIterable {
  /// The hook command Claude runs for each hook event (§3.3 #1).
  case hook
  /// Claude's status line: records a projection, then runs the user's own command (§3.3 #2).
  case statusline
  /// The stdio MCP server agents talk to (§3.9).
  case mcp
}

/// One `commandos-agent` command line — the contract between the app, which writes it into
/// `--settings` and `--mcp-config` (I1a), and the helper, which parses it here:
///
/// ```text
/// commandos-agent hook       --data-root <path> --socket <path> --agent <id> --generation <n> --event <name>
/// commandos-agent statusline --data-root <path> --socket <path> --agent <id> --generation <n> [-- <command>]
/// commandos-agent mcp        --data-root <path> --socket <path> --agent <id> --generation <n>
/// ```
///
/// The data root and the socket are always arguments, never derived from HOME (A14, I27): a Debug app
/// with its own data folder and the real HOME gets its agents' signals and messages, never the
/// installed app's. The user's status-line command is one argument after `--` (I29).
///
/// One owner (corc3's ruling): the app builds every helper command line with this type —
/// `arguments` for the MCP server's `args`, `shellCommand(helperPath:)` for a hook or the status
/// line — and never keeps a copy of the format. `parse`, `arguments` and `shellCommand(helperPath:)`
/// are its stable API; `HelperInvocationTests` pins the argument order.
public struct HelperInvocation: Sendable, Equatable {
  public static let dataRootOption = "--data-root"
  public static let socketOption = "--socket"
  public static let agentOption = "--agent"
  public static let generationOption = "--generation"
  public static let eventOption = "--event"
  public static let commandSeparator = "--"
  /// The longest hook event name taken (`UserPromptSubmit` is 16).
  static let maximumEventLength = 64

  public let subcommand: HelperSubcommand
  /// Corc's data folder (the Debug override included); `signals.jsonl` lives under it.
  public let dataRoot: String
  public let socketPath: String
  public let agent: AgentRef
  /// The hook event (`hook` only).
  public let event: String?
  /// The user's own status-line command (`statusline` only); nil when he has none.
  public let command: String?

  public init(
    subcommand: HelperSubcommand, dataRoot: String, socketPath: String, agent: AgentRef, event: String? = nil,
    command: String? = nil
  ) {
    self.subcommand = subcommand
    self.dataRoot = dataRoot
    self.socketPath = socketPath
    self.agent = agent
    self.event = event
    self.command = command
  }

  /// The arguments after the helper path.
  public var arguments: [String] {
    var words = [
      subcommand.rawValue,
      Self.dataRootOption, dataRoot,
      Self.socketOption, socketPath,
      Self.agentOption, agent.agentID.description,
      Self.generationOption, agent.generation.description,
    ]
    if subcommand == .hook, let event { words += [Self.eventOption, event] }
    if subcommand == .statusline, let command { words += [Self.commandSeparator, command] }
    return words
  }

  /// The shell string Claude runs for a hook or the status line: the helper path and every argument
  /// POSIX single-quote-escaped (I29). The MCP server needs no shell; its config carries `arguments`.
  public func shellCommand(helperPath: String) -> String {
    ShellQuoting.command([helperPath] + arguments)
  }

  /// The layout under `dataRoot`.
  public func dataLayout() throws -> AgentDataLayout {
    try AgentDataLayout(dataFolder: URL(fileURLWithPath: dataRoot, isDirectory: true))
  }

  /// The user's command after `--`, read on its own: a status line runs it even when the options
  /// before it are bad (a spool failure never skips the exec). nil when there is no `--`, or nothing
  /// after it; `commandNotOneArgument` when more than one word follows.
  public static func statusLineCommand(in arguments: [String]) throws(HelperArgumentError) -> String? {
    guard let separator = arguments.firstIndex(of: commandSeparator) else { return nil }
    let after = arguments[arguments.index(after: separator)...]
    guard after.count <= 1 else { throw .commandNotOneArgument(after.count) }
    return after.first
  }

  /// Parses the arguments after the helper path.
  public static func parse(_ arguments: [String]) throws(HelperArgumentError) -> HelperInvocation {
    guard let first = arguments.first else { throw .missingSubcommand }
    guard let subcommand = HelperSubcommand(rawValue: first) else { throw .unknownSubcommand(first) }
    var options = Array(arguments.dropFirst())
    var command: String?
    if subcommand == .statusline {
      command = try statusLineCommand(in: options)
      if let separator = options.firstIndex(of: commandSeparator) { options = Array(options[..<separator]) }
    }
    let values = try optionValues(options, allowed: allowedOptions(for: subcommand))
    let invocation = HelperInvocation(
      subcommand: subcommand,
      dataRoot: try dataRoot(values[dataRootOption]),
      socketPath: try socketPath(values[socketOption]),
      agent: AgentRef(agentID: try agentID(values[agentOption]), generation: try generation(values[generationOption])),
      event: subcommand == .hook ? try event(values[eventOption]) : nil,
      command: command)
    return invocation
  }

  private static func allowedOptions(for subcommand: HelperSubcommand) -> Set<String> {
    let common: Set<String> = [dataRootOption, socketOption, agentOption, generationOption]
    return subcommand == .hook ? common.union([eventOption]) : common
  }

  /// `--name value` pairs; each allowed option at most once, nothing else.
  private static func optionValues(_ words: [String], allowed: Set<String>) throws(HelperArgumentError) -> [String: String] {
    var values: [String: String] = [:]
    var index = words.startIndex
    while index < words.endIndex {
      let name = words[index]
      guard allowed.contains(name) else { throw .unknownOption(name) }
      guard values[name] == nil else { throw .repeatedOption(name) }
      let valueIndex = words.index(after: index)
      guard valueIndex < words.endIndex else { throw .missingValue(name) }
      values[name] = words[valueIndex]
      index = words.index(after: valueIndex)
    }
    return values
  }

  private static func dataRoot(_ value: String?) throws(HelperArgumentError) -> String {
    guard let value else { throw .missingOption(dataRootOption) }
    guard value.hasPrefix("/"), (try? AgentDataLayout(dataFolder: URL(fileURLWithPath: value, isDirectory: true))) != nil else {
      throw .badDataRoot(value)
    }
    return value
  }

  private static func socketPath(_ value: String?) throws(HelperArgumentError) -> String {
    guard let value else { throw .missingOption(socketOption) }
    guard value.hasPrefix("/"), value.utf8.count <= BridgeSocketPath.maximumBytes else { throw .badSocket(value) }
    return value
  }

  private static func agentID(_ value: String?) throws(HelperArgumentError) -> AgentID {
    guard let value else { throw .missingOption(agentOption) }
    guard let id = AgentID(value) else { throw .badAgent(value) }
    return id
  }

  private static func generation(_ value: String?) throws(HelperArgumentError) -> Generation {
    guard let value else { throw .missingOption(generationOption) }
    guard value.allSatisfy(\.isASCII), let raw = UInt64(value), let generation = Generation(rawValue: raw) else {
      throw .badGeneration(value)
    }
    return generation
  }

  private static func event(_ value: String?) throws(HelperArgumentError) -> String {
    guard let value else { throw .missingOption(eventOption) }
    let isName = !value.isEmpty && value.count <= maximumEventLength
      && value.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.letters.contains($0) }
    guard isName else { throw .badEvent(value) }
    return value
  }
}

/// Why a `commandos-agent` command line was refused. The helper never prints it where Claude would
/// read it: a hook stays silent, a status line still runs the user's command.
public enum HelperArgumentError: Error, Equatable, Sendable, CustomStringConvertible {
  case missingSubcommand
  case unknownSubcommand(String)
  case unknownOption(String)
  case repeatedOption(String)
  case missingValue(String)
  case missingOption(String)
  case badDataRoot(String)
  case badSocket(String)
  case badAgent(String)
  case badGeneration(String)
  case badEvent(String)
  /// More than one word after `--`: the user's command must arrive as one argument (I29).
  case commandNotOneArgument(Int)

  public var description: String {
    switch self {
    case .missingSubcommand: "Name a subcommand: hook, statusline or mcp."
    case .unknownSubcommand(let name): "\(name.prefix(40)) is not a subcommand."
    case .unknownOption(let name): "\(name.prefix(40)) is not an option here."
    case .repeatedOption(let name): "\(name) is given twice."
    case .missingValue(let name): "\(name) needs a value."
    case .missingOption(let name): "\(name) is required."
    case .badDataRoot(let value): "\(value.prefix(200)) is not a full folder path."
    case .badSocket(let value): "\(value.prefix(200)) is not a full socket path of at most 103 bytes."
    case .badAgent(let value): "\(value.prefix(40)) is not an agent id."
    case .badGeneration(let value): "\(value.prefix(40)) is not a generation number."
    case .badEvent(let value): "\(value.prefix(40)) is not a hook event name."
    case .commandNotOneArgument(let count): "Expected one command after --, got \(count) words."
    }
  }
}
