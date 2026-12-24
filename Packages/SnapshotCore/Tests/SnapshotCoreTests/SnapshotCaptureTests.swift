import AppKit
import SwiftUI
import XCTest

@testable import SnapshotCore

/// The capture path, run headlessly: the window never reaches the screen, the PNG is at the window's
/// scale, and the effects `cacheDisplay` cannot draw are flattened — without that the sidebar's list
/// vanished and a selected row came out as a black bar.
@MainActor
final class SnapshotCaptureTests: XCTestCase {
  /// Long enough for SwiftUI to lay out a split view and its list; bounded.
  private static let settle: TimeInterval = 1.0

  override func setUp() async throws {
    _ = NSApplication.shared
  }

  private func settle(_ window: SnapshotWindow) {
    window.contentView?.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(Self.settle))
  }

  private func capture(_ window: SnapshotWindow) throws -> NSBitmapImageRep {
    let image = try SnapshotCapture.png(of: window)
    return try XCTUnwrap(NSBitmapImageRep(data: image.png))
  }

  func testTheWindowNeverReachesTheScreen() {
    let window = SnapshotWindow.hosting(
      Color.red, contentSize: NSSize(width: 300, height: 200), scale: 2, appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    window.makeKeyAndOrderFront(nil)
    window.orderFrontRegardless()
    window.orderFront(nil)
    window.order(.above, relativeTo: 0)
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    XCTAssertFalse(window.isVisible)
    XCTAssertEqual(ScreenPresence.onScreenWindowCount(pid: getpid()), 0)
    XCTAssertEqual(window.frame.origin, SnapshotWindow.offscreenOrigin)
  }

  func testThePNGIsAtTheWindowScale() throws {
    for scale in [1, 2] {
      let window = SnapshotWindow.hosting(
        Color.blue, contentSize: NSSize(width: 300, height: 200), scale: CGFloat(scale),
        appearance: NSAppearance(named: .aqua))
      defer { window.close() }
      settle(window)
      let image = try SnapshotCapture.png(of: window)
      XCTAssertEqual(image.pixelWidth, 300 * scale)
      XCTAssertEqual(image.pixelHeight, 200 * scale)
      let decoded = try XCTUnwrap(NSBitmapImageRep(data: image.png))
      XCTAssertEqual(decoded.pixelsWide, 300 * scale)
      // The middle of the content is the view's own color.
      let middle = try XCTUnwrap(decoded.colorAt(x: 150 * scale, y: 120 * scale)?.usingColorSpace(.sRGB))
      XCTAssertGreaterThan(middle.blueComponent, 0.8)
      XCTAssertLessThan(middle.redComponent, 0.3)
    }
  }

  func testTheTitleBarIsPartOfTheCapture() throws {
    let window = SnapshotWindow.hosting(
      Color.white.navigationTitle("Snapshot Title"), contentSize: NSSize(width: 400, height: 240), scale: 1,
      appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    settle(window)
    XCTAssertEqual(window.title, "Snapshot Title")
    let rep = try capture(window)
    // Some dark title text in the top 50 points.
    XCTAssertGreaterThan(darkPixels(in: rep, x: 0..<400, y: 0..<50), 20)
  }

  /// The sidebar list sits under a scroll edge effect that `cacheDisplay` draws as a mask over the
  /// whole list; capture hides it, and the rows come out.
  func testASidebarListShowsItsRows() throws {
    let window = SnapshotWindow.hosting(
      SidebarFixture(), contentSize: NSSize(width: 700, height: 420), scale: 1, appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    settle(window)
    let rep = try capture(window)
    let sidebar = sidebarWidth(window)
    XCTAssertGreaterThan(sidebar, 100)
    // Below the title bar, the sidebar has row text in it.
    XCTAssertGreaterThan(darkPixels(in: rep, x: 0..<Int(sidebar), y: 60..<300), 50)
  }

  /// A selected sidebar row's highlight is a material that draws black; capture paints it the
  /// selection color instead.
  func testASelectedRowIsNotABlackBar() throws {
    let window = SnapshotWindow.hosting(
      SidebarFixture(), contentSize: NSSize(width: 700, height: 420), scale: 1, appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    settle(window)
    let rep = try capture(window)
    let sidebar = Int(sidebarWidth(window))
    // Sampled every other pixel, a black bar over the row is ~1000 near-black samples; the row's own
    // text is under 100.
    XCTAssertLessThan(
      blackPixels(in: rep, x: 0..<sidebar, y: 50..<rep.pixelsHigh), 300,
      "a selected row drew as a black bar")
  }

  func testCaptureLeavesTheWindowAsItWas() throws {
    let window = SnapshotWindow.hosting(
      SidebarFixture(), contentSize: NSSize(width: 700, height: 420), scale: 1, appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    settle(window)
    let frameView = try XCTUnwrap(window.contentView?.superview)
    let hiddenBefore = MaterialFlattening.descendants(of: frameView).map(\.isHidden)
    _ = try SnapshotCapture.png(of: window)
    XCTAssertEqual(MaterialFlattening.descendants(of: frameView).map(\.isHidden), hiddenBefore)
  }

  /// A view that paints itself in `draw(_:)` (the terminal) is drawn afresh for the capture, over its
  /// layer's background color, and the cover is gone afterwards.
  func testARedrawnViewIsDrawnFreshOverItsBackground() throws {
    let painter = Painter(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
    let window = SnapshotWindow.hosting(
      Color.white, contentSize: NSSize(width: 300, height: 200), scale: 1, appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    window.contentView?.addSubview(painter)
    painter.layer?.backgroundColor = NSColor.black.cgColor
    settle(window)
    let frameView = try XCTUnwrap(window.contentView?.superview)

    let restore = MaterialFlattening.flatten(frameView, redrawing: [Painter.self])
    let covers = (painter.layer?.sublayers ?? []).filter { $0.contents != nil && $0.backgroundColor != nil }
    XCTAssertEqual(covers.count, 1, "one cover over the view")
    let cover = try XCTUnwrap(covers.first)
    XCTAssertEqual(cover.frame, painter.layer?.bounds)
    XCTAssertEqual(cover.backgroundColor, NSColor.black.cgColor)
    let image = try XCTUnwrap(cover.contents.map { $0 as! CGImage })
    let middle = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 2, y: image.height / 2))
    XCTAssertGreaterThan(middle.usingColorSpace(.sRGB)?.greenComponent ?? 0, 0.8, "the cover holds the view's drawing")
    restore()
    XCTAssertEqual(painter.layer?.sublayers?.filter { $0 === cover }.count ?? 0, 0, "the cover is removed after")
  }

  func testOnlyTheNamedClassesAreRedrawn() throws {
    let painter = Painter(frame: NSRect(x: 0, y: 0, width: 120, height: 80))
    let window = SnapshotWindow.hosting(
      Color.white, contentSize: NSSize(width: 300, height: 200), scale: 1, appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    window.contentView?.addSubview(painter)
    settle(window)
    let frameView = try XCTUnwrap(window.contentView?.superview)
    let before = painter.layer?.sublayers?.count ?? 0
    let restore = MaterialFlattening.flatten(frameView, redrawing: [])
    XCTAssertEqual(painter.layer?.sublayers?.count ?? 0, before)
    restore()
  }

  /// A macOS 27 tabs picker cuts its labels out under the selected tab and redraws that label through
  /// a Liquid Glass lens; `cacheDisplay` painted the cut solid, so the selected tab came out blank.
  func testASelectedTabShowsItsLabel() throws {
    guard #available(macOS 27, *) else { throw XCTSkip("the tabs picker style is macOS 27") }
    let window = SnapshotWindow.hosting(
      TabsFixture(), contentSize: NSSize(width: 420, height: 160), scale: 1, appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    settle(window)
    let rep = try capture(window)
    let frameView = try XCTUnwrap(window.contentView?.superview)
    let control = try XCTUnwrap(
      MaterialFlattening.descendants(of: frameView).first { $0 is NSSegmentedControl }, "no segmented control")
    let frame = control.convert(control.bounds, to: nil)
    // The first (selected) third of the control, in top-left pixel rows.
    let top = rep.pixelsHigh - Int(frame.maxY)
    let columns = Int(frame.minX)..<Int(frame.minX + frame.width / 3)
    let rows = top..<(top + Int(frame.height))
    XCTAssertGreaterThan(contrastPixels(in: rep, x: columns, y: rows), 15, "the selected tab has no label")
  }

  /// The selected tab's glass capsule is drawn as a flat one; without it no tab looked selected.
  func testTheSelectedTabIsMarked() throws {
    guard #available(macOS 27, *) else { throw XCTSkip("the tabs picker style is macOS 27") }
    let window = SnapshotWindow.hosting(
      TabsFixture(), contentSize: NSSize(width: 420, height: 160), scale: 1, appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    settle(window)
    let rep = try capture(window)
    let frameView = try XCTUnwrap(window.contentView?.superview)
    let control = try XCTUnwrap(MaterialFlattening.descendants(of: frameView).first { $0 is NSSegmentedControl })
    let frame = control.convert(control.bounds, to: nil)
    let top = rep.pixelsHigh - Int(frame.maxY)
    let rows = top..<(top + Int(frame.height))
    let third = frame.width / 3
    let selected = medianBrightness(in: rep, x: Int(frame.minX)..<Int(frame.minX + third), y: rows)
    let unselected = medianBrightness(in: rep, x: Int(frame.minX + third)..<Int(frame.minX + 2 * third), y: rows)
    XCTAssertGreaterThan(abs(selected - unselected), 0.03, "the selected tab looks like the others")
  }

  /// A `.glassProminent` toolbar button masks its glass with a `destIn` layer; `cacheDisplay` applied
  /// that to the whole drawing, so the window came out blank but for the button (found by lane-proto).
  func testAGlassProminentButtonLeavesTheWindowDrawn() throws {
    guard #available(macOS 26, *) else { throw XCTSkip("glass buttons are macOS 26") }
    let window = SnapshotWindow.hosting(
      ProminentToolbarFixture(), contentSize: NSSize(width: 700, height: 400), scale: 1,
      appearance: NSAppearance(named: .aqua))
    defer { window.close() }
    settle(window)
    let rep = try capture(window)
    // The detail's text, well below the toolbar and right of the sidebar.
    XCTAssertGreaterThan(darkPixels(in: rep, x: 250..<600, y: 150..<250), 20, "the window came out blank")
  }

  // MARK: - Helpers

  private func medianBrightness(in rep: NSBitmapImageRep, x: Range<Int>, y: Range<Int>) -> CGFloat {
    var values: [CGFloat] = []
    for column in x where column >= 0 && column < rep.pixelsWide {
      for row in y where row >= 0 && row < rep.pixelsHigh {
        if let color = rep.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) { values.append(color.brightnessComponent) }
      }
    }
    return values.isEmpty ? 0 : values.sorted()[values.count / 2]
  }

  /// Pixels (every one) that stand out from the region's median brightness: text, not a flat fill.
  private func contrastPixels(in rep: NSBitmapImageRep, x: Range<Int>, y: Range<Int>) -> Int {
    var values: [CGFloat] = []
    for column in x where column >= 0 && column < rep.pixelsWide {
      for row in y where row >= 0 && row < rep.pixelsHigh {
        if let color = rep.colorAt(x: column, y: row)?.usingColorSpace(.sRGB) { values.append(color.brightnessComponent) }
      }
    }
    guard !values.isEmpty else { return 0 }
    let median = values.sorted()[values.count / 2]
    return values.filter { abs($0 - median) > 0.3 }.count
  }

  private func sidebarWidth(_ window: SnapshotWindow) -> CGFloat {
    guard let frameView = window.contentView?.superview else { return 0 }
    let splitViews = MaterialFlattening.descendants(of: frameView).compactMap { $0 as? NSSplitView }
    return splitViews.first?.arrangedSubviews.first?.frame.width ?? 0
  }

  /// Pixels (sampled every other one) darker than mid-gray; `y` counts from the top.
  private func darkPixels(in rep: NSBitmapImageRep, x: Range<Int>, y: Range<Int>) -> Int {
    count(in: rep, x: x, y: y) { $0.brightnessComponent < 0.5 && $0.alphaComponent > 0.5 }
  }

  private func blackPixels(in rep: NSBitmapImageRep, x: Range<Int>, y: Range<Int>) -> Int {
    count(in: rep, x: x, y: y) { $0.brightnessComponent < 0.05 && $0.alphaComponent > 0.9 }
  }

  private func count(in rep: NSBitmapImageRep, x: Range<Int>, y: Range<Int>, _ matches: (NSColor) -> Bool) -> Int {
    var total = 0
    for column in stride(from: x.lowerBound, to: min(x.upperBound, rep.pixelsWide), by: 2) {
      for row in stride(from: y.lowerBound, to: min(y.upperBound, rep.pixelsHigh), by: 2) {
        if let color = rep.colorAt(x: column, y: row)?.usingColorSpace(.sRGB), matches(color) { total += 1 }
      }
    }
    return total
  }
}

/// A split view whose toolbar has one glass-prominent button, like a "New Session" button.
@available(macOS 26, *)
private struct ProminentToolbarFixture: View {
  var body: some View {
    NavigationSplitView {
      List { Text("alpha") }
    } detail: {
      Text("Detail text here").font(.title)
    }
    .navigationTitle("Prominent")
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button("New Session") {}
          .buttonStyle(.glassProminent)
      }
    }
  }
}

/// A tabs-style picker with its first tab selected.
@available(macOS 27, *)
private struct TabsFixture: View {
  @State private var selection = 0

  var body: some View {
    Picker("Mode", selection: $selection) {
      Text("Alpha").tag(0)
      Text("Beta").tag(1)
      Text("Gamma").tag(2)
    }
    .pickerStyle(.tabs)
    .labelsHidden()
    .fixedSize()
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Paints itself green in `draw(_:)`, like the terminal paints its text.
private final class Painter: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    wantsLayer = true
  }

  required init?(coder: NSCoder) { nil }

  override func draw(_ dirtyRect: NSRect) {
    NSColor.green.setFill()
    bounds.insetBy(dx: 10, dy: 10).fill()
  }
}

/// A sidebar list with a selected row, the way CommandOS's projects sidebar is built.
private struct SidebarFixture: View {
  @State private var selection: String? = "alpha"

  var body: some View {
    NavigationSplitView {
      List(selection: $selection) {
        Section("Projects") {
          ForEach(["alpha", "beta", "gamma", "delta"], id: \.self) { name in
            Label(name, systemImage: "folder").tag(name)
          }
        }
      }
      .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 240)
    } detail: {
      Text("Detail")
    }
    .navigationTitle("Fixture")
  }
}
