import Foundation
import XCTest

/// Step 6 I0 and I0b: Corc's integration scaffold. The App has no test target, so these pin the SOURCE TEXT that
/// keeps the U-lanes apart: the three packages are in `project.yml`, the seams are protocols that name no
/// Corc package, `AppModel` builds the services once (inside `wireLaneConformers`), the services are wired so no
/// lane edits another lane's file, and the quit path never blocks the main thread. Each lane's stub pins live in
/// that lane's own file (`CorcPanelStubPinTests`, `CorcAsksStubPinTests`, `CorcAnswersStubPinTests`,
/// `CorcSoundsStubPinTests`), so no pin file is edited by two lanes; this file and `CorcPinSupport.swift` are
/// fixed. A pin of text only; it proves no behavior (the App build and the headless tests do).
final class CorcScaffoldSourceTests: XCTestCase {
  private func text(_ path: String) throws -> String { try CorcPin.text(path) }
  private func code(_ path: String) throws -> String { try CorcPin.code(path) }

  // MARK: project.yml

  /// ⟲ The App links the three Corc packages, each by its own product (the avatar's is `CorcAvatarHost`).
  func testTheAppLinksTheThreeCorcPackages() throws {
    let yml = try text("App/project.yml")
    for (name, product) in [
      ("CorcAsksCore", "CorcAsksCore"), ("CorcAnswerCore", "CorcAnswerCore"), ("CorcAvatarCore", "CorcAvatarHost"),
    ] {
      XCTAssertTrue(yml.contains("  \(name):\n    path: ../Packages/\(name)\n"), "\(name) is not a package")
      XCTAssertTrue(
        yml.contains("      - package: \(name)\n        product: \(product)\n"), "\(name) is not a target dependency")
    }
  }

  // MARK: Seams

  /// ⟲ A seam is a protocol and nothing else; the shell names no Corc package and takes no new dependency.
  func testTheSeamsAreProtocolsThatNameNoCorcPackage() throws {
    let seams = try FileManager.default.contentsOfDirectory(
      atPath: CorcPin.root.appendingPathComponent("Packages/CommandOSShell/Sources/CommandOSShell").path
    ).filter { $0.hasPrefix("Corc") && $0.hasSuffix("Seams.swift") }.sorted()
    XCTAssertEqual(seams, ["CorcAnswerSeams.swift", "CorcAskSeams.swift", "CorcPanelSeams.swift"])
    for file in seams {
      let source = try code("Packages/CommandOSShell/Sources/CommandOSShell/\(file)")
      XCTAssertFalse(source.contains("class "), "\(file) holds a class (a seam is a protocol; `AnyObject` is fine)")
      XCTAssertFalse(source.contains("struct "), "\(file) holds a struct")
      XCTAssertFalse(source.contains("enum "), "\(file) holds an enum")
      XCTAssertTrue(source.contains("protocol "), "\(file) holds no protocol")
      for line in source.components(separatedBy: "\n") where line.hasPrefix("import ") {
        XCTAssertTrue(["import Foundation", "import SwiftUI"].contains(line), "\(file): \(line)")
      }
    }
    let manifest = try text("Packages/CommandOSShell/Package.swift")
    XCTAssertFalse(manifest.contains(".package("), "CommandOSShell takes a dependency")
  }

  /// ⟲ Every seam protocol is main-actor, like the other pane seams (the stubs hold views and panels).
  func testEverySeamProtocolIsMainActor() throws {
    for file in ["CorcAnswerSeams", "CorcAskSeams", "CorcPanelSeams"] {
      let source = try code("Packages/CommandOSShell/Sources/CommandOSShell/\(file).swift")
      let protocols = source.components(separatedBy: "public protocol ").count - 1
      let annotated = source.components(separatedBy: "@MainActor\npublic protocol ").count - 1
      XCTAssertGreaterThan(protocols, 0, file)
      XCTAssertEqual(protocols, annotated, "\(file): a seam protocol is not @MainActor")
    }
  }

  // MARK: AppModel

  /// The body of `wireLaneConformers`: from its `func` line to the closing brace at two-space indent.
  private func wireLaneConformersBody() throws -> String {
    let model = try code("App/Sources/AppModel.swift")
    let lines = model.components(separatedBy: "\n")
    let start = try XCTUnwrap(lines.firstIndex { $0.contains("private func wireLaneConformers(") })
    let end = try XCTUnwrap(lines[start...].firstIndex(of: "  }"), "wireLaneConformers has no closing brace")
    return lines[start...end].joined(separator: "\n")
  }

  /// ⟲ `AppModel` builds Corc's services once, INSIDE `wireLaneConformers`, and holds them. The lanes never edit it.
  func testAppModelBuildsTheServicesOnce() throws {
    let model = try code("App/Sources/AppModel.swift")
    XCTAssertEqual(model.components(separatedBy: "CorcServices(").count - 1, 1)
    XCTAssertEqual(model.components(separatedBy: "CorcDependencies(").count - 1, 1)
    XCTAssertTrue(model.contains("private(set) var corc: CorcServices?"))
    let wiring = try wireLaneConformersBody()
    XCTAssertTrue(wiring.contains("corc = CorcServices("), "the services are built outside wireLaneConformers")
    XCTAssertTrue(wiring.contains("CorcDependencies("), "the dependencies are built outside wireLaneConformers")
    XCTAssertTrue(wiring.contains("isLive: startsBackgroundServices"), "a snapshot run must not start Corc")
  }

  /// ⟲ The dependencies carry what U2 and U3 reach for, so neither edits `AppModel`: the waiting alerts, the sessions
  /// lane, the project select and open closures. `AppModel` passes each one, inside `wireLaneConformers`.
  func testTheDependenciesCarryWhatTheLanesReachFor() throws {
    let dependencies = try code("App/Sources/Corc/CorcDependencies.swift")
    for field in [
      "let waitingAlerts: WaitingAlertMonitor", "let focusPane: @MainActor (UUID, ProjectContext.ID) -> Void",
      "let selectProject: @MainActor (ProjectContext.ID) -> Void", "let openProject: @MainActor (URL) -> Void",
    ] {
      XCTAssertTrue(dependencies.contains(field), "CorcDependencies lacks: \(field)")
    }
    let wiring = try wireLaneConformersBody()
    for argument in [
      "waitingAlerts: waitingAlerts", "focusPane: { [weak sessions] in sessions?.requestFocus($0, in: $1) }",
      "self?.select($0)", "self?.open($0)",
    ] {
      XCTAssertTrue(wiring.contains(argument), "wireLaneConformers does not pass: \(argument)")
    }
  }

  /// ⟲ The services start only through `CorcServices.start()` (U1 calls it from `AppDelegate`): `AppModel`'s own
  /// init never starts the panel, the asks or a call.
  func testAppModelDoesNotStartCorc() throws {
    let model = try code("App/Sources/AppModel.swift")
    for call in ["corc?.start", "corc.start", ".panel.start", ".asks.start"] {
      XCTAssertFalse(model.contains(call), "AppModel starts Corc: \(call)")
    }
  }

  // MARK: Cues and wiring (I0b)

  /// ⟲ The panel seam has one method per director cue (plan §4.6) and the two key-focus methods (§4.7), so no lane
  /// edits the seam file.
  func testThePanelSeamHasOneMethodPerDirectorCue() throws {
    let seam = try code("Packages/CommandOSShell/Sources/CommandOSShell/CorcPanelSeams.swift")
    for method in [
      "func newAsk()", "func askAnswered()", "func paneHeld()", "func rotationFinished()",
      "func userEngaged()", "func userDisengaged()", "func helpSearching(_ isSearching: Bool)",
      "func modelWaitStarted()", "func answerAppeared(wordCount: Int)", "func cannotAnswer()",
      "func takeKeyFocus()", "func resignKeyFocus()", "func paneActivity()", "func asksWaiting(_ count: Int)",
    ] {
      XCTAssertTrue(seam.contains(method), "CorcPanelSeams.swift lacks: \(method)")
    }
  }

  /// ⟲ The panel stub has a body for every method of every panel seam (a missing one would not compile, and a
  /// lane would add it to a file it does not own).
  func testThePanelStubImplementsEverySeamMethod() throws {
    let seam = try code("Packages/CommandOSShell/Sources/CommandOSShell/CorcPanelSeams.swift")
    var panel = ""
    for path in try CorcPin.swiftFiles(under: "App/Sources/Corc/Panel") { panel += try code(path) }
    let methods = try NSRegularExpression(pattern: #"^\s+func (\w+)\("#, options: .anchorsMatchLines)
    let range = NSRange(seam.startIndex..., in: seam)
    let names = methods.matches(in: seam, range: range).compactMap { match in
      Range(match.range(at: 1), in: seam).map { String(seam[$0]) }
    }
    XCTAssertGreaterThanOrEqual(names.count, 14)
    for name in names {
      XCTAssertTrue(panel.contains("func \(name)("), "CorcPanelService lacks func \(name)")
    }
  }

  /// ⟲ The services are wired so no lane edits `CorcServices`: the asks get the panel and the sounds; the answers
  /// get the sounds, the panel and the open-asks read; the bubble gets the asks; the panel gets the bubble.
  func testTheServicesAreWiredForTheLanes() throws {
    let services = try code("App/Sources/Corc/CorcServices.swift")
    for line in [
      "CorcAsksService(dependencies: dependencies, sounds: sounds, panel: panel)",
      "CorcAnswersService(dependencies: dependencies, sounds: sounds, panel: panel, openAsks: asks)",
      "CorcBubbleService(asks: asks, questions: answers)", "panel.attach(bubble: bubble)",
    ] {
      XCTAssertTrue(services.contains(line), "CorcServices does not build: \(line)")
    }
    let reading = try code("App/Sources/Corc/CorcOpenAsksReading.swift")
    XCTAssertTrue(reading.contains("func openAskKinds() -> [CorcAskKind]"))
  }

  // MARK: Quit (I0b, SHOULD-3 of review-i0)

  /// ⟲ The quit path never blocks the main thread: `beginQuit` returns at once and calls `finish` later, through the
  /// bounded runner. No semaphore, no run-loop spin, no blocking wait in the Corc folder.
  func testTheQuitPathNeverBlocksTheMainThread() throws {
    let services = try code("App/Sources/Corc/CorcServices.swift")
    XCTAssertTrue(services.contains("func beginQuit(limit: Duration = CorcServices.quitLimit, then finish:"))
    XCTAssertTrue(services.contains("private let quit = BoundedQuit()"), "the quit runner is not shared")
    XCTAssertTrue(
      services.contains("quit.run(limit: limit, work: { [self] in await stop() }, finish: finish)"))
    let bound = try code("Packages/CommandOSShell/Sources/CommandOSShell/BoundedQuit.swift")
    XCTAssertTrue(bound.contains("Task.sleep(for: limit)"), "the quit has no time limit")
    XCTAssertFalse(
      FileManager.default.fileExists(
        atPath: CorcPin.root.appendingPathComponent("App/Sources/Corc/CorcQuitBound.swift").path),
      "the App's own quit runner is back (it has no behavior test)")
    for path in try CorcPin.swiftFiles(under: "App/Sources/Corc") {
      let source = try code(path)
      for blocking in ["DispatchSemaphore", ".wait()", ".wait(timeout", "RunLoop.current.run", "usleep(", "Thread.sleep"] {
        XCTAssertFalse(source.contains(blocking), "\(path) can block the main thread: \(blocking)")
      }
    }
  }

  /// ⟲ No Corc doc comment says that the quit blocks on `applicationWillTerminate` for about 1.5 s: the quit is
  /// `applicationShouldTerminate`, `.terminateLater`, `beginQuit`, then the reply.
  func testNoCorcDocClaimsAWillTerminateWait() throws {
    let files = try CorcPin.swiftFiles(under: "App/Sources/Corc") + [
      "Packages/CommandOSShell/Sources/CommandOSShell/CorcPanelSeams.swift",
      "Packages/CommandOSShell/Sources/CommandOSShell/CorcAskSeams.swift",
      "Packages/CommandOSShell/Sources/CommandOSShell/CorcAnswerSeams.swift",
    ]
    for path in files {
      let source = try text(path)
      XCTAssertFalse(source.contains("1.5 s"), "\(path) still states a 1.5 s quit bound")
    }
    let panelSeam = try text("Packages/CommandOSShell/Sources/CommandOSShell/CorcPanelSeams.swift")
    XCTAssertTrue(panelSeam.contains("beginQuit(then:)"), "the panel seam does not name the quit path")
  }

  /// ⟲ The sleep note is right: the wake is tied to `asksWaiting(n > 0)`, covers `newAsk()` AND `paneHeld()`, and the
  /// cue's own input follows `.animationEnded("settle")`, never the same turn (`begin` cuts a one-shot and its queue).
  func testTheSleepNoteSaysWakeThenTheCueAfterSettle() throws {
    let seam = try text("Packages/CommandOSShell/Sources/CommandOSShell/CorcPanelSeams.swift")
    for phrase in [
      "While Corc sleeps and the count is above zero, U1 sends `.wake`", "`paneHeld()`", "`newAsk()`",
      "`.animationEnded(\"settle\")`", "never in the same", "turn",
    ] {
      XCTAssertTrue(seam.contains(phrase), "the sleep note lacks: \(phrase)")
    }
    XCTAssertFalse(seam.contains("(`.wake`, then `.newAsk`;"), "the old same-turn wake note is back")
    XCTAssertFalse(seam.contains("that method wakes"), "the old note (newAsk alone wakes) is back")
  }

  /// ⟲ The ask panel inputs carry `showWorkspaceWindow()` (SHOULD-3), so a route can bring back a closed window.
  func testTheAskPanelInputsCanShowTheWorkspaceWindow() throws {
    let seam = try code("Packages/CommandOSShell/Sources/CommandOSShell/CorcPanelSeams.swift")
    XCTAssertTrue(seam.contains("func showWorkspaceWindow()"))
    XCTAssertTrue(
      seam.split(whereSeparator: { $0 == " " || $0 == "\n" }).joined(separator: " ")
        .contains("CorcAskPanelInputs = CorcActivityReceiving & CorcAskCues & CorcKeyFocusing & CorcWorkspaceWindowShowing"))
  }

  /// ⟲ `CorcServices.init` never starts anything: `start()` is the only door (U1 calls it after launch).
  func testTheServicesInitNeverStarts() throws {
    let body = try XCTUnwrap(try CorcPin.initBody(of: "App/Sources/Corc/CorcServices.swift"))
    for line in body {
      XCTAssertFalse(line.contains("start()") || line.contains(".start("), "CorcServices.init starts: \(line)")
    }
  }

  /// ⟲ The panel holds its bubble weakly (the cycle panel, bubble, asks, panel); `CorcServices` owns the bubble.
  func testThePanelHoldsItsBubbleWeakly() throws {
    XCTAssertTrue(try code("App/Sources/Corc/Panel/CorcPanelService.swift").contains("private weak var bubble"))
    XCTAssertTrue(try code("App/Sources/Corc/CorcServices.swift").contains("let bubble: CorcBubbleService"))
  }

  /// ⟲ `paneActivity` is a key press in any app window, as CT-200(b) says; the doc must not say "clicked".
  func testPaneActivityIsAKeyPress() throws {
    let seam = try text("Packages/CommandOSShell/Sources/CommandOSShell/CorcPanelSeams.swift")
    XCTAssertFalse(seam.contains("typed in, or clicked into"), "the doc says a click is activity")
    XCTAssertTrue(seam.contains("pressed a key in any pane or window"))
  }

  /// ⟲ The dependencies' doc states the snapshot truth: `playbooks` is the fixed stand-in there (not nil), and
  /// services gate on `isLive`.
  func testTheDependenciesDocStatesTheSnapshotTruth() throws {
    let source = try text("App/Sources/Corc/CorcDependencies.swift")
    XCTAssertTrue(source.contains("FakePlaybooks"))
    XCTAssertFalse(source.contains("(automation, playbooks) is nil"), "the old claim that playbooks is nil is back")
  }

  /// ⟲ project.yml says TWO resource bundles (it names two).
  func testProjectYmlNamesTwoResourceBundles() throws {
    let yml = try text("App/project.yml")
    XCTAssertTrue(yml.contains("# two resource bundles (CorcAvatarCore_CorcAvatarHost, CorcAnswerCore_CorcAnswerCore)"))
    XCTAssertFalse(yml.contains("three resource bundles"))
  }
}
