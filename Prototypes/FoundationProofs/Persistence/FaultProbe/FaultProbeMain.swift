import Foundation
import PersistencePrototype

/// A tiny unsigned tool the recovery tests spawn to exercise crash-atomicity. It opens the encrypted
/// journal and performs one append; the journal's compiled-in fault hook self-terminates at the
/// named fault point (armed via `COMMANDOS_PERSISTENCE_FAULT`), so the parent can reopen the journal
/// and assert the transaction is either fully present or fully absent — never split.
///
/// All inputs arrive by environment so the parent can spawn it through `RedactedProcessRunner`, which
/// records only environment NAMES (never values) — the database key never reaches a retained
/// artifact. The probe prints nothing sensitive; on a normal (unarmed) run it prints only the range.
@main
struct FaultProbeMain {
  static func main() async {
    let environment = ProcessInfo.processInfo.environment

    // Test-only: hang forever so the parent's timeout watchdog can be proven to force-kill a stuck
    // probe. Never set in a real fault run.
    if environment["COMMANDOS_PERSISTENCE_HANG"] == "1" {
      while true { _ = sleep(3_600) }
    }

    guard
      let databasePath = environment["COMMANDOS_PERSISTENCE_DB"],
      let keyHex = environment["COMMANDOS_PERSISTENCE_KEY_HEX"],
      let key = Data(hexString: keyHex),
      let streamText = environment["COMMANDOS_PERSISTENCE_STREAM"],
      let streamID = UUID(uuidString: streamText),
      let commandText = environment["COMMANDOS_PERSISTENCE_COMMAND"],
      let commandID = UUID(uuidString: commandText),
      let revisionText = environment["COMMANDOS_PERSISTENCE_REVISION"],
      let expectedRevision = UInt64(revisionText),
      let payloadText = environment["COMMANDOS_PERSISTENCE_PAYLOAD"]
    else {
      FileHandle.standardError.write(Data("probe: missing or malformed environment\n".utf8))
      exit(64)
    }

    do {
      let journal = try EncryptedJournal(
        databaseURL: URL(fileURLWithPath: databasePath), keyProvider: .fixed(key))
      let range = try await journal.append(
        streamID: streamID,
        expectedRevision: expectedRevision,
        commandID: commandID,
        events: [Data(payloadText.utf8)])
      // Reached only when no fault was armed (or the armed point was never hit). The range is not
      // sensitive.
      print("appended \(range.lowerBound)-\(range.upperBound)")
    } catch {
      FileHandle.standardError.write(Data("probe: append failed: \(error)\n".utf8))
      exit(70)
    }
  }
}

extension Data {
  /// Parse a lowercase/uppercase hex string into bytes, or nil if malformed.
  fileprivate init?(hexString: String) {
    let characters = Array(hexString)
    guard characters.count.isMultiple(of: 2) else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(characters.count / 2)
    var index = 0
    while index < characters.count {
      guard
        let high = characters[index].hexDigitValue,
        let low = characters[index + 1].hexDigitValue
      else { return nil }
      bytes.append(UInt8(high << 4 | low))
      index += 2
    }
    self = Data(bytes)
  }
}
