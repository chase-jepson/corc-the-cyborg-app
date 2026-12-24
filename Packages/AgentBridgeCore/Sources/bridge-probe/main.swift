import AgentBridgeCore
import AgentStateCore
import Darwin
import Foundation

// A test helper for AgentBridgeCore (plan S5 #3, #5, #7). Not shipped.
//
//   bridge-probe serve <data folder>           a second Corc: try to serve the bridge, print, wait
//                                               for stdin to close, stop
//   bridge-probe serve-starved <data folder>   serve, then use up every file descriptor, print; a
//                                               "free" line on stdin gives them back; then wait
//   bridge-probe agent <helper args>           `commandos-agent` with a stand-in line builder, for the
//                                               process tests of hook and statusline; the real line
//                                               format is AgentSignalsCore's
//   bridge-probe tree <seconds>                print its pid, then sleep: a stand-in pane root

func say(_ line: String) {
  FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

/// Every call refused: this probe owns no agent panes.
struct NoPanes: AgentProcessDirectory {
  func paneRoot(of agent: AgentRef) async -> AgentProcessIdentity? { nil }
}

struct RefuseAll: BridgeRequestHandling {
  func handle(_ call: BridgeCall) async -> Result<BridgeResult, BridgeRefusal> {
    .failure(BridgeRefusal(.refused, "probe"))
  }
}

/// Like AgentSignalsCore's builders, it decodes the stdin recursively, so the nesting tests meet what
/// a real builder would. Its line: `{"agent":…,"at":…,"event":…,"gen":…,"parsed":"yes"|"no",
/// "src":…,"stdin_bytes":…}`. Test commands at the start of stdin (never JSON, so never sent by Claude):
///
///   COMMANDOS-TEST-TRAP            a Swift trap (`fatalError`) inside the builder
///   COMMANDOS-TEST-RECURSE <n>     n nested calls of about 1 KB of stack each, then the line
let standInProjector = SpoolLineProjector(
  hookLine: { stdin, event, agent, at, _, _ in
    standInLine(stdin, ["src": "hook", "event": event, "agent": agent.agentID.description, "gen": "\(agent.generation)",
                        "at": "\(at.timeIntervalSince1970)"])
  },
  statusLine: { stdin, agent, at in
    standInLine(stdin, ["src": "statusline", "agent": agent.agentID.description, "gen": "\(agent.generation)",
                        "at": "\(at.timeIntervalSince1970)"])
  })

func standInLine(_ stdin: Data, _ fields: [String: String]) -> Data {
  let head = String(decoding: stdin.prefix(64), as: UTF8.self)
  if head.hasPrefix("COMMANDOS-TEST-TRAP") { fatalError("stand-in trap") }
  var fields = fields
  let recurse = "COMMANDOS-TEST-RECURSE "
  if head.hasPrefix(recurse), let depth = Int(head.dropFirst(recurse.count).prefix(while: \.isNumber)) {
    fields["recursed"] = "\(burnStack(depth))"
  }
  fields["parsed"] = (try? JSONDecoder().decode(JSONValue.self, from: stdin)) == nil ? "no" : "yes"
  fields["stdin_bytes"] = "\(stdin.count)"
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys]
  return ((try? encoder.encode(fields)) ?? Data()) + Data("\n".utf8)
}

/// `depth` nested calls, each holding about 1 KB of stack.
@inline(never)
func burnStack(_ depth: Int) -> Int {
  var pad = (SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>(),
             SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>(),
             SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>(), SIMD64<UInt8>())
  pad.0[0] = UInt8(truncatingIfNeeded: depth)
  pad.15[63] = pad.0[0]
  guard depth > 0 else { return Int(pad.15[63]) }
  return burnStack(depth - 1) + Int(pad.15[63] & 1)
}

/// Lowers the open-file limit and fills it, so the server's `accept` fails with EMFILE. The hard limit
/// drops too: something in the process raises a lowered soft limit again (measured).
func useUpFileDescriptors() -> [Int32] {
  var limit = rlimit(rlim_cur: 64, rlim_max: 64)
  setrlimit(RLIMIT_NOFILE, &limit)
  var held: [Int32] = []
  while true {
    let descriptor = open("/dev/null", O_RDONLY)
    guard descriptor >= 0 else { break }
    held.append(descriptor)
  }
  return held
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "agent":
  HelperMain.run(arguments: Array(arguments.dropFirst()), projector: standInProjector)
case "serve" where arguments.count == 2, "serve-starved" where arguments.count == 2:
  do {
    let layout = try AgentDataLayout(dataFolder: URL(fileURLWithPath: arguments[1], isDirectory: true))
    switch try BridgeServer.start(layout: layout, verifier: PeerVerifier(directory: NoPanes()), handler: RefuseAll()) {
    case .serving(let server):
      if arguments[0] == "serve-starved" {
        let held = useUpFileDescriptors()
        say(held.isEmpty ? "bridge=not-starved" : "bridge=starved")
        while let line = readLine(), line != "free" {}
        held.forEach { close($0) }
        say("bridge=freed")
      } else {
        say("bridge=serving")
      }
      _ = FileHandle.standardInput.readDataToEndOfFile()
      server.stop()
    case .anotherCommandOSServes:
      say("bridge=off")
      _ = FileHandle.standardInput.readDataToEndOfFile()
    }
  } catch {
    say("error=\(error)")
    exit(1)
  }
case "tree" where arguments.count == 2:
  say("pid=\(getpid())")
  sleep(UInt32(arguments[1]) ?? 30)
default:
  say("usage: bridge-probe serve|serve-starved|agent|tree …")
  exit(64)
}
