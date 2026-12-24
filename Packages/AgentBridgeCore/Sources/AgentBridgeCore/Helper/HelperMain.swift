import Darwin
import Foundation

/// `commandos-agent`'s entry point, shared by the executable (which passes AgentSignalsCore's line
/// builders) so its whole behavior lives — and is tested — in this library.
public enum HelperMain {
  /// `arguments` excludes the program path. Never returns.
  public static func run(arguments: [String], projector: SpoolLineProjector) -> Never {
    switch arguments.first.flatMap(HelperSubcommand.init(rawValue:)) {
    case .hook:
      HookProcess.run(arguments: arguments, projector: projector)
    case .statusline:
      StatusLineRelay.run(arguments: arguments, projector: projector, ownExecutablePath: Bundle.main.executablePath)
    case .mcp:
      runMCP(arguments: arguments)
    case nil:
      FileHandle.standardError.write(Data("usage: commandos-agent hook|statusline|mcp --data-root <path> --socket <path> --agent <id> --generation <n> …\n".utf8))
      exit(64)
    }
  }

  /// The MCP server for one agent generation. Bad arguments still serve the protocol, and every tool
  /// call then says why it can't reach Corc — a broken server would only show as a failed MCP
  /// load in the pane.
  static func runMCP(arguments: [String]) -> Never {
    signal(SIGPIPE, SIG_IGN)
    let bridge: any BridgeCalling
    do {
      let invocation = try HelperInvocation.parse(arguments)
      bridge = BridgeClient(socketPath: invocation.socketPath, agent: invocation.agent)
    } catch {
      bridge = UnusableBridge(refusal: BridgeRefusal(.notReachable, "Corc is not reachable: \(error.description)"))
    }
    MCPStdio.serve(MCPServer(bridge: bridge))
    exit(0)
  }
}

/// Answers every call with the same refusal.
struct UnusableBridge: BridgeCalling {
  let refusal: BridgeRefusal

  func call(_ operation: BridgeOperation) async -> Result<BridgeResult, BridgeRefusal> {
    .failure(refusal)
  }
}
