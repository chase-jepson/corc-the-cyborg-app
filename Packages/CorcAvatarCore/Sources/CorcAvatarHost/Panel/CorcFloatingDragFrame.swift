import AppKit

/// The window server can commit a native `performDrag` movement before NSPanel.frame catches up.
/// Only a bubble measurement during a floating drag needs that committed position.
@MainActor
public enum CorcFloatingDragFrame {
  public static func currentAvatarFrame(
    panel: NSWindow, content: CorcPanelContentView, duringFloatingMeasurementDrag: Bool
  ) -> CGRect {
    let appKitFrame = panel.frame
    guard duringFloatingMeasurementDrag else {
      return content.avatarScreenFrame(panelFrame: appKitFrame)
    }
    let committed = ownedWindowServerBounds(of: panel)
    let resolved = resolvedPanelFrame(
      appKitFrame: appKitFrame, windowServerBounds: committed,
      primaryScreenFrame: NSScreen.screens.first?.frame)
    return content.avatarScreenFrame(panelFrame: resolved)
  }

  /// WindowServer bounds use a top-left origin on the primary display. AppKit window frames use
  /// a bottom-left origin there; NSScreen.main can instead be whichever display has key focus.
  static func resolvedPanelFrame(
    appKitFrame: CGRect, windowServerBounds: CGRect?, primaryScreenFrame: CGRect?
  ) -> CGRect {
    guard let cg = windowServerBounds, let primary = primaryScreenFrame,
      valid(appKitFrame), valid(cg), valid(primary),
      abs(cg.width - appKitFrame.width) <= 0.5,
      abs(cg.height - appKitFrame.height) <= 0.5
    else { return appKitFrame }
    let converted = CGRect(
      x: primary.minX + cg.minX, y: primary.maxY - cg.maxY,
      width: cg.width, height: cg.height)
    return valid(converted) ? converted : appKitFrame
  }

  private static func valid(_ rect: CGRect) -> Bool {
    rect.minX.isFinite && rect.minY.isFinite && rect.width.isFinite && rect.height.isFinite
      && rect.width > 0 && rect.height > 0
  }

  private static func ownedWindowServerBounds(of panel: NSWindow) -> CGRect? {
    guard panel.windowNumber > 0,
      let rows = CGWindowListCopyWindowInfo([.optionOnScreenBelowWindow, .optionIncludingWindow], CGWindowID(panel.windowNumber)) as? [[String: Any]],
      let row = rows.first(where: {
        ($0[kCGWindowNumber as String] as? Int) == panel.windowNumber
          && ($0[kCGWindowOwnerPID as String] as? Int32) == getpid()
      }),
      let bounds = row[kCGWindowBounds as String] as? [String: Any]
    else { return nil }
    return CGRect(dictionaryRepresentation: bounds as CFDictionary)
  }
}
