import AppKit
import CorcAsksCore
import OrchestrationCore
import SessionAllocation

/// PF1's confirm before a move to the other vendor (core-three §6 "Hand Off confirm"): it says what goes
/// there. A move within one vendor needs no confirm.
///
/// Where it shows (step 6 U2 #4, plan §4.4 R8): a sheet on the WORKSPACE window while that window shows and holds no
/// sheet, else an app-modal alert (`CorcConfirmPlacement`) — never on Corc's panel, which is key while Chase types to
/// Corc, and never on another window that happens to be key. One confirm at a time: a second ask while one is up runs
/// nothing (the asks' answered latch already refuses a second Hand Off from the bubble or the banner).
@MainActor
enum FailoverConfirm {
  /// A confirm is up.
  private static var isAsking = false
  /// A confirm is up: Corc's bubble says so on a second Hand Off (review-u2 R2-N1).
  static var isUp: Bool { isAsking }
  /// The ear of the one click that is opening a confirm now (`reporting(to:_:)`).
  private static var answerSink: ((Bool) -> Void)?

  static func ask(to provider: Provider, from current: Provider, targetName: String, then go: @escaping () -> Void) {
    let sink = answerSink
    answerSink = nil
    guard provider != current else {
      sink?(true)
      go()
      return
    }
    guard !isAsking else {
      sink?(false)
      return
    }
    isAsking = true
    let alert = NSAlert()
    alert.messageText = FailoverText.otherVendorConfirmTitle(to: targetName)
    alert.informativeText = FailoverText.otherVendorConfirm(to: provider)
    alert.addButton(withTitle: FailoverText.otherVendorConfirmButton)
    alert.addButton(withTitle: "Cancel")
    let finish: (NSApplication.ModalResponse) -> Void = { response in
      isAsking = false
      let isYes = response == .alertFirstButtonReturn
      // The ear hears first, so it can check the move's availability right before `go` does (review-u2 MUST-1).
      sink?(isYes)
      if isYes { go() }
    }
    let window = workspaceWindow()
    if let window, CorcConfirmPlacement.of(workspace: facts(window)) == .sheetOnWorkspaceWindow {
      alert.beginSheetModal(for: window, completionHandler: finish)
    } else {
      finish(alert.runModal())
    }
  }

  /// Runs `click` (one Hand Off) and tells `sink` how its confirm was answered, right before the move goes: true when
  /// it goes ahead (a move within one vendor, or Chase's yes), false on a no. Returns whether `click` reached a confirm at all; when
  /// it did not (the service refused before asking), `sink` is never told.
  static func reporting(to sink: @escaping (Bool) -> Void, _ click: () -> Void) -> Bool {
    answerSink = sink
    click()
    let isReached = answerSink == nil
    answerSink = nil
    return isReached
  }

  /// The workspace window, as Corc's asks find it (the grid's window); nil when it is closed or shows no grid.
  private static func workspaceWindow() -> NSWindow? {
    AppDelegate.appModel?.corc?.asks.workspaceWindow
  }

  private static func facts(_ window: NSWindow) -> CorcConfirmPlacement.Window {
    CorcConfirmPlacement.Window(
      isVisible: window.isVisible, isMiniaturized: window.isMiniaturized, hasSheet: window.attachedSheet != nil)
  }
}
