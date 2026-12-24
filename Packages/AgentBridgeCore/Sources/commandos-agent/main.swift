import AgentBridgeCore
import AgentSignalsCore
import Foundation

// commandos-agent — embedded in the app at Contents/Helpers/commandos-agent (I1a). Its behavior lives
// in AgentBridgeCore (`HelperMain`, tested there); the spool line format is AgentSignalsCore's, which
// also reads it back, so writer and reader cannot drift.
let projector = SpoolLineProjector(
  hookLine: { stdin, event, agent, at, born, keepReply in
    ClaudeHookProjection.line(
      stdin: stdin, event: event, agent: agent.agentID.description, generation: agent.generation.rawValue, at: at,
      born: born, keepReply: keepReply)
  },
  statusLine: { stdin, agent, at in
    StatusLineProjection.line(stdin: stdin, agent: agent.agentID.description, generation: agent.generation.rawValue, at: at)
  })

HelperMain.run(arguments: Array(CommandLine.arguments.dropFirst()), projector: projector)
