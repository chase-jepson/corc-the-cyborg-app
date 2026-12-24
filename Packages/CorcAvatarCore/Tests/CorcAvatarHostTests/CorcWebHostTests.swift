import AppKit
import WebKit
import XCTest

@testable import CorcAvatarHost

/// The web host in a real WKWebView. The view sits in a borderless window far outside every display: laid out,
/// never shown. WebKit does not run requestAnimationFrame there (the first test measures it), so the tests drive
/// frames with a manual pump injected before the page's own scripts, and drive poses with `seek`.
@MainActor
class CorcWebHostTestCase: XCTestCase {
  struct WaitTimeout: Error, CustomStringConvertible {
    let description: String
  }

  /// Replaces requestAnimationFrame with a queue that `__pump(ms)` runs in 16 ms steps.
  static let framePump = """
    (() => {
      let queue = []; let time = 1000; let nextId = 1;
      window.requestAnimationFrame = callback => { const id = nextId++; queue.push([id, callback]); return id; };
      window.cancelAnimationFrame = id => { queue = queue.filter(entry => entry[0] !== id); };
      window.__pump = (ms, step = 16) => {
        for (let t = 0; t < ms; t += step) { time += step; const run = queue; queue = []; run.forEach(entry => entry[1](time)); }
        return queue.length;
      };
      window.__pending = () => queue.length;
    })();
    """

  var window: NSWindow?
  var events: [CorcHostEvent] = []
  /// Runs after each event is recorded, as a U1 handler would.
  var onHostEvent: ((CorcHostEvent) -> Void)?

  override func setUp() async throws {
    _ = NSApplication.shared
    events = []
    onHostEvent = nil
  }

  override func tearDown() async throws {
    window?.orderOut(nil)
    window = nil
  }

  func makeHost(assets: CorcHostAssets = .load(), size: CGSize = CGSize(width: 556, height: 400), pump: Bool = true) async throws -> CorcWebHost {
    let host = CorcWebHost(assets: assets, frame: CGRect(origin: .zero, size: size), testScripts: pump ? [Self.framePump] : []) { [unowned self] event in
      self.events.append(event)
      self.onHostEvent?(event)
    }
    let offscreen = NSWindow(contentRect: CGRect(origin: CGPoint(x: -30_000, y: -30_000), size: size), styleMask: .borderless, backing: .buffered, defer: false)
    offscreen.contentView = host.webView
    offscreen.isReleasedWhenClosed = false
    window = offscreen
    host.load()
    return host
  }

  func waitUntil(_ what: String, timeout: TimeInterval = 20, _ condition: @escaping () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
      if Date() > deadline { throw WaitTimeout(description: "timed out waiting for \(what)") }
      try await Task.sleep(nanoseconds: 50_000_000)
    }
  }

  func readyHost(pump: Bool = true, size: CGSize = CGSize(width: 556, height: 400)) async throws -> CorcWebHost {
    let host = try await makeHost(size: size, pump: pump)
    try await waitUntil("the page reports ready") { self.events.contains { if case .ready = $0 { true } else { false } } }
    return host
  }

  func string(_ host: CorcWebHost, _ script: String) async throws -> String {
    let value = try await host.evaluateForResult(script)
    return value.map { "\($0)" } ?? "nil"
  }

  func expectJS(_ host: CorcWebHost, _ script: String, _ expected: Any, _ message: String = "", file: StaticString = #filePath, line: UInt = #line) async throws {
    let actual = try await string(host, script)
    XCTAssertEqual(actual, "\(expected)", message.isEmpty ? script : message, file: file, line: line)
  }

  func number(_ host: CorcWebHost, _ script: String) async throws -> Double {
    let text = try await string(host, script)
    return try XCTUnwrap(Double(text), script)
  }

  /// Takes the current window off screen and forgets its events, before a test makes a second host.
  func closeWindow() {
    window?.orderOut(nil)
    window = nil
    events = []
  }

  /// A host whose hash check failed, so its entry page is the still image; returns once the image is decoded.
  func stillHost(size: CGSize = CGSize(width: 556, height: 400)) async throws -> CorcWebHost {
    let copy = try CorcHostAssetsTests.copyOfTheFolders()
    defer { try? FileManager.default.removeItem(at: copy.root) }
    let url = copy.runtime.appendingPathComponent("corc-controller.js")
    var data = try Data(contentsOf: url)
    data[10] ^= 0x01
    try data.write(to: url)
    let host = try await makeHost(assets: CorcHostAssets.load(runtimeFolder: copy.runtime, hostFolder: copy.host), size: size, pump: false)
    try await waitForStillImage(host)
    return host
  }

  /// Waits until the inert SVG-as-image on the still page has painted.
  func waitForStillImage(_ host: CorcWebHost) async throws {
    try await waitUntil("the still page", timeout: 10) {
      host.webView.url?.lastPathComponent == CorcHostAssets.stillPage && !host.webView.isLoading
    }
    var drawn = false
    for _ in 0..<40 where !drawn {
      if let pixels = try? await CorcPixels.snapshot(host.webView) {
        drawn = pixels.opaqueCount() > pixels.width * pixels.height / 6
      }
      if !drawn { try await Task.sleep(nanoseconds: 100_000_000) }
    }
    XCTAssertTrue(drawn, "the neutral SVG must show as an image")
  }

  /// The test's own WebContent process, checked by name, so nothing else is ever signalled.
  func ownWebContentProcess(_ host: CorcWebHost) throws -> Int32 {
    let pid = try XCTUnwrap(host.debugWebContentProcessIdentifier)
    guard Self.isWebContent(pid) else {
      throw WaitTimeout(description: "pid \(pid) (\(Self.processName(pid))) is not this test's WebContent process")
    }
    return pid
  }

  /// Kills `pid` only while it still is a WebContent process (a pid can be reused).
  func killOwnWebContent(_ pid: Int32) {
    guard Self.isWebContent(pid) else { return }
    kill(pid, SIGKILL)
  }

  private static func isWebContent(_ pid: Int32) -> Bool {
    pid > 1 && pid != getpid() && processName(pid).contains("WebContent")
  }

  private static func processName(_ pid: Int32) -> String {
    var buffer = [CChar](repeating: 0, count: 256)
    guard proc_name(pid, &buffer, UInt32(buffer.count)) > 0 else { return "" }
    return buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
  }
}

/// When a background task finished, for tests that bound a wait.
@MainActor
final class Finish {
  var at: Date?
}

final class CorcWebHostTests: CorcWebHostTestCase {
  private var manifestNames: [String] { (try? CorcRuntime.manifest().animations.map(\.name)) ?? [] }

  func testLoadsThroughTheSchemeHandlerWithOneInlineSVGAndTheManifestsEighteenNames() async throws {
    let host = try await readyHost()
    XCTAssertEqual(host.assets.status, .verified)
    try await expectJS(host, "document.querySelectorAll('svg').length", 1)
    try await expectJS(host, "document.querySelectorAll('#corc > svg').length", 1)
    try await expectJS(host, "location.href", "corc://app/corc-host.html")
    guard case .ready(let animations)? = events.first(where: { if case .ready = $0 { true } else { false } }) else { return XCTFail("no ready event") }
    XCTAssertEqual(Set(animations.map(\.name)), Set(manifestNames))
    XCTAssertEqual(animations.count, 18)
    XCTAssertTrue(animations.allSatisfy(\.enabled))
    XCTAssertFalse(events.contains { if case .scriptError = $0 { true } else { false } }, "\(events)")
  }

  func testTheHostSetsItsOwnAccessibleLabelAndDropsTheDesignsInternalTitle() async throws {
    let host = try await readyHost()
    try await expectJS(host, "document.querySelector('svg').getAttribute('aria-label')", "Corc")
    try await expectJS(host, "String(document.querySelector('svg').hasAttribute('aria-labelledby'))", "false")
    try await expectJS(host, "document.querySelectorAll('svg > title, svg > desc').length", 0)
  }

  func testTheFramingIsOurViewBoxAndNothingElseOfTheRigChanged() async throws {
    let host = try await readyHost()
    try await expectJS(host, "document.querySelector('svg').getAttribute('viewBox')", "-176 0 1664 1199")
    let svg = try String(contentsOf: CorcRuntime.runtimeFolder().appendingPathComponent("corc-vector.svg"), encoding: .utf8)
    let idsInTheFile = svg.components(separatedBy: " id=\"").count - 1
    XCTAssertGreaterThanOrEqual(idsInTheFile, 722)
    try await expectJS(host, "document.querySelectorAll('svg *[id]:not(#corc-edge)').length", idsInTheFile - 2, "every id of the design stays, less the title and desc ids we removed")
    try await expectJS(host, "document.querySelectorAll('svg filter#corc-edge').length", 1)
  }

  func testNativeRequestAnimationFrameOffScreenIsMeasuredAndReported() async throws {
    let host = try await readyHost(pump: false)
    try await host.evaluateForResult("CorcBridge.play('idle')")
    try await Task.sleep(nanoseconds: 700_000_000)
    let position = try await number(host, "CorcBridge.state().position")
    // Not an assertion on WebKit's choice: the answer decides how these tests drive frames. See the lane report.
    print("CORC-MEASURE native requestAnimationFrame off screen: position after 700 ms = \(position) ms (\(position > 0 ? "frames advance" : "frames do NOT advance; tests use the pump and seek"))")
  }

  // MARK: - Every name plays and its frames advance

  func testEveryNamePlaysWithoutAJavaScriptErrorAndItsFramesAdvanceAndChangeThePicture() async throws {
    let host = try await readyHost()
    try await host.evaluateForResult("window.__neutral = new XMLSerializer().serializeToString(document.querySelector('svg')); 0")
    for name in manifestNames {
      try await expectJS(host, "CorcBridge.play(\(quoted(name)))", "1", name)
      try await expectJS(host, "CorcBridge.state().activeName", name)
      var changed = false
      var advanced = false
      for _ in 0..<12 {
        _ = try await host.evaluateForResult("__pump(100)")
        if try await number(host, "CorcBridge.state().position") > 0 { advanced = true }
        if try await string(host, "new XMLSerializer().serializeToString(document.querySelector('svg')) !== window.__neutral") == "1" { changed = true }
        if changed { break }
      }
      XCTAssertTrue(advanced, "\(name): state.position did not grow")
      XCTAssertTrue(changed, "\(name): the picture never left the neutral pose")
      _ = try await host.evaluateForResult("CorcBridge.stop()")
      try await expectJS(host, "new XMLSerializer().serializeToString(document.querySelector('svg')) === window.__neutral", "1", "\(name): stop must restore the exact neutral pose")
    }
    XCTAssertFalse(events.contains { if case .scriptError = $0 { true } else { false } }, "\(events)")
  }

  func testAnUnknownNameShowsTheStillPoseAndPostsAFallbackWithoutThrowing() async throws {
    let host = try await readyHost()
    try await expectJS(host, "CorcBridge.play('no-such-animation')", "0")
    try await expectJS(host, "CorcBridge.play('../../x')", "0")
    try await expectJS(host, "CorcBridge.state().activeName", "<null>")
    try await waitUntil("the fallback event") { self.events.contains(.fallback("no-such-animation")) }
    XCTAssertFalse(events.contains { if case .scriptError = $0 { true } else { false } })
  }

  func testTheHostRefusesBadNamesBeforeTheyReachThePage() async throws {
    let host = try await readyHost()
    host.apply([.play("wave\"); alert(1); (\"")])
    try await Task.sleep(nanoseconds: 300_000_000)
    try await expectJS(host, "CorcBridge.state().activeName", "<null>")
    XCTAssertFalse(CorcWebHost.isAllowedName("a b"))
    XCTAssertTrue(CorcWebHost.isAllowedName("arm-stretch"))
  }

  func testApplyRunsTheDirectorsCommands() async throws {
    let host = try await readyHost()
    host.apply([.play("thinking")])
    try await waitUntil("thinking") { self.events.contains(.state(activeName: "thinking", paused: false)) }
    host.apply([.pause])
    try await waitUntil("paused") { self.events.contains(.state(activeName: "thinking", paused: true)) }
    host.apply([.resume])
    try await waitUntil("resumed") { self.events.filter { $0 == .state(activeName: "thinking", paused: false) }.count == 2 }
    host.apply([.stop])
    try await waitUntil("stopped") { self.events.contains(.state(activeName: nil, paused: false)) }
  }

  // MARK: - Framing

  private func neutralReference() throws -> CorcPixels {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures/neutral-400", withExtension: "png"))
    let image = try XCTUnwrap(NSImage(contentsOf: url))
    return try CorcPixels(image: image, width: 556, height: 400)
  }

  private func hostEdgeReference() throws -> CorcPixels {
    let image = try XCTUnwrap(CorcHostAssets.nativeFallbackPNG().flatMap(NSImage.init(data:)))
    return try CorcPixels(image: image, width: 556, height: 400)
  }

  private func unfilteredAssets() throws -> CorcHostAssets {
    let assets = CorcHostAssets.load()
    let css = try XCTUnwrap(assets.files["corc-host.css"])
    var files = assets.files
    files["corc-host.css"] = Data(String(decoding: css, as: UTF8.self)
      .replacingOccurrences(of: "filter: url(#corc-edge);", with: "filter: none;")
      .replacingOccurrences(of: "transform: translateY(1px);", with: "").utf8)
    return CorcHostAssets(status: assets.status, files: files, manifest: assets.manifest)
  }

  private func meanDifference(_ a: CorcPixels, _ b: CorcPixels) -> Double {
    let x = a.onWhite(), y = b.onWhite()
    return zip(x, y).reduce(0.0) { $0 + abs($1.0 - $1.1) } / Double(x.count)
  }

  func testTheNeutralFrameMatchesTheApprovedArtAndHostEdgeReference() async throws {
    let host = try await readyHost()
    _ = try await host.evaluateForResult("0")
    let actual = try await CorcPixels.snapshot(host.webView)
    let design = try neutralReference()
    let edge = try hostEdgeReference()
    let designDifference = meanDifference(actual, design)
    let edgeDifference = meanDifference(actual, edge)
    print("CORC-MEASURE neutral frame, WKWebView vs design Chrome: \(designDifference); vs host edge reference: \(edgeDifference) of 255")
    XCTAssertLessThan(designDifference, 2.5, "the host's intentional rim changes the old design reference edge")
    XCTAssertLessThan(edgeDifference, 1.5, "the host picture must match the native emergency render")
    // A control: a different pose must be well outside the tolerance, or the tolerance proves nothing.
    _ = try await host.evaluateForResult("CorcBridge.play('wave'); CorcBridge.seek(900); 0")
    let waving = try await CorcPixels.snapshot(host.webView)
    XCTAssertGreaterThan(meanDifference(waving, edge), 3 * edgeDifference + 1.5)
  }

  func testOriginalNeutralDesignReferenceIsIndependentOfTheEdgeTreatment() async throws {
    let host = try await makeHost(assets: unfilteredAssets())
    try await waitUntil("the unfiltered host reports ready") {
      self.events.contains { if case .ready = $0 { true } else { false } }
    }
    let difference = meanDifference(try await CorcPixels.snapshot(host.webView), try neutralReference())
    print("CORC-MEASURE original neutral design vs unfiltered production host: \(difference) of 255")
    XCTAssertLessThan(difference, 1.5, "the pinned neutral design stays independently recognizable without the host rim")
  }

  func testTheRimDoesNotAddToTheOriginalTinyHopFrameClipping() async throws {
    for scale in [1, 2] {
      let size = CorcPanelLayout.avatarSize(height: 64)
      let original = try await makeHost(assets: unfilteredAssets(), size: size)
      try await waitUntil("the unfiltered host reports ready") {
        self.events.contains { if case .ready = $0 { true } else { false } }
      }
      _ = try await original.evaluateForResult("CorcBridge.play('tiny-hop'); CorcBridge.seek(CorcBridge.state().duration * 0.4); 0")
      let oldTop = try await CorcPixels.snapshot(original.webView, scale: scale).topEdgePaintedCount()
      closeWindow()
      let corrected = try await readyHost(size: size)
      _ = try await corrected.evaluateForResult("CorcBridge.play('tiny-hop'); CorcBridge.seek(CorcBridge.state().duration * 0.4); 0")
      let newTop = try await CorcPixels.snapshot(corrected.webView, scale: scale).topEdgePaintedCount()
      print("CORC-MEASURE Tiny Hop 64pt \(scale)x: original top \(oldTop), corrected top \(newTop)")
      XCTAssertLessThanOrEqual(newTop, oldTop)
      closeWindow()
    }
  }

  func testNoFrameOfWaveArmStretchOrTinyHopClipsAtTheChosenFraming() async throws {
    let host = try await readyHost()
    var thinnestMargin = [String: Int]()
    for name in ["wave", "arm-stretch", "tiny-hop"] {
      _ = try await host.evaluateForResult("CorcBridge.play(\(quoted(name)))")
      let duration = try await number(host, "CorcBridge.state().duration")
      var ms = 0.0
      while ms <= duration {
        _ = try await host.evaluateForResult("CorcBridge.seek(\(ms))")
        let pixels = try await CorcPixels.snapshot(host.webView)
        let margin = pixels.thinnestTransparentMargin()
        thinnestMargin[name] = min(thinnestMargin[name] ?? .max, margin)
        XCTAssertGreaterThan(margin, 0, "\(name) @\(ms) ms paints on the edge of the web view, so it clips")
        ms += 100
      }
    }
    print("CORC-MEASURE thinnest transparent margin per animation, in pixels of a 556x400 view:", thinnestMargin.sorted { $0.key < $1.key })
  }

  /// #88: the production scheme and CSP at each shipped size and backing scale. Three positions include
  /// the moving arm in Wave and Arm Stretch, and Tiny Hop's highest sampled position.
  func testOuterSilhouetteStaysDarkAcrossAllAnimationsAndStillSizes() async throws {
    for scale in [1, 2] {
      for height in [64, 100, 150] {
        let size = CorcPanelLayout.avatarSize(height: height)
        let host = try await readyHost(size: size)
        var light = 0, painted = 0, worst = 0.0, clipped = 0
        for name in manifestNames {
          _ = try await host.evaluateForResult("CorcBridge.play('\(name)'); 0")
          for position in [0.2, 0.4, 0.7] {
            _ = try await host.evaluateForResult("CorcBridge.seek(CorcBridge.state().duration * \(position)); 0")
            let pixels = try await CorcPixels.snapshot(host.webView, scale: scale)
            let edge = pixels.lightOuterEdgeCounts()
            light += edge.light; painted += edge.painted
            let fraction = Double(edge.light) / Double(max(edge.painted, 1))
            worst = max(worst, fraction)
            clipped = max(clipped, pixels.topEdgePaintedCount())
            XCTAssertLessThan(fraction, 0.16, "\(name) \(position) at \(height) pt \(scale)x has a light first edge")
            XCTAssertEqual(pixels.topEdgePaintedCount(), 0,
                                     "\(name) \(position) at \(height) pt \(scale)x adds frame clipping")
          }
        }
        print("CORC-MEASURE \(height)pt \(scale)x: \(light)/\(painted) light, worst \(worst), top max \(clipped)")
        XCTAssertLessThan(Double(light) / Double(painted), 0.04, "the \(height) pt \(scale)x pose sweep has a visible fringe")
        closeWindow()
        let still = try await stillHost(size: size)
        let pixels = try await CorcPixels.snapshot(still.webView, scale: scale)
        let stillEdge = pixels.lightOuterEdgeCounts()
        print("CORC-MEASURE still \(height)pt \(scale)x: \(stillEdge.light)/\(stillEdge.painted) light")
        XCTAssertLessThan(pixels.lightOuterEdgeFraction(), 0.16, "still at \(height) pt \(scale)x")
        closeWindow()
      }
    }
  }

  func testMissingHostStillPagePaintsAndRunsNoUncheckedSVGScript() async throws {
    let copy = try CorcHostAssetsTests.copyOfTheFolders()
    defer { try? FileManager.default.removeItem(at: copy.root) }
    try FileManager.default.removeItem(at: copy.host)
    let svgURL = copy.runtime.appendingPathComponent("corc-vector.svg")
    var svg = try String(contentsOf: svgURL, encoding: .utf8)
    svg = svg.replacingOccurrences(of: "</svg>", with: "<script>window.corcUnsafeSVGDidRun = true</script></svg>")
    try svg.write(to: svgURL, atomically: true, encoding: .utf8)
    let host = try await makeHost(assets: .load(runtimeFolder: copy.runtime, hostFolder: copy.host),
                                  size: CorcPanelLayout.avatarSize(height: 100), pump: false)
    try await waitForStillImage(host)
    try await expectJS(host, "typeof CorcBridge", "undefined")
    try await expectJS(host, "document.querySelectorAll('script').length", 0)
    try await expectJS(host, "typeof window.corcUnsafeSVGDidRun", "undefined")
    let pixels = try await CorcPixels.snapshot(host.webView)
    XCTAssertGreaterThan(pixels.opaqueCount(), 1_000)
  }

  func testNoArtStillPagePaintsReadableText() async throws {
    let host = try await makeHost(assets: .load(runtimeFolder: nil, hostFolder: nil),
                                  size: CorcPanelLayout.avatarSize(height: 64), pump: false)
    try await waitUntil("the text fallback") {
      host.webView.url?.lastPathComponent == CorcHostAssets.stillPage && !host.webView.isLoading
    }
    try await expectJS(host, "document.querySelector('#corc').textContent", "Corc")
    try await expectJS(host, "document.querySelectorAll('script, image').length", 0)
    let pixels = try await CorcPixels.snapshot(host.webView)
    XCTAssertGreaterThan(pixels.opaqueCount(), 200)
  }

  // MARK: - Bridge traffic and teardown

  func testTheBridgePostsNoPerFrameMessages() async throws {
    let host = try await readyHost()
    host.apply([.play("idle")])
    try await waitUntil("idle active") { self.events.contains(.state(activeName: "idle", paused: false)) }
    try await Task.sleep(nanoseconds: 300_000_000)
    let before = host.messageCount
    // 2 s of frames: 125 pumped frames, each notifying the controller's onChange, plus 60 seeks.
    for _ in 0..<5 { _ = try await host.evaluateForResult("__pump(400)") }
    for index in 0..<60 { _ = try await host.evaluateForResult("CorcBridge.seek(\(index * 40))") }
    try await Task.sleep(nanoseconds: 300_000_000)
    XCTAssertEqual(host.messageCount - before, 0, "the bridge must post only when the name or paused flag changes")
  }

  func testShutdownStopsTheAnimationBeforeTheWebViewGoesAway() async throws {
    let host = try await readyHost()
    host.apply([.play("thinking")])
    try await waitUntil("thinking") { self.events.contains(.state(activeName: "thinking", paused: false)) }
    await host.shutdown()
    try await expectJS(host, "CorcBridge.state().activeName", "<null>")
    try await expectJS(host, "__pending()", "0", "no frame stays scheduled after teardown")
  }

  /// ⟲ F5 (review-m1 SHOULD-4): a hung page does not hold up shutdown, and the bridge is detached and the view
  /// dropped all the same. Bounded: the test's own WebContent process is killed at the end either way.
  func testShutdownReturnsWithinItsWaitWhenThePageHangs() async throws {
    let host = try await readyHost()
    let pid = try ownWebContentProcess(host)
    defer { killOwnWebContent(pid) }
    _ = try await host.evaluateForResult("setTimeout(() => { for (;;) {} }, 50); 0")
    try await Task.sleep(nanoseconds: 300_000_000)
    let finish = Finish()
    let started = Date()
    Task { @MainActor in
      await host.shutdown()
      finish.at = Date()
    }
    try? await waitUntil("shutdown to return", timeout: 3) { finish.at != nil }
    let elapsed = try XCTUnwrap(finish.at, "shutdown waited 3 s or more on a hung page").timeIntervalSince(started)
    print("CORC-MEASURE shutdown with a hung page returned after \(elapsed) s")
    XCTAssertLessThan(elapsed, 1.5)
    XCTAssertNil(host.webView.superview, "the view is dropped")
    XCTAssertTrue(host.webView.navigationDelegate === host, "the delegate stays, so the policy still refuses")
  }

  // MARK: - The still pose costs nothing

  func testAOneShotReturnsToTheStillPoseWithNoFrameScheduledAndReportsItsEnd() async throws {
    let host = try await readyHost()
    host.apply([.play("blink")])
    try await waitUntil("blink active") { self.events.contains(.state(activeName: "blink", paused: false)) }
    try await expectJS(host, "__pending()", 1, "a playing animation schedules one frame")
    _ = try await host.evaluateForResult("__pump(1200)")
    try await waitUntil("blink ended") { self.events.contains(.ended("blink")) }
    try await expectJS(host, "CorcBridge.state().activeName", "<null>")
    try await expectJS(host, "__pending()", 0, "the still pose has no frame scheduled: that is why it costs about 0 % CPU")
    try await expectJS(host, "CorcBridge.state().playbackMode", "reset")
  }

  func testACommandedStopDoesNotReportEnded() async throws {
    let host = try await readyHost()
    host.apply([.play("wave")])
    try await waitUntil("wave active") { self.events.contains(.state(activeName: "wave", paused: false)) }
    host.apply([.stop])
    try await waitUntil("stopped") { self.events.contains(.state(activeName: nil, paused: false)) }
    try await Task.sleep(nanoseconds: 200_000_000)
    XCTAssertFalse(events.contains(.ended("wave")), "a stop the app asked for is not a natural end")
  }

  // MARK: - A failed hash check shows the still image

  func testAFailedHashCheckShowsTheStillImageInTheWebViewAndRunsNoScript() async throws {
    let host = try await stillHost()
    try await expectJS(host, "typeof CorcBridge", "undefined")
    try await expectJS(host, "document.querySelectorAll('script').length", 0)
    XCTAssertFalse(events.contains { if case .ready = $0 { true } else { false } })
    let pixels = try await CorcPixels.snapshot(host.webView)
    XCTAssertGreaterThan(pixels.opaqueCount(), 10_000, "the still image is not blank")
  }

  /// ⟲ F1 (review-m1 MUST-1): at each shipped size (Small 64, Medium 100, Large 150 pt high, at the live framing's
  /// 1664:1199) the still image shows the art, centred, with the live neutral frame's bounds. The page's policy
  /// drops inline styles, so only the stylesheet can size the wrapper.
  func testTheStillImageMatchesTheLiveNeutralFrameAtEveryShippedSize() async throws {
    for height in [64.0, 100, 150] {
      let size = CGSize(width: (height * 1664 / 1199).rounded(), height: height)
      let live = try await CorcPixels.snapshot(try await readyHost(size: size).webView)
      closeWindow()
      let host = try await stillHost(size: size)
      try await expectJS(host, "String(document.querySelector('image').hasAttribute('style'))", "false", "no inline style: the policy drops it")
      let still = try await CorcPixels.snapshot(host.webView)
      closeWindow()
      let liveBox = try XCTUnwrap(live.opaqueBounds(), "\(height) pt: the live frame is blank")
      let stillBox = try XCTUnwrap(still.opaqueBounds(), "\(height) pt: the still image is blank")
      print("CORC-MEASURE still vs live neutral at \(Int(size.width))x\(Int(height)): live \(liveBox) \(live.opaqueCount()) px, still \(stillBox) \(still.opaqueCount()) px")
      XCTAssertGreaterThan(Double(still.opaqueCount()), 0.9 * Double(live.opaqueCount()), "\(height) pt: the art is there")
      XCTAssertEqual(stillBox.midX, liveBox.midX, accuracy: 1.5, "\(height) pt: centred like the live frame")
      XCTAssertEqual(stillBox.midY, liveBox.midY, accuracy: 1.5, "\(height) pt: centred like the live frame")
      XCTAssertEqual(stillBox.width, liveBox.width, accuracy: 2, "\(height) pt: the live frame's size")
      XCTAssertEqual(stillBox.height, liveBox.height, accuracy: 2, "\(height) pt: the live frame's size")
    }
  }

  // MARK: - The way back to the still pose (F6)

  /// ⟲ F6 (review-m1 SHOULD-5): a WebContent crash posts an event and shows the still image, never a blank view.
  /// Only the test's own WebContent process is killed, checked by name first.
  func testAWebContentCrashPostsAnEventAndShowsTheStillImage() async throws {
    let host = try await readyHost()
    killOwnWebContent(try ownWebContentProcess(host))
    try await waitUntil("the termination event", timeout: 10) { self.events.contains(.webContentTerminated) }
    try await waitForStillImage(host)
    try await expectJS(host, "typeof CorcBridge", "undefined")
    XCTAssertEqual(host.refusedNavigations, [], "the still page is the host's own load")
  }

  /// ⟲ F6: showStill() works after the live page, and the page still cannot navigate anywhere after it.
  func testShowStillAfterALoadShowsTheStillImageAndThePageStillCannotNavigate() async throws {
    let host = try await readyHost()
    host.showStill()
    try await waitForStillImage(host)
    for target in ["corc://app/corc-still.html", "corc://app/corc-host.html", "https://example.com/"] {
      let before = host.refusedNavigations.count
      _ = try await host.evaluateForResult("location.href = '\(target)'; 0")
      try await waitUntil("the refusal of \(target)", timeout: 5) { host.refusedNavigations.count > before }
      XCTAssertEqual(host.refusedNavigations.last?.absoluteString, target)
    }
    try await Task.sleep(nanoseconds: 200_000_000)
    try await expectJS(host, "location.href", "corc://app/corc-still.html")
  }

  /// ⟲ R1 (review-m1 delta SHOULD-1): a second showStill() while the first load waits must not cancel it.
  func testTwoShowStillCallsInARowShowTheStillImage() async throws {
    let host = try await readyHost()
    host.showStill()
    host.showStill()
    try await waitForStillImage(host)
    XCTAssertEqual(host.refusedNavigations, [])
  }

  /// ⟲ R1: a termination handler that calls showStill() itself (as U1 may) still ends on the still image.
  func testATerminationHandlerThatCallsShowStillStillShowsTheStillImage() async throws {
    let host = try await readyHost()
    onHostEvent = { [weak host] event in
      if event == .webContentTerminated { host?.showStill() }
    }
    killOwnWebContent(try ownWebContentProcess(host))
    try await waitUntil("the termination event", timeout: 10) { self.events.contains(.webContentTerminated) }
    try await waitForStillImage(host)
    XCTAssertEqual(host.refusedNavigations, [])
  }

  /// ⟲ R1: a still load that was still waiting when the process died (a hung page) starts again after the crash.
  func testAStillLoadPendingWhenTheProcessDiesStartsAgain() async throws {
    let host = try await readyHost()
    let pid = try ownWebContentProcess(host)
    defer { killOwnWebContent(pid) }
    _ = try await host.evaluateForResult("setTimeout(() => { for (;;) {} }, 50); 0")
    try await Task.sleep(nanoseconds: 300_000_000)
    host.showStill()
    try await Task.sleep(nanoseconds: 500_000_000)
    XCTAssertFalse(host.isShowingStill, "a hung page cannot commit it")
    killOwnWebContent(pid)
    try await waitForStillImage(host)
  }

  /// ⟲ R2 (review-m1 delta LOW-1): after shutdown the page cannot navigate, and showStill() and apply() do nothing.
  func testAfterShutdownThePageCannotNavigateAndTheHostDoesNothing() async throws {
    let host = try await readyHost()
    await host.shutdown()
    for target in ["corc://app/corc-still.html", "https://example.com/"] {
      let before = host.refusedNavigations.count
      _ = try? await host.evaluateForResult("location.href = '\(target)'; 0")
      try? await waitUntil("the refusal of \(target)", timeout: 5) { host.refusedNavigations.count > before }
      XCTAssertGreaterThan(host.refusedNavigations.count, before, "after shutdown the page navigated to \(target)")
    }
    let refused = host.refusedNavigations.count
    host.showStill()
    host.apply([.play("wave")])
    try await Task.sleep(nanoseconds: 500_000_000)
    XCTAssertEqual(host.refusedNavigations.count, refused, "showStill() after shutdown must not even try")
    try await expectJS(host, "location.href", "corc://app/corc-host.html")
    try await expectJS(host, "CorcBridge.state().activeName", "<null>", "apply() after shutdown must not reach the page")
  }

  /// ⟲ R3 (review-m1 delta LOW-3): while the still page shows there is no bridge, so apply() sends nothing (no
  /// failing call, no log line every blink). A stub bridge counts any call that would reach the page.
  func testApplyDoesNothingWhileTheStillPageShows() async throws {
    let commands: [CorcCommand] = [.play("blink"), .stop, .pause, .resume, .showStill(reason: "test")]
    let stub = "window.__calls = 0; window.CorcBridge = {play() { __calls++ }, stop() { __calls++ }, pause() { __calls++ }, resume() { __calls++ }}; 0"
    let live = try await readyHost()
    XCTAssertFalse(live.isShowingStill)
    live.showStill()
    try await waitForStillImage(live)
    XCTAssertTrue(live.isShowingStill)
    closeWindow()
    let failedCheck = try await stillHost()
    XCTAssertTrue(failedCheck.isShowingStill, "a host whose check failed shows the still page from the start")
    for host in [live, failedCheck] {
      _ = try await host.evaluateForResult(stub)
      host.apply(commands)
      try await Task.sleep(nanoseconds: 300_000_000)
      try await expectJS(host, "__calls", 0, "apply() reached the still page")
      try await expectJS(host, "CorcBridge.play('x'); __calls", 1, "the stub counts a call that does reach it")
    }
  }

  // MARK: - Sandbox

  func testNetworkFetchesAreBlockedAndUnlistedFilesAreNotServed() async throws {
    let host = try await readyHost()
    // The page's own policy must be what blocks them: with no network in a lane, a failed fetch alone proves nothing.
    let outcomes = try await host.webView.callAsyncJavaScript(
      """
      const violations = [];
      document.addEventListener('securitypolicyviolation', event => violations.push(event.effectiveDirective));
      const attempt = async url => { try { const r = await fetch(url); return 'allowed ' + r.status; } catch (e) { return 'blocked'; } };
      const results = [await attempt('https://example.com/'), await attempt('http://127.0.0.1:9/'), await attempt('corc://app/corc-host.html')];
      await new Promise(resolve => setTimeout(resolve, 100));
      return results.concat(violations);
      """, arguments: [:], in: nil, contentWorld: .page)
    let list = try XCTUnwrap(outcomes as? [String])
    XCTAssertEqual(Array(list.prefix(3)), ["blocked", "blocked", "blocked"])
    // The meta tag and the response header both enforce the policy, so each fetch reports twice.
    XCTAssertGreaterThanOrEqual(list.count - 3, 3)
    XCTAssertTrue(list.dropFirst(3).allSatisfy { $0 == "connect-src" }, "\(list)")
  }

  func testNavigatingAwayIsRefusedAndThePageStaysAlive() async throws {
    let host = try await readyHost()
    _ = try await host.evaluateForResult("location.href = 'https://example.com/'; 0")
    try await waitUntil("the refusal") { !host.refusedNavigations.isEmpty }
    XCTAssertEqual(host.refusedNavigations.first?.absoluteString, "https://example.com/")
    try await Task.sleep(nanoseconds: 200_000_000)
    try await expectJS(host, "location.href", "corc://app/corc-host.html")
    try await expectJS(host, "typeof CorcBridge", "object")
    try await expectJS(host, "String(window.open('https://example.com/'))", "null")
  }

  func testTheSchemeHandlerServesOnlyListedFilesAndOnlyGET() throws {
    let handler = CorcSchemeHandler(files: CorcHostAssets.load().files)
    XCTAssertNotNil(handler.data(for: URL(string: "corc://app/corc-host.html"), method: "GET"))
    XCTAssertNotNil(handler.data(for: URL(string: "corc://app/corc-bridge.js"), method: nil))
    XCTAssertNil(handler.data(for: URL(string: "corc://app/MANIFEST.json"), method: "GET"))
    XCTAssertNil(handler.data(for: URL(string: "corc://app/../Package.swift"), method: "GET"))
    XCTAssertNil(handler.data(for: URL(string: "corc://app/corc-host.html"), method: "POST"))
    XCTAssertNil(handler.data(for: URL(string: "corc://other/corc-host.html"), method: "GET"))
    XCTAssertNil(handler.data(for: URL(string: "https://app/corc-host.html"), method: "GET"))
  }

  /// ⟲ LOW-8: the refusal list keeps the last 32, so a page that keeps trying cannot grow it without end.
  func testTheRefusalListKeepsTheLast32() {
    let host = CorcWebHost(assets: .load()) { _ in }
    for index in 0..<40 { host.refuse(URL(string: "https://example.com/\(index)")!) }
    XCTAssertEqual(host.refusedNavigations.count, 32)
    XCTAssertEqual(host.refusedNavigations.first?.absoluteString, "https://example.com/8")
    XCTAssertEqual(host.refusedNavigations.last?.absoluteString, "https://example.com/39")
  }

  private func quoted(_ name: String) -> String { "'\(name)'" }
}

/// RGBA pixels of a web view snapshot, drawn at the view's size.
struct CorcPixels {
  let width: Int
  let height: Int
  let rgba: [UInt8]

  @MainActor
  static func snapshot(_ webView: WKWebView, scale: Int = 1) async throws -> CorcPixels {
    let configuration = WKSnapshotConfiguration()
    configuration.snapshotWidth = NSNumber(value: Double(webView.bounds.width) * Double(scale))
    let image = try await webView.takeSnapshot(configuration: configuration)
    let width = Int(webView.bounds.width) * scale, height = Int(webView.bounds.height) * scale
    if scale > 1 {
      var rect = CGRect(origin: .zero, size: image.size)
      let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
      guard let cg, cg.width >= width, cg.height >= height else {
        throw CorcWebHostTestCase.WaitTimeout(description: "WebKit supplied \(cg?.width ?? 0)x\(cg?.height ?? 0), not \(width)x\(height) backing pixels")
      }
    }
    return try CorcPixels(image: image, width: width, height: height)
  }

  init(image: NSImage, width: Int, height: Int) throws {
    var rect = CGRect(x: 0, y: 0, width: width, height: height)
    guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil),
      let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw CorcWebHostTestCase.WaitTimeout(description: "no bitmap context") }
    context.draw(cg, in: rect)
    guard let data = context.data else { throw CorcWebHostTestCase.WaitTimeout(description: "no bitmap data") }
    self.width = width
    self.height = height
    rgba = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: width * height * 4))
  }

  func alpha(_ x: Int, _ y: Int) -> UInt8 { rgba[(y * width + x) * 4 + 3] }

  /// Fraction of row-wise left/right first painted pixels with a straight RGB channel above 70.
  /// The bitmap is premultiplied, so divide by alpha to judge the paint rather than its coverage.
  func lightOuterEdgeFraction() -> Double {
    let counts = lightOuterEdgeCounts()
    return counts.painted == 0 ? 1 : Double(counts.light) / Double(counts.painted)
  }

  func lightOuterEdgeCounts() -> (light: Int, painted: Int) {
    var painted = 0
    var light = 0
    for y in 0..<height {
      for fromLeft in [true, false] {
        let xs = fromLeft ? Array(0..<width) : Array((0..<width).reversed())
        guard let x = xs.first(where: { alpha($0, y) > 8 }) else { continue }
        let index = (y * width + x) * 4
        let opacity = Double(rgba[index + 3])
        let brightest = (0..<3).map { Double(rgba[index + $0]) * 255 / opacity }.max() ?? 0
        painted += 1
        if brightest > 70 { light += 1 }
      }
    }
    return (light, painted)
  }

  /// Snapshot bitmap row zero corresponds to the view's top edge.
  func topEdgePaintedCount(threshold: UInt8 = 8) -> Int {
    (0..<width).filter { alpha($0, 0) > threshold }.count
  }

  /// How many pixels are more opaque than `threshold`.
  func opaqueCount(threshold: UInt8 = 200) -> Int {
    stride(from: 3, to: rgba.count, by: 4).filter { rgba[$0] > threshold }.count
  }

  /// The bounds of the pixels more opaque than `threshold` (top-left origin), or nil when there are none.
  func opaqueBounds(threshold: UInt8 = 8) -> CGRect? {
    var minX = width, minY = height, maxX = -1, maxY = -1
    for y in 0..<height {
      for x in 0..<width where alpha(x, y) > threshold {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
      }
    }
    guard maxX >= 0 else { return nil }
    return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
  }

  /// How many pixel rows or columns, counted from the nearest edge, are fully transparent. 0 means art touches an edge.
  func thinnestTransparentMargin(threshold: UInt8 = 8) -> Int {
    var left = width, right = width, top = height, bottom = height
    for y in 0..<height {
      for x in 0..<width where alpha(x, y) > threshold {
        left = min(left, x); right = min(right, width - 1 - x); top = min(top, y); bottom = min(bottom, height - 1 - y)
      }
    }
    return min(left, right, top, bottom)
  }

  /// The picture composited over white, as 0...255 channel values (RGB only).
  func onWhite() -> [Double] {
    var out = [Double]()
    out.reserveCapacity(width * height * 3)
    for index in 0..<(width * height) {
      let a = Double(rgba[index * 4 + 3]) / 255
      for channel in 0..<3 { out.append(Double(rgba[index * 4 + channel]) + 255 * (1 - a)) }  // premultiplied
    }
    return out
  }
}

// MARK: - The still-pose CPU guard (SHOULD-8)

@MainActor
final class CorcStillPoseCPUTests: CorcWebHostTestCase {
  func testTheMeterReadsAProcessThatSpinsAndOneThatSleeps() async throws {
    let pid = ProcessInfo.processInfo.processIdentifier
    let before = try XCTUnwrap(CorcCPUMeter.cpuSeconds(pid: pid))
    let end = Date().addingTimeInterval(0.4)
    var sink = 0.0
    while Date() < end { sink += sin(sink) + 1 }
    let spun = try XCTUnwrap(CorcCPUMeter.cpuSeconds(pid: pid)) - before
    XCTAssertGreaterThan(spun, 0.3, "a 0.4 s spin must show as about 0.4 s of CPU (\(sink))")
    let measured = await CorcCPUMeter.percentOfOneCore(pid: pid, over: 0.5)
    let idle = try XCTUnwrap(measured)
    XCTAssertLessThan(idle, 30)
  }

  func testTheWebContentProcessIsFoundWithoutPgrep() async throws {
    let host = try await readyHost()
    let pid = try XCTUnwrap(host.debugWebContentProcessIdentifier)
    XCTAssertGreaterThan(pid, 1)
    XCTAssertNotEqual(pid, ProcessInfo.processInfo.processIdentifier)
    XCTAssertNotNil(CorcCPUMeter.cpuSeconds(pid: pid))
  }

  /// Opt in with CORC_CPU_GUARD_SECONDS=60. Plays `blink`, waits for it to finish, then measures the WebContent
  /// process. Off screen WebKit does not run requestAnimationFrame, so here the number is about 0 whether or not
  /// the page loops: it proves the harness, not the cost. U1 runs it on the real panel.
  func testStillPoseStaysUnderOnePercentOfOneCore() async throws {
    guard let text = ProcessInfo.processInfo.environment["CORC_CPU_GUARD_SECONDS"], let seconds = Double(text), seconds > 0 else {
      throw XCTSkip("set CORC_CPU_GUARD_SECONDS to run the CPU measurement")
    }
    let host = try await readyHost(pump: false)
    let pid = try XCTUnwrap(host.debugWebContentProcessIdentifier)
    host.apply([.play("blink")])
    do {
      try await waitUntil("the blink to end", timeout: 4) { self.events.contains(.ended("blink")) }
    } catch {
      throw XCTSkip("WebKit runs no animation frames off screen, so the blink never ends here; run this against U1's real panel")
    }
    let measured = await CorcCPUMeter.percentOfOneCore(pid: pid, over: seconds)
    let percent = try XCTUnwrap(measured)
    print("CORC-MEASURE still pose after one blink: \(percent) % of one core over \(seconds) s (WebContent pid, off screen)")
    XCTAssertLessThanOrEqual(percent, 1.0)
  }
}

// MARK: - Contact sheet frames for corc's review

@MainActor
final class CorcContactSheetTests: CorcWebHostTestCase {
  /// Opt in with CORC_CONTACT_SHEET_DIR=<folder>. Writes the neutral frame and, for each animation, the frame
  /// at 40 % of its length, as PNGs rendered by WKWebView.
  func testWritesKeyFramesFromWKWebView() async throws {
    guard let folder = ProcessInfo.processInfo.environment["CORC_CONTACT_SHEET_DIR"] else { throw XCTSkip("set CORC_CONTACT_SHEET_DIR") }
    let host = try await readyHost()
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    func save(_ name: String) async throws {
      let configuration = WKSnapshotConfiguration()
      configuration.snapshotWidth = 556
      let image = try await host.webView.takeSnapshot(configuration: configuration)
      let rep = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
      try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
    try await save("00-neutral")
    for (index, name) in (try CorcRuntime.manifest().animations.map(\.name)).sorted().enumerated() {
      _ = try await host.evaluateForResult("CorcBridge.play('\(name)'); CorcBridge.seek(CorcBridge.state().duration * 0.4); 0")
      try await save(String(format: "%02d-%@", index + 1, name))
    }
  }
}
