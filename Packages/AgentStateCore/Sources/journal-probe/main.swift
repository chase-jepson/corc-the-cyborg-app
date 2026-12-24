import AgentStateCore
import Foundation

// A second Corc for the single-writer tests (plan S0 #3, Review Focus 5): it shares the data
// folder and uses the same code. It prints its answers one per line, then exits or waits for stdin to
// close. Not shipped.
//
//   journal-probe append <journal folder> <lock file> <stream>  open, try one append, print, exit
//   journal-probe hold <journal folder> <lock file>             open, print, wait for stdin to close
//   journal-probe hold-bridge <data folder>                     claim the bridge, print, wait
//   journal-probe hold-spawn-exit <journal folder> <lock file>  open, start `sleep 20` (it inherits every
//                                                               descriptor not marked close-on-exec),
//                                                               print its pid, exit without unlocking

func say(_ line: String) {
  FileHandle.standardOutput.write(Data((line + "\n").utf8))
}

func accessName(_ access: JournalAccess) -> String {
  access.isWriter ? "writer" : "read-only"
}

func waitForStdinToClose() {
  _ = FileHandle.standardInput.readDataToEndOfFile()
}

let arguments = Array(CommandLine.arguments.dropFirst())
do {
  switch arguments.first {
  case "append" where arguments.count == 4:
    let journal = try FileEventJournal.open(
      folder: URL(fileURLWithPath: arguments[1], isDirectory: true), lockFile: URL(fileURLWithPath: arguments[2]))
    guard let stream = JournalStream(arguments[3]) else {
      say("error=not a stream name")
      exit(64)
    }
    say("access=\(accessName(journal.access))")
    let head = try await journal.head(of: stream)
    do {
      let range = try await journal.append(
        stream: stream, expectedRevision: head, commandID: UUID(), events: [Data("from the probe".utf8)])
      say("append=ok \(range.lowerBound)")
    } catch let error as JournalError {
      say(error == .readOnly(.anotherWriter) ? "append=refused read-only" : "append=failed \(error)")
    }
    say("head=\(try await journal.head(of: stream))")
  case "hold" where arguments.count == 3:
    let journal = try FileEventJournal.open(
      folder: URL(fileURLWithPath: arguments[1], isDirectory: true), lockFile: URL(fileURLWithPath: arguments[2]))
    say("access=\(accessName(journal.access))")
    waitForStdinToClose()
    journal.close()
  case "hold-spawn-exit" where arguments.count == 3:
    let journal = try FileEventJournal.open(
      folder: URL(fileURLWithPath: arguments[1], isDirectory: true), lockFile: URL(fileURLWithPath: arguments[2]))
    say("access=\(accessName(journal.access))")
    var child: pid_t = 0
    let sleepCommand: [String] = ["/bin/sleep", "20"]
    let argv: [UnsafeMutablePointer<CChar>?] = sleepCommand.map { strdup($0) } + [nil]
    guard posix_spawn(&child, "/bin/sleep", nil, nil, argv, environ) == 0 else {
      say("error=spawn failed")
      exit(1)
    }
    say("child=\(child)")
    exit(0)
  case "hold-bridge" where arguments.count == 2:
    let layout = try AgentDataLayout(dataFolder: URL(fileURLWithPath: arguments[1], isDirectory: true))
    let claim = try layout.claimBridgeSocket()
    say(claim == nil ? "claim=busy" : "claim=held")
    waitForStdinToClose()
    claim?.release()
  default:
    say("usage: journal-probe append|hold|hold-bridge …")
    exit(64)
  }
} catch {
  say("error=\(error)")
  exit(1)
}
