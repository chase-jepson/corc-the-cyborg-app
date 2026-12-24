import AppKit
import SwiftUI
import XCTest

@testable import SessionPaneCore

/// review-f1 M1 — a banner in a short cell pushed the header out of the cell, over the cell above, and
/// left the terminal 0 rows. The real stack (header, the §4–§6 banners, a terminal stand-in) is laid out
/// headless in windows never shown, at 142, 239 and 360 pt wide and from the minimum cell height up.
@MainActor
final class SessionCellStackLayoutTests: XCTestCase {
  /// The App's numbers today: a 20 pt header, two 16 pt terminal rows and a 2 pt border inset.
  private static let terminalKeep: CGFloat = 2 * 16 + 2
  private static let minimumHeight = SessionCellHeaderMetrics.height + terminalKeep
  private static let widths: [CGFloat] = [142, 239, 360]
  private static let heights: [CGFloat] = [minimumHeight, 80, 120, 200]

  private static let banners: [SessionCellBannerContent] = [
    .init(
      text: "Context 72% — a fresh session takes over at the next pause (not before 3:12 PM).", tone: .info,
      buttons: ["Rotate Now", "Not Now"]),
    .init(text: "Context 91% — rotating at the next pause.", tone: .warning, buttons: ["Rotate Now"]),
    .init(text: "Waiting for 1 background process.", tone: .info, buttons: ["Rotate Anyway", "Cancel"]),
    .init(
      text: "Rotation didn't finish: the fresh session didn't confirm the handoff in 5 min. This session keeps working.",
      tone: .problem, buttons: ["Try Again", "Show Details"]),
    .init(text: "Automation paused: Claude updated to 2.1.294.", tone: .warning, buttons: ["Allow on This Version"]),
    .init(
      text: "Claude 5-hour limit reached. Claude should continue on its own at 3:10 PM.", tone: .warning,
      buttons: [SessionCellBannerButton("Hand Off to Codex Now", unavailableReason: "Not available yet."), "Do Nothing"]),
    .init(
      text: "Context is full. This session can't take more input — start a fresh session, or run /compact in the pane yourself.",
      tone: .problem, buttons: ["Start Fresh Session", "Show Handoff"]),
    .init(
      text: "Input is locked while this session hands off to a fresh one. Your keys go nowhere until it finishes.",
      tone: .info, buttons: []),
  ]

  private final class Measured {
    var header: CGRect?
    var banner: CGRect?
    var terminal: CGRect?
    var form: SessionCellBannerForm?
  }

  private func stack(_ banner: SessionCellBannerContent?, terminal: some View) -> some View {
    SessionCellStack(
      banner: banner, minimumHeight: Self.minimumHeight, terminalKeepHeight: Self.terminalKeep, onBannerButton: { _ in }
    ) {
      SessionCellHeader(
        label: "claude·personal·opus 2", elapsed: "1h 23m", status: .working, statusColor: .green, isComposing: false,
        branch: nil, branchHelp: "", hasBranchMenu: false, showsPaneButtons: true, isMaximized: false,
        relaunchHelp: "", onRelaunch: {}, onToggleMaximize: {}, onClose: {}
      ) {
        EmptyView()
      }
    } terminal: {
      terminal
    }
  }

  /// Lays the stack out `size` large, then reads the header's, banner's and terminal's frames in cell
  /// coordinates and the banner's form.
  private func measure(_ view: some View, size: CGSize) -> Measured {
    _ = NSApplication.shared
    let measured = Measured()
    let root = view
      .frame(width: size.width, height: size.height)
      .overlayPreferenceValue(SessionCellStackHeaderBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let frame = anchor.map { proxy[$0] }
          Color.clear.onAppear { measured.header = frame }.onChange(of: frame) { _, new in measured.header = new }
        }
      }
      .overlayPreferenceValue(SessionCellStackBannerBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let frame = anchor.map { proxy[$0] }
          Color.clear.onAppear { measured.banner = frame }.onChange(of: frame) { _, new in measured.banner = new }
        }
      }
      .overlayPreferenceValue(SessionCellStackTerminalBoundsKey.self) { anchor in
        GeometryReader { proxy in
          let frame = anchor.map { proxy[$0] }
          Color.clear.onAppear { measured.terminal = frame }.onChange(of: frame) { _, new in measured.terminal = new }
        }
      }
      .onPreferenceChange(SessionCellBannerFormKey.self) { form in measured.form = form }
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: size.width, height: size.height), styleMask: .borderless,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: root)
    window.contentView = host
    host.frame = NSRect(origin: .zero, size: size)
    for _ in 0..<3 {
      host.layoutSubtreeIfNeeded()
      // Turns for the measured heights to land and the form to settle.
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    return measured
  }

  /// ⟲ For every banner, width and height from the minimum up: the header sits at the cell's top, the
  /// banner ends inside the cell, and the terminal keeps its two rows — or the banner shows compact.
  func testTheHeaderStaysAtTheTopAndTheTerminalKeepsTwoRowsOrTheBannerIsCompact() throws {
    for width in Self.widths {
      for height in Self.heights {
        for banner in Self.banners {
          let size = CGSize(width: width, height: height)
          let measured = measure(stack(banner, terminal: Color.black), size: size)
          let place = "\(Int(width))×\(Int(height)) pt, \"\(banner.text.prefix(24))…\""
          let header = try XCTUnwrap(measured.header, "no header at \(place)")
          let shown = try XCTUnwrap(measured.banner, "no banner at \(place)")
          let terminal = try XCTUnwrap(measured.terminal, "no terminal at \(place)")
          XCTAssertEqual(header.minY, 0, accuracy: 0.5, "the header moved at \(place)")
          XCTAssertLessThanOrEqual(shown.maxY, height + 0.5, "the banner ends past the cell at \(place)")
          XCTAssert(
            terminal.height >= Self.terminalKeep - 0.5 || measured.form == .compact,
            "the terminal has \(terminal.height) pt and the banner is \(String(describing: measured.form)) at \(place)")
        }
      }
    }
  }

  /// The guard above is live: a tall cell shows every banner in full, beside a terminal of two rows or more.
  func testATallCellShowsTheFullBanner() throws {
    for banner in Self.banners {
      let measured = measure(stack(banner, terminal: Color.black), size: CGSize(width: 360, height: 300))
      XCTAssertEqual(measured.form, .full, "\(banner.text.prefix(24))…")
      XCTAssertGreaterThanOrEqual(try XCTUnwrap(measured.terminal).height, Self.terminalKeep)
    }
  }

  /// ⟲ A cell whose content cannot fit (here a header stand-in taller than the cell, over a compact
  /// banner) keeps that content's top at the cell's top and draws nothing below the cell: the stack is
  /// top-aligned in the cell's frame and clipped to it AFTER that frame.
  func testContentThatCannotFitStaysAtTheTopAndDrawsNothingOutsideTheCell() throws {
    let cell = CGSize(width: 142, height: Self.minimumHeight)
    let below: CGFloat = 40
    let tallHeader = Color(red: 1, green: 0, blue: 1).frame(height: cell.height + 6)
    let view = SessionCellStack(
      banner: Self.banners[0], minimumHeight: Self.minimumHeight, terminalKeepHeight: Self.terminalKeep,
      onBannerButton: { _ in }
    ) {
      tallHeader
    } terminal: {
      Color.black
    }
    XCTAssertEqual(try XCTUnwrap(measure(view, size: cell).header).minY, 0, accuracy: 0.5, "the content moved up")
    // The cell at the top of a white window; any magenta under it is the header drawn past the cell.
    let window = ZStack(alignment: .top) {
      Color.white
      view.frame(width: cell.width, height: cell.height)
    }
    let pixels = try render(window, size: CGSize(width: cell.width, height: cell.height + below))
    let spilled = pixels[Int(cell.height + 1)...].flatMap { $0 }.filter { $0.isMagenta }.count
    XCTAssertEqual(spilled, 0, "\(spilled) magenta pixels below the cell")
    let inside = pixels[..<Int(cell.height)].flatMap { $0 }.filter { $0.isMagenta }.count
    XCTAssertGreaterThan(inside, 0, "the stand-in header never drew: the check sees nothing")
  }

  /// The stack lays out an AppKit view as its terminal (SwiftUI's clip once crashed AppKit around a split's
  /// hosted content): it keeps the cell's bounds, with and without a banner.
  func testAnAppKitTerminalLaysOutInsideTheCell() throws {
    for banner in [nil, Self.banners[0]] {
      for height in Self.heights {
        let measured = measure(stack(banner, terminal: TerminalStandIn()), size: CGSize(width: 239, height: height))
        let terminal = try XCTUnwrap(measured.terminal)
        XCTAssertEqual(try XCTUnwrap(measured.header).minY, 0, accuracy: 0.5)
        XCTAssertLessThanOrEqual(terminal.maxY, height + 0.5, "at \(height) pt")
      }
    }
  }

  // MARK: Helpers

  private struct Pixel {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    /// sRGB magenta comes back near (233, 61, 255) through the display's color space.
    var isMagenta: Bool { red > 200 && green < 120 && blue > 200 }
  }

  /// Draws `view` off screen at 1x and returns its pixels, rows top to bottom: one row per point, so a
  /// row index is a y in points. The bitmap is made at 1x here, not by AppKit, because a window on no
  /// screen takes the main display's backing scale (2x on a Retina or a HiDPI screen-sharing display),
  /// and AppKit's own caching bitmap follows it.
  private func render(_ view: some View, size: CGSize) throws -> [[Pixel]] {
    _ = NSApplication.shared
    let frame = NSRect(origin: .zero, size: size)
    let window = NSWindow(
      contentRect: frame.offsetBy(dx: -10_000, dy: -10_000), styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    host.frame = frame
    window.contentView = host
    for _ in 0..<3 {
      host.layoutSubtreeIfNeeded()
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    let rep = try XCTUnwrap(
      NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
        bitsPerPixel: 0))
    rep.size = size
    host.cacheDisplay(in: frame, to: rep)
    return (0..<rep.pixelsHigh).map { y in
      (0..<rep.pixelsWide).map { x in
        let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
        return Pixel(
          red: UInt8((color?.redComponent ?? 0) * 255), green: UInt8((color?.greenComponent ?? 0) * 255),
          blue: UInt8((color?.blueComponent ?? 0) * 255))
      }
    }
  }
}

/// An AppKit view that takes whatever size it is offered, as the App's terminal host does.
private struct TerminalStandIn: NSViewRepresentable {
  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    view.wantsLayer = true
    view.layer?.backgroundColor = NSColor.black.cgColor
    return view
  }

  func updateNSView(_ nsView: NSView, context: Context) {}

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
    CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
  }
}
