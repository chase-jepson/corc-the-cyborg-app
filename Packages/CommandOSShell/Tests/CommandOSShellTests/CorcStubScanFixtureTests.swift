import XCTest

/// Fixed pin tests for the stub allow-list itself (step 6 I0b fix round 1, SHOULD-4): every hole the review found
/// is a fixture file in `/private/tmp` that must FAIL `StubScan`, and the real stubs and a clean fixture must pass.
/// No U-lane edits this file.
final class CorcStubScanFixtureTests: XCTestCase {
  private let clean = """
    // I0 STUB: fixture
    import SwiftUI

    @MainActor
    final class FixtureStub: SomeSeam {
      private let dependencies: CorcDependencies
      private weak var bubble: (any CorcBubbleProviding)?
      private var book = CorcAskBook()
      private var count = 0

      init(dependencies: CorcDependencies, name: String) {
        self.dependencies = dependencies
        label = "x // not a comment"
        policy = CorcCuePolicy(player: CorcSilentSoundPlayer())
      }

      func attach(bubble: any CorcBubbleProviding) {
        self.bubble = bubble
      }

      func start() {}

      func kinds() -> [CorcAskKind] { [] }

      func view() -> AnyView {
        AnyView(EmptyView())
      }

      var isOn: Bool { settings.flag }
    }

    struct FixtureView: View {
      var body: some View {
        Text("hi")
          .padding()
      }
    }
    """

  /// One fixture per hole: the text replaces the marked part of the clean stub.
  private var holes: [(name: String, source: String)] {
    func inInit(_ line: String) -> String {
      clean.replacingOccurrences(of: "    label = \"x // not a comment\"", with: "    \(line)")
    }
    func inStart(_ line: String) -> String {
      clean.replacingOccurrences(of: "  func start() {}", with: "  func start() { \(line) }")
    }
    return [
      ("an event monitor built in init", inInit("self.watch = WindowInputWatch(onPress: {})")),
      ("a constructor call as a stored-property default", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  private var watch = WindowInputWatch(onPress: {})")),
      ("an assignment then a call", inInit("self.d = dependencies; launch()")),
      ("a call on its own line in init", inInit("launch()")),
      ("a one-line init that launches", clean.replacingOccurrences(
        of: "  init(dependencies: CorcDependencies, name: String) {",
        with: "  init(dependencies: CorcDependencies, name: String) { launch() }\n  init(x: Int) {")),
      ("a second convenience init", clean + "\nextension FixtureStub {\n  convenience init() {\n    self.init(dependencies: d, name: \"\")\n    launch()\n  }\n}\n"),
      ("attach with a body", clean.replacingOccurrences(of: "    self.bubble = bubble", with: "    self.bubble = bubble\n    refresh()")),
      ("a didSet on bubble", clean.replacingOccurrences(
        of: "  private weak var bubble: (any CorcBubbleProviding)?",
        with: "  private weak var bubble: (any CorcBubbleProviding)? { didSet { refresh() } }")),
      ("RunLoop.main.perform", inStart("RunLoop.main.perform { }")),
      ("OperationQueue.main.addOperation", inStart("OperationQueue.main.addOperation { }")),
      ("perform with afterDelay", inStart("perform(#selector(x), with: nil, afterDelay: 1)")),
      ("withTaskGroup", inStart("withTaskGroup(of: Int.self) { _ in }")),
      ("withObservationTracking", inStart("withObservationTracking({ }, onChange: { })")),
      ("a Combine sink", inStart("publisher.sink { _ in }")),
      ("onChange(of:)", inStart("view.onChange(of: x) { }")),
      ("DispatchGroup notify", inStart("DispatchGroup().notify(queue: q) { }")),
      ("CFRunLoopPerformBlock", inStart("CFRunLoopPerformBlock(l, m) { }")),
      ("the queue player", inStart("_ = " + "AV" + "QueuePlayer()")),
      ("the system beep", inStart("NS" + "Beep()")),
      ("a nested settings write", inStart("settings.automation.messagesEnabled = false")),
      ("a settings toggle", inStart("settings.showsCorc.toggle()")),
      ("a settings commit", inStart("settings.commit(draft)")),
      ("the shared store", inStart("SettingsStore.shared.showsCorc = true")),
      ("a defaults write", inStart("AppDefaults.store.set(1, forKey: \"k\")")),
      ("a helper call as a stored-property default", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  private var helper = Helper.make()")),
      ("a semicolon after a body", clean.replacingOccurrences(of: "  func start() {}", with: "  func start() {};")),
      ("a call in an otherwise empty-looking function", inStart("helper.run()")),
      // LOW-A of review-i0b's delta: forms that passed both pins.
      ("N1 a default argument that calls", clean.replacingOccurrences(
        of: "init(dependencies: CorcDependencies, name: String)",
        with: "init(dependencies: CorcDependencies, name: String, started: Bool = Launcher.go())")),
      ("N2 interpolation in an init assignment", inInit(#"label = "\(Launcher.go())""#)),
      ("N3 interpolation in a stored default", clean.replacingOccurrences(
        of: "  private var count = 0", with: #"  private var count = "\(Launcher.go())""#)),
      ("N4 private(set) var with a call", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  private(set) var count = Launcher.go()")),
      ("N5 weak var with a call", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  private weak var h: H? = H.make()")),
      ("N14 unowned let with a call", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  private unowned let h: H = H.make()")),
      ("N6 nonisolated(unsafe) var with a call", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  nonisolated(unsafe) var h = H.make()")),
      ("N7 package init with a call", clean.replacingOccurrences(
        of: "  func start() {}", with: "  package init(d: Int) {\n    Launcher.go()\n  }\n\n  func start() {}")),
      ("N13 package let with a call", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  package let h = H.make()")),
      ("N8 a computed setter the init triggers", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  private var v: Int { get { 0 } set { Launcher.go() } }")),
      ("N10 a tuple pattern with calls", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  private let (a, b) = (Launcher.go(), 1)")),
      ("N11 an attribute on a stored property", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  @Starter private var x = 0")),
      ("N11b an attribute on its own line", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  @Starter\n  private var x = 0")),
      ("N12 a computed getter with a body", clean.replacingOccurrences(
        of: "  private var count = 0", with: "  var v: Int { Launcher.go() }")),
      ("N16 .onAppear in a View body", clean.replacingOccurrences(
        of: "      .padding()", with: "      .onAppear { Launcher.go() }")),
      ("N17 .task in a View body", clean.replacingOccurrences(
        of: "      .padding()", with: "      .task { await Launcher.go() }")),
      ("N17b .onReceive in a View body", clean.replacingOccurrences(
        of: "      .padding()", with: "      .onReceive(publisher) { _ in }")),
      ("N17c .onDisappear in a View body", clean.replacingOccurrences(
        of: "      .padding()", with: "      .onDisappear { }")),
      ("a token after a string holding //", inStart("let s = \"http://x\"; NSApp.activate()")),
      ("a token on the line after a // string", inStart("_ = \"//\" + String(describing: NSApp)")),
    ]
  }

  private func violations(of source: String, named name: String) throws -> [StubScan.Violation] {
    let directory = "/private/tmp/corc-stub-scan-fixtures-\(UUID().uuidString)"
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(atPath: directory) }
    let path = "\(directory)/Fixture.swift"
    try source.write(toFile: path, atomically: true, encoding: .utf8)
    return StubScan.violations(in: try String(contentsOfFile: path, encoding: .utf8))
  }

  /// ⟲ The clean fixture passes: the allow-list is not a blanket refusal.
  func testTheCleanFixturePasses() throws {
    XCTAssertEqual(try violations(of: clean, named: "clean").map(\.message), [])
  }

  /// ⟲ Each hole from review-i0b fails the allow-list.
  func testEveryHoleFails() throws {
    for hole in holes {
      XCTAssertFalse(try violations(of: hole.source, named: hole.name).isEmpty, "the pin lets through: \(hole.name)")
    }
  }

  /// ⟲ Only the marked stubs are scanned: a file without the marker has no violations (a filled lane file is free).
  func testAFilledFileIsNotScanned() {
    XCTAssertEqual(StubScan.violations(in: "final class X { init() { launch() } }").count, 0)
  }

  /// ⟲ The comment strip keeps a `//` inside a string literal, and drops a real comment.
  func testTheCommentStripRespectsStrings() {
    let source = "let a = \"http://x\" // NSApp\nlet b = NSApp"
    let stripped = StubScan.strip(source, blankStrings: false)
    XCTAssertTrue(stripped.contains("http://x"))
    XCTAssertFalse(stripped.contains("// NSApp"))
    XCTAssertTrue(stripped.contains("let b = NSApp"))
  }
}
