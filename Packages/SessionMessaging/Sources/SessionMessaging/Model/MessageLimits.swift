import Foundation

/// The bounds on messages between agents (plan §5, A13, PF15). One value, so a test can name the rule it
/// pins; the App uses `standard`.
public struct MessageLimits: Sendable, Equatable {
  /// The most UTF-8 bytes one message body may hold. Every body sits in the ledger file and in memory
  /// for the ledger's life (the journal keeps every payload and has no compaction yet), so this bound is
  /// also the ledger's growth per message.
  public let maximumBodyBytes: Int
  /// Sends one agent may make in `sendWindow` (PF15).
  public let sendsPerWindow: Int
  public let sendWindow: TimeInterval
  /// Messages that may wait (queued or being typed) for one recipient.
  public let waitingPerRecipient: Int
  /// How long a message may wait before it expires.
  public let expiry: TimeInterval
  /// The longest reply chain: a send made during a turn a message started gets that message's hop + 1,
  /// and a send past this hop is refused (A13).
  public let maximumHop: Int
  /// Message-started turns in a row, with no owner prompt between, after which deliveries to that pane
  /// hold until the owner prompts it or clicks Keep Delivering (A13).
  public let messageTurnsInARow: Int
  /// Messages one `read_messages` page holds unless the caller asks for fewer.
  public let readPage: Int
  /// The most one page may hold: 50 bodies of 16 KB, at most 32 KB each once JSON-escaped, stay under the
  /// bridge's 2 MB response line.
  public let maximumReadPage: Int

  public static let standard = MessageLimits(
    maximumBodyBytes: 16 * 1024,
    sendsPerWindow: 30,
    sendWindow: 60 * 60,
    waitingPerRecipient: 10,
    expiry: 24 * 60 * 60,
    maximumHop: 6,
    messageTurnsInARow: 10,
    readPage: 20,
    maximumReadPage: 50)

  public init(
    maximumBodyBytes: Int, sendsPerWindow: Int, sendWindow: TimeInterval, waitingPerRecipient: Int,
    expiry: TimeInterval, maximumHop: Int, messageTurnsInARow: Int, readPage: Int, maximumReadPage: Int
  ) {
    self.maximumBodyBytes = maximumBodyBytes
    self.sendsPerWindow = sendsPerWindow
    self.sendWindow = sendWindow
    self.waitingPerRecipient = waitingPerRecipient
    self.expiry = expiry
    self.maximumHop = maximumHop
    self.messageTurnsInARow = messageTurnsInARow
    self.readPage = readPage
    self.maximumReadPage = maximumReadPage
  }
}
