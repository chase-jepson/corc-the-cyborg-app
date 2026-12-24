import AgentSignalsCore
import Foundation
import SessionPaneCore

@testable import OrchestrationCore

/// cl5b: a fake Claude pane's lead region, as the App's view keeps it (`TerminalViewStore`'s coordinator and its
/// `ClaudeLeadRegionWatch`). Each look reads the pane's frames since the last look into the screen the fake draws
/// (`ClaudeBoxScreen.drew`) and folds that screen at the newest frame — this view draws every frame the moment it is
/// read, so it never lags the monitor — stamped with that frame's time on the monitor's clock. The owner's input and
/// CommandOS's injector writes are read as the App reads them (`LeadRegionInput`): one that may scroll ends the proof
/// of the flow's bottom.
final class FakeLeadRegion: @unchecked Sendable {
  private let lock = NSLock()
  private var watch = ClaudeLeadRegionWatch()
  private var cursor: UInt64?
  private var newest: (sequence: UInt64, at: Date)?

  /// The screen `box` draws for `pane` now, with its lead region: what the App's `screen(of:)` gives both verdict paths.
  func look(at pane: SessionPane, box: ClaudeBoxScreen) -> PaneScreen {
    lock.withLock {
      let (frames, _) = pane.scrollback.frames(after: cursor)
      let (nanos, now) = (PaneClock.nowNanos(), Date())
      for frame in frames {
        box.drew(frame.bytes)
        cursor = frame.sequence
        let age = nanos > frame.monotonicNanoseconds ? Double(nanos - frame.monotonicNanoseconds) / 1_000_000_000 : 0
        newest = (frame.sequence, now.addingTimeInterval(-age))
      }
      let shown = box.screen()
      guard let newest else { return shown }
      if !frames.isEmpty {
        watch = watch.looking(at: shown, session: pane.session.sessionID, fedThrough: newest.sequence, at: newest.at)
      }
      return shown.with(leadRegion: watch.snapshot)
    }
  }

  /// The owner's write `bytes` of `kind` went to the pane now: noted as the App's tap notes it.
  func ownerWrote(_ bytes: Data, kind: PaneInputKind) {
    guard let scroll = LeadRegionInput.scroll(bytes, kind: kind) else { return }
    lock.withLock { watch = watch.notingInput(scroll, at: Date()) }
  }

  /// CommandOS's injector wrote `bytes` into the pane now: noted as the App's injector notes it.
  func automationWrote(_ bytes: Data) {
    guard let scroll = LeadRegionInput.scroll(ofAutomationWrite: bytes) else { return }
    lock.withLock { watch = watch.notingInput(scroll, at: Date()) }
  }

  /// Whether the region's flow is known to sit at its bottom now, on the strict list (any version).
  var isAtBottom: Bool { lock.withLock { watch.snapshot?.isAtBottom(isScrollInputProven: false) ?? false } }
}
