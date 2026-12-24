import AppKit
import XCTest
@testable import CorcAvatarHost

@MainActor
final class CorcRestingAvatarTests: CorcWebHostTestCase {
  private func image(in view: NSView) -> NSImage? {
    guard view.subviews.count == 1 else { return nil }
    return (view.subviews.first as? NSImageView)?.image
  }

  private func assertLiveEye(_ host: CorcWebHost, in surface: NSView, file: StaticString = #filePath, line: UInt = #line) {
    let clip = host.webView.superview
    XCTAssertTrue(clip?.superview === surface, file: file, line: line)
    XCTAssertLessThan(clip?.frame.width ?? .infinity, surface.bounds.width, file: file, line: line)
    XCTAssertEqual(host.webView.frame.size, surface.bounds.size, file: file, line: line)
    XCTAssertEqual(host.webView.convert(host.webView.bounds, to: surface), surface.bounds, file: file, line: line)
  }

  /// Ordinary launch and a blink between two rests, through the same host and panel view as the app.
  func testNaturalEndShowsTheNativeRestAndTheNextBlinkUsesTheLiveView() async throws {
    let host = try await makeHost(size: CGSize(width: 139, height: 100))
    let surface = host.panelView
    window?.contentView = surface
    onHostEvent = { event in
      if case .ready = event { host.apply([.play("wave")]) }
    }
    try await waitUntil("launch wave") { self.events.contains(.state(activeName: "wave", paused: false)) }
    XCTAssertTrue(host.webView.superview === surface)
    _ = try await host.evaluateForResult("window.__pump(3200)")
    try await waitUntil("native rest after the launch wave") { self.image(in: surface) != nil }
    let first = try XCTUnwrap(image(in: surface))
    XCTAssertNil(host.webView.superview)
    XCTAssertEqual(surface.subviews.count, 1)

    host.apply([.play("blink")])
    assertLiveEye(host, in: surface)
    XCTAssertNil(image(in: surface))
    try await waitUntil("live blink") { self.events.contains(.state(activeName: "blink", paused: false)) }
    // A late stationary message must not put a picture over a blink that has already started.
    host.receive(["type": "state", "activeName": NSNull(), "paused": false])
    _ = try await host.evaluateForResult("0")
    assertLiveEye(host, in: surface)
    try await expectJS(host, "CorcBridge.state().activeName", "blink")

    _ = try await host.evaluateForResult("window.__pump(1200)")
    try await waitUntil("rest after blink") { self.image(in: surface) != nil }
    XCTAssertTrue(image(in: surface) === first, "reuses the neutral artwork rendered at this size")
    XCTAssertEqual(surface.subviews.count, 1)
    await host.shutdown()
    XCTAssertNil(host.webView.superview)
    XCTAssertNil(image(in: surface))
  }

  func testNewPlayAndPageFailureOvertakePendingRest() async throws {
    let host = try await makeHost(size: CGSize(width: 139, height: 100))
    let surface = host.panelView
    window?.contentView = surface
    try await waitUntil("initial rest") { self.image(in: surface) != nil }
    host.apply([.play("wave")])
    try await waitUntil("wave started") { self.events.contains(.state(activeName: "wave", paused: false)) }
    host.apply([.stop, .play("listening")])
    try await waitUntil("replacement animation") { self.events.contains(.state(activeName: "listening", paused: false)) }
    try await expectJS(host, "CorcBridge.state().activeName", "listening")
    XCTAssertTrue(host.webView.superview === surface)
    host.apply([.stop])
    host.receive(["type": "state", "activeName": NSNull(), "paused": false])
    host.showStill()
    try await waitForStillImage(host)
    XCTAssertTrue(host.webView.superview === surface)
    XCTAssertNil(image(in: surface))
    await host.shutdown()
    XCTAssertNil(host.webView.superview)
    XCTAssertNil(image(in: surface))
  }

  func testReduceMotionStopsTheWaveAndKeepsTheBlink() async throws {
    let host = try await makeHost(size: CGSize(width: 139, height: 100))
    let surface = host.panelView
    window?.contentView = surface
    var now: TimeInterval = 0
    let director = CorcDirector(animations: try XCTUnwrap(host.assets.manifest).animations, clock: { now })
    onHostEvent = { event in
      switch event {
      case .ready: host.apply(director.send(.appOpened))
      case .ended(let name): host.apply(director.send(.animationEnded(name)))
      default: break
      }
    }
    try await waitUntil("wave") { self.events.contains(.state(activeName: "wave", paused: false)) }
    host.apply(director.send(.motionAllowed(false)))
    try await waitUntil("motion setting stopped the wave") { self.image(in: surface) != nil }
    let first = try XCTUnwrap(image(in: surface))
    for tick in 1...4 {
      now = Double(tick)
      host.apply(director.send(.tick))
      surface.layoutSubtreeIfNeeded()
      XCTAssertTrue(image(in: surface) === first)
    }
    now = 5
    host.apply(director.send(.tick))
    try await waitUntil("reduced-motion blink") { self.events.contains(.state(activeName: "blink", paused: false)) }
    assertLiveEye(host, in: surface)
    _ = try await host.evaluateForResult("window.__pump(1200)")
    try await waitUntil("rest after reduced-motion blink") { self.image(in: surface) === first }
    host.apply(director.send(.motionAllowed(true)))
    host.apply(director.send(.newAsk))
    try await waitUntil("animated notice after motion is enabled") { self.events.contains(.state(activeName: "notification", paused: false)) }
    XCTAssertTrue(host.webView.superview === surface)
    await host.shutdown()
  }

  func testBlinkPauseInterruptionAndGeometryChanges() async throws {
    let size = CorcPanelLayout.avatarSize(height: 100)
    let host = try await makeHost(size: size)
    let surface = host.panelView
    let parent = NSView(frame: CGRect(origin: .zero, size: size))
    window?.contentView = parent
    parent.addSubview(surface)
    try await waitUntil("rest before the blink") { self.image(in: surface) != nil }
    host.apply([.play("blink"), .pause])
    try await expectJS(host, "String(CorcBridge.state().paused)", "true")
    assertLiveEye(host, in: surface)
    host.receive(["type": "state", "activeName": NSNull(), "paused": false])
    host.apply([.resume, .stop, .play("wave")])
    XCTAssertTrue(host.webView.superview === surface)
    try await expectJS(host, "CorcBridge.state().activeName", "wave")
    XCTAssertTrue(host.webView.superview === surface)
    host.apply([.stop])
    try await waitUntil("native rest after interrupted blink") { self.image(in: surface) != nil }
    host.apply([.play("blink")])
    assertLiveEye(host, in: surface)
    surface.setFrameOrigin(CGPoint(x: 0.25, y: 0))
    XCTAssertTrue(host.webView.superview === surface, "a nonintegral backing origin retires the viewport")
    XCTAssertEqual(host.webView.frame, surface.bounds)
    host.apply([.stop])
    surface.setFrameOrigin(.zero)
    try await waitUntil("rest before resizing") { self.image(in: surface) != nil }
    host.apply([.play("blink")])
    assertLiveEye(host, in: surface)
    surface.setFrameSize(CorcPanelLayout.avatarSize(height: 64))
    XCTAssertTrue(host.webView.superview === surface)
    XCTAssertEqual(host.webView.frame, surface.bounds)
    await host.shutdown()
  }

  func testResizeDuringFullWebPlaybackCannotReuseThePreviousRest() async throws {
    let size = CorcPanelLayout.avatarSize(height: 100)
    let host = try await makeHost(size: size)
    let surface = host.panelView
    let parent = NSView(frame: CGRect(origin: .zero, size: size))
    window?.contentView = parent
    parent.addSubview(surface)
    try await waitUntil("first native rest") { self.image(in: surface) != nil }
    let picture = try XCTUnwrap(surface.subviews.first as? NSImageView)
    let first = try XCTUnwrap(picture.image)
    host.apply([.play("wave")])
    try await expectJS(host, "CorcBridge.state().activeName", "wave")
    let small = CorcPanelLayout.avatarSize(height: 64)
    surface.setFrameSize(small)
    XCTAssertNil(picture.image, "the old backing image is retired before a neutral callback or layout can run")
    host.apply([.stop])
    try await waitUntil("resized rest without forcing layout") { self.image(in: surface) != nil }
    let resized = try XCTUnwrap(image(in: surface))
    XCTAssertFalse(resized === first)
    XCTAssertEqual(resized.size, small)
    await host.shutdown()
  }

  func testUnknownAvatarGeometryUsesFullWebKitForBlinks() async throws {
    let host = try await makeHost(size: CGSize(width: 130, height: 100))
    let surface = host.panelView
    window?.contentView = surface
    try await waitUntil("nonstandard size at rest") { self.image(in: surface) != nil }
    host.apply([.play("blink")])
    XCTAssertTrue(host.webView.superview === surface)
    XCTAssertEqual(host.webView.frame, surface.bounds)
    await host.shutdown()
  }

  func testResizeAndFallbackRetireTheStationaryPicture() async throws {
    let host = try await makeHost(size: CGSize(width: 139, height: 100))
    let surface = host.panelView
    window?.contentView = surface
    try await waitUntil("first stationary picture") { self.image(in: surface) != nil }
    let first = try XCTUnwrap(image(in: surface))
    window?.setContentSize(CGSize(width: 89, height: 64))
    surface.layoutSubtreeIfNeeded()
    XCTAssertTrue(host.webView.superview === surface)
    XCTAssertNil(image(in: surface))
    try await waitUntil("new size native rest without another animation") { self.image(in: surface) != nil }
    let second = try XCTUnwrap(image(in: surface))
    XCTAssertFalse(second === first)
    XCTAssertEqual(second.size, CGSize(width: 89, height: 64))
    host.showStill()
    XCTAssertTrue(host.webView.superview === surface)
    try await waitForStillImage(host)
    XCTAssertNil(image(in: surface))
    await host.shutdown()
  }
}
