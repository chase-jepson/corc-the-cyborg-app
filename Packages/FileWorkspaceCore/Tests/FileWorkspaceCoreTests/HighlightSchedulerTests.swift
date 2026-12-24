import XCTest
import os

@testable import FileWorkspaceCore

/// Records every call so tests can assert debounce coalescing; `result` is what every call returns.
/// `onCall` runs inside each call, on the highlighting thread, before it returns.
final class FakeSyntaxHighlighter: SyntaxHighlighting, @unchecked Sendable {
  private let lock = NSLock()
  private var recordedCalls: [(text: String, language: String?, theme: SyntaxTheme)] = []
  var result: NSAttributedString?
  var onCall: (@Sendable (String) -> Void)?

  var calls: [(text: String, language: String?, theme: SyntaxTheme)] {
    lock.lock()
    defer { lock.unlock() }
    return recordedCalls
  }

  func highlight(_ code: String, as language: String?, theme: SyntaxTheme) -> NSAttributedString? {
    lock.lock()
    recordedCalls.append((code, language, theme))
    let onCall = onCall
    lock.unlock()
    onCall?(code)
    return result
  }
}

@MainActor
final class HighlightSchedulerTests: XCTestCase {
  private let light = EditorStyle(appearance: .light)
  private let dark = EditorStyle(appearance: .dark)

  func testDebouncesRapidCallsIntoASingleHighlightOfTheLatestText() async {
    let fake = FakeSyntaxHighlighter()
    fake.result = NSAttributedString(string: "styled")
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .milliseconds(30))

    let delivered = expectation(description: "highlight delivered")
    await scheduler.scheduleHighlight(of: "first", language: .named("swift"), style: light) { _ in }
    await scheduler.scheduleHighlight(of: "second", language: .named("swift"), style: light) { _ in }
    await scheduler.scheduleHighlight(of: "third", language: .named("swift"), style: light) { _ in
      delivered.fulfill()
    }

    await fulfillment(of: [delivered], timeout: 1)

    XCTAssertEqual(fake.calls.count, 1)
    XCTAssertEqual(fake.calls.first?.text, "third")
    XCTAssertEqual(fake.calls.first?.language, "swift")
  }

  func testNilHighlightResultFallsBackToPlainStyledText() async {
    let fake = FakeSyntaxHighlighter()
    fake.result = nil
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .milliseconds(10))

    let delivered = expectation(description: "highlight delivered")
    var received: NSAttributedString?
    await scheduler.scheduleHighlight(of: "let x = 1", language: .named("swift"), style: light) { result in
      received = result
      delivered.fulfill()
    }
    await fulfillment(of: [delivered], timeout: 1)

    XCTAssertEqual(received?.string, "let x = 1")
  }

  func testDeliversTheHighlighterResultWhenPresent() async throws {
    let fake = FakeSyntaxHighlighter()
    fake.result = NSAttributedString(string: "styled", attributes: [.foregroundColor: NSColor.red])
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .milliseconds(10))

    let delivered = expectation(description: "highlight delivered")
    var received: NSAttributedString?
    await scheduler.scheduleHighlight(of: "code", language: .named("swift"), style: light) { result in
      received = result
      delivered.fulfill()
    }
    await fulfillment(of: [delivered], timeout: 1)

    let styled = try XCTUnwrap(received)
    XCTAssertEqual(styled.string, "styled")
    XCTAssertEqual(styled.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .red)
  }

  func testADarkRequestHighlightsWithTheDarkTheme() async {
    let fake = FakeSyntaxHighlighter()
    fake.result = NSAttributedString(string: "styled")
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .zero)

    let delivered = expectation(description: "highlight delivered")
    await scheduler.scheduleHighlight(of: "code", language: .named("swift"), style: dark) { _ in
      delivered.fulfill()
    }
    await fulfillment(of: [delivered], timeout: 5)

    XCTAssertEqual(fake.calls.map(\.theme), [.dark])
  }

  func testTheFallbackForAFailedHighlightUsesTheDynamicTextColorAndEditorFont() async throws {
    let fake = FakeSyntaxHighlighter()
    fake.result = nil
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .zero)

    let delivered = expectation(description: "highlight delivered")
    var received: NSAttributedString?
    await scheduler.scheduleHighlight(of: "let x = 1", language: .named("swift"), style: dark) { result in
      received = result
      delivered.fulfill()
    }
    await fulfillment(of: [delivered], timeout: 5)

    let styled = try XCTUnwrap(received)
    XCTAssertEqual(
      styled.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, .textColor)
    XCTAssertEqual(
      styled.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
      NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
  }

  func testAHighlightedResultIsFittedToTheEditorBeforeDelivery() async throws {
    let fake = FakeSyntaxHighlighter()
    let courier = try XCTUnwrap(NSFont(name: "Courier", size: 14))
    fake.result = NSAttributedString(
      string: "let x", attributes: [.font: courier, .backgroundColor: NSColor.white])
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .zero)

    let delivered = expectation(description: "highlight delivered")
    var received: NSAttributedString?
    await scheduler.scheduleHighlight(of: "let x", language: .named("swift"), style: dark) { result in
      received = result
      delivered.fulfill()
    }
    await fulfillment(of: [delivered], timeout: 5)

    let styled = try XCTUnwrap(received)
    XCTAssertNil(styled.attribute(.backgroundColor, at: 0, effectiveRange: nil))
    XCTAssertEqual(
      styled.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
      NSFont.monospacedSystemFont(ofSize: 13, weight: .regular))
  }

  // MARK: - Plain text, budget, queue

  /// Delivers the result of one request and returns it.
  private func highlight(
    _ text: String, as language: SyntaxLanguage, with scheduler: HighlightScheduler
  ) async throws -> NSAttributedString {
    let delivered = expectation(description: "highlight delivered")
    var received: NSAttributedString?
    await scheduler.scheduleHighlight(of: text, language: language, style: light) { result in
      received = result
      delivered.fulfill()
    }
    await fulfillment(of: [delivered], timeout: 5)
    return try XCTUnwrap(received)
  }

  func testAPlainTextFileIsDeliveredPlainWithoutCallingTheHighlighter() async throws {
    let fake = FakeSyntaxHighlighter()
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .zero)

    let styled = try await highlight("the quick brown fox jumps 42", as: .plainText, with: scheduler)

    XCTAssertEqual(fake.calls.count, 0)
    XCTAssertEqual(styled, PlainTextStyler.attributedString(for: "the quick brown fox jumps 42"))
  }

  func testTextOverTheBudgetIsDeliveredPlainWithoutCallingTheHighlighter() async throws {
    let fake = FakeSyntaxHighlighter()
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .zero)
    let huge = String(repeating: "let x = 1\n", count: HighlightBudget.namedLanguage.lineBreaks + 1)

    let styled = try await highlight(huge, as: .named("swift"), with: scheduler)

    XCTAssertEqual(fake.calls.count, 0)
    XCTAssertEqual(styled.string, huge)
  }

  func testAGuessAsksTheHighlighterWithNoLanguage() async throws {
    let fake = FakeSyntaxHighlighter()
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .zero)

    _ = try await highlight("key = value", as: .autoDetect, with: scheduler)

    XCTAssertEqual(fake.calls.count, 1)
    XCTAssertNil(fake.calls.first?.language)
  }

  /// A long highlight must not hold a thread of Swift's cooperative pool.
  func testTheHighlighterRunsOnTheSchedulersSerialQueue() async throws {
    let queue = HighlightQueue()
    let fake = FakeSyntaxHighlighter()
    let onQueue = OSAllocatedUnfairLock<Bool?>(initialState: nil)
    fake.onCall = { _ in onQueue.withLock { $0 = queue.isCurrent } }
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .zero, queue: queue)

    _ = try await highlight("let x = 1", as: .named("swift"), with: scheduler)

    XCTAssertEqual(onQueue.withLock { $0 }, true)
  }

  /// "first" is computing and holds the queue; "second" waits in line behind it; "third" supersedes
  /// "second" before the queue reaches it. "second" must never run.
  func testARequestSupersededWhileWaitingInTheQueueIsSkipped() async throws {
    let enqueued = OSAllocatedUnfairLock(initialState: 0)
    let firstRunning = expectation(description: "first is computing")
    let secondQueued = expectation(description: "second is waiting in the queue")
    let queue = HighlightQueue {
      if enqueued.withLock({ $0 += 1; return $0 }) == 2 { secondQueued.fulfill() }
    }
    let gate = DispatchSemaphore(value: 0)
    let fake = FakeSyntaxHighlighter()
    fake.onCall = { text in
      guard text == "first" else { return }
      firstRunning.fulfill()
      _ = gate.wait(timeout: .now() + 30)  // a hard deadline, well past every expectation's 5 s
    }
    let scheduler = HighlightScheduler(highlighter: fake, debounceInterval: .zero, queue: queue)

    await scheduler.scheduleHighlight(of: "first", language: .named("swift"), style: light) { _ in }
    await fulfillment(of: [firstRunning], timeout: 5)
    await scheduler.scheduleHighlight(of: "second", language: .named("swift"), style: light) { _ in }
    await fulfillment(of: [secondQueued], timeout: 5)
    let thirdDelivered = expectation(description: "third delivered")
    await scheduler.scheduleHighlight(of: "third", language: .named("swift"), style: light) { _ in
      thirdDelivered.fulfill()
    }
    gate.signal()
    await fulfillment(of: [thirdDelivered], timeout: 5)

    XCTAssertEqual(fake.calls.map(\.text), ["first", "third"])
  }
}
