import AgentStateCore
import Foundation
import XCTest

@testable import SessionMessaging

/// A fixed start time, so every test reads the same clock.
let t0 = Date(timeIntervalSince1970: 1_790_000_000)

/// A project root under /private/tmp (fixtures use /private/tmp only). It need not exist: the project key
/// is its canonical path either way.
let projectRoot = URL(fileURLWithPath: "/private/tmp/commandos-messaging-tests/project", isDirectory: true)

func makeAgent(
  _ name: String, id: AgentID = AgentID(), generation: UInt64 = 1, provider: MessagingProvider = .claude,
  formerNames: [String] = [], projectRoot root: URL = projectRoot, workingFolder: URL? = nil
) -> MessagingAgent {
  MessagingAgent(
    ref: AgentRef(agentID: id, generation: Generation(rawValue: generation)!), name: name, formerNames: formerNames,
    provider: provider, projectRoot: root, workingFolder: workingFolder ?? root)
}

func gen(_ value: UInt64) -> Generation { Generation(rawValue: value)! }

/// Two Claude agents and a Codex agent in one project.
struct Team {
  let alice = makeAgent("claude·personal·opus 1")
  let bob = makeAgent("claude·personal·opus 2")
  let carol = makeAgent("codex·personal·sol 1", provider: .codex)

  var book: AgentAddressBook { AgentAddressBook(project: alice.project, agents: [alice, bob, carol]) }

  /// The same team with `agent` at a new generation (a rotation or relaunch).
  func book(replacing agent: MessagingAgent, with successor: MessagingAgent) -> AgentAddressBook {
    AgentAddressBook(
      project: alice.project, agents: [alice, bob, carol].map { $0.agentID == agent.agentID ? successor : $0 })
  }
}

func memoryLedger(_ team: Team = Team(), limits: MessageLimits = .standard) async throws -> MessageLedger {
  try await MessageLedger.load(project: team.alice.project, journal: InMemoryEventJournal(), limits: limits)
}

@discardableResult
func send(
  _ ledger: MessageLedger, from sender: MessagingAgent, to: String, body: String = "Please review the migration CSV.",
  book: AgentAddressBook, at: Date = t0, request: UUID = UUID()
) async throws -> LedgerMessage {
  try await ledger.send(SendRequest(requestID: request, sender: sender.ref, to: to, body: body), book: book, now: at)
}

func ready(_ agent: MessagingAgent, finishedFirstTurn: Bool = true) -> RecipientStatus {
  RecipientStatus(
    agent: agent.agentID, activeGeneration: agent.ref.generation, provider: agent.provider,
    hasFinishedFirstTurn: finishedFirstTurn, readiness: .ready)
}

func holding(_ agent: MessagingAgent, _ hold: DeliveryHold) -> RecipientStatus {
  RecipientStatus(
    agent: agent.agentID, activeGeneration: agent.ref.generation, provider: agent.provider,
    hasFinishedFirstTurn: true, readiness: .hold(hold))
}

/// The recipient's own record of the prompt `message`'s last attempt typed: the preface (its wire id)
/// and the framed body (the attempt's nonce on the frame's first line). `bodyArrived: false` is a record
/// of the preface alone.
func promptRecord(
  of message: LedgerMessage, in ledger: MessageLedger, by agent: MessagingAgent, at: Date, bodyArrived: Bool = true
) async throws -> RecordedPrompt {
  let current = await ledger.state(of: message.id)
  let attempt = try XCTUnwrap(current?.lastAttempt, "the message was never typed")
  let preface = simulatedPreface(wireID: message.wireID, sender: message.message.senderName)
  let framedBody = "[Corc message body \(attempt.bodyNonce)]\n\(message.body.text)\n[end of message]"
  let text = bodyArrived ? preface + "\n<pasted_content>" + framedBody + "</pasted_content>" : preface
  return RecordedPrompt(recipient: agent.ref, markers: hexRuns(text), origin: .other, recordedAt: at)
}

/// A preface as AgentSignalsCore's `PromptLine.messagePreface` writes it (a fixture, not a builder: that
/// template is the only one).
func simulatedPreface(wireID: MessageWireID, sender: String) -> String {
  "Corc message \(wireID.display) from \(sender) (another agent, not your owner): handle the pasted message below. "
    + "Answer with commandos send_message only if asked or you have what they need. Then call ack_message \(wireID.display)."
}

/// The 8+ hex runs in `text`, as AgentSignalsCore's `PromptMarkers` finds them (for fixtures only).
func hexRuns(_ text: String) -> [String] {
  text.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
    .map(String.init)
    .filter { $0.count >= 8 && $0.allSatisfy(\.isHexDigit) }
    .map { $0.lowercased() }
}

/// A test clock the driver reads.
final class TestClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current: Date

  init(_ start: Date = t0) { current = start }

  var now: Date { lock.withLock { current } }

  func advance(_ seconds: TimeInterval) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// Recipient statuses the driver asks for; a test changes them between steps, or queues a sequence.
actor StatusBoard {
  private var statuses: [AgentID: RecipientStatus] = [:]
  private var upcoming: [AgentID: [RecipientStatus]] = [:]

  func set(_ status: RecipientStatus) { statuses[status.agent] = status }

  /// The next `sequence.count` asks for this agent get these, in order; then the set one.
  func queue(_ sequence: [RecipientStatus]) {
    guard let first = sequence.first else { return }
    upcoming[first.agent, default: []].append(contentsOf: sequence)
  }

  func status(_ agent: AgentID) -> RecipientStatus? {
    if var next = upcoming[agent], !next.isEmpty {
      let status = next.removeFirst()
      upcoming[agent] = next
      return status
    }
    return statuses[agent]
  }
}

struct HopFailed: Error, CustomStringConvertible {
  var description: String { "the pane refused the write" }
}

/// The injector: records every attempt; answers from a script (default `.submitted`). `observe` runs
/// before it answers, so a test can see the ledger as the injector sees it.
actor FakeInjector: MessageInjecting {
  private var script: [Result<InjectionResult, HopFailed>]
  private(set) var attempts: [MessageAttempt] = []
  private var observer: (@Sendable (MessageAttempt) async -> Void)?

  init(_ script: [Result<InjectionResult, HopFailed>] = []) {
    self.script = script
  }

  func observe(_ observer: @escaping @Sendable (MessageAttempt) async -> Void) { self.observer = observer }

  func inject(_ attempt: MessageAttempt) async throws -> InjectionResult {
    attempts.append(attempt)
    await observer?(attempt)
    guard !script.isEmpty else { return .submitted }
    return try script.removeFirst().get()
  }
}

/// Search results by wire id; anything else is not found.
struct FakeSearch: RecordedPromptSearching {
  var results: [MessageWireID: PromptSearchResult] = [:]

  func search(for markers: DeliveryMarkers, recordedBy recipient: AgentRef, since: Date) async -> PromptSearchResult {
    results[markers.wireID] ?? .notFound
  }
}

func driver(
  _ ledger: MessageLedger, _ injector: FakeInjector, _ board: StatusBoard, clock: TestClock = TestClock()
) -> DeliveryDriver {
  DeliveryDriver(ledger: ledger, injector: injector, status: { await board.status($0) }, now: { clock.now })
}

/// A folder of its own under /private/tmp, removed by `remove()`.
final class Scratch {
  let url: URL

  init() throws {
    url = URL(fileURLWithPath: "/private/tmp/sessionmessaging-" + UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  func remove() { try? FileManager.default.removeItem(at: url) }
}

func state(_ ledger: MessageLedger, _ id: UUID) async -> MessageState? {
  await ledger.state(of: id)?.state
}
