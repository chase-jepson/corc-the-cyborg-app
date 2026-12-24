import AppKit
import XCTest

@testable import CorcAvatarHost

/// L4: the floating spot is saved only when the owner's drag ENDS. The interaction view reports the end once per
/// drag, when the mouse button is up, never for a click and never while docked. Headless: the window drag and the
/// button state are replaced.
@MainActor
final class CorcInteractionDragTests: XCTestCase {
  private var layer: CorcInteractionView!
  private var ends = 0
  private var buttonDownReads = 0
  private var buttonUpAfter = 0

  override func setUp() async throws {
    _ = NSApplication.shared
    layer = CorcInteractionView(frame: CGRect(x: 0, y: 0, width: 139, height: 100))
    ends = 0
    buttonDownReads = 0
    buttonUpAfter = 0
    layer.onDragEnd = { [unowned self] in ends += 1 }
    layer.dragWindow = { _, _ in }
    layer.isButtonDown = { [unowned self] in
      buttonDownReads += 1
      return buttonDownReads <= buttonUpAfter
    }
  }

  private func event(_ type: NSEvent.EventType, x: CGFloat) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.mouseEvent(
        with: type, location: CGPoint(x: x, y: 10), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
        eventNumber: 0, clickCount: 1, pressure: 1))
  }

  /// Runs the main run loop until `condition` holds or `seconds` pass.
  private func spin(upTo seconds: Double, until condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition(), Date() < deadline {
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
  }

  /// ⟲ A drag of the floating panel ends once, when the button is up, and not before.
  func testADragReportsItsEndOnceWhenTheButtonIsUp() throws {
    layer.allowsDrag = true
    buttonUpAfter = 3
    layer.mouseDown(with: try event(.leftMouseDown, x: 10))
    XCTAssertFalse(layer.isDragging, "a press is not a drag")
    layer.mouseDragged(with: try event(.leftMouseDragged, x: 30))
    XCTAssertEqual(ends, 0, "the button is still down")
    XCTAssertTrue(layer.isDragging, "the drag runs until the button is up")
    var draggingAtEnd: Bool?
    layer.onDragEnd = { [unowned self] in
      ends += 1
      draggingAtEnd = layer.isDragging
    }
    spin(upTo: 3) { ends > 0 }
    XCTAssertEqual(ends, 1)
    XCTAssertFalse(layer.isDragging)
    XCTAssertEqual(draggingAtEnd, false, "the drag is over when its end is reported")
    XCTAssertGreaterThan(buttonDownReads, buttonUpAfter, "the end waited for the button to come up")
    layer.mouseDragged(with: try event(.leftMouseDragged, x: 60))
    spin(upTo: 0.3) { false }
    XCTAssertEqual(ends, 1, "one drag, one end")
  }

  /// ⟲ A click is not a drag: no end, so no spot is saved.
  func testAClickReportsNoDragEnd() throws {
    layer.allowsDrag = true
    var clicks = 0
    layer.onClick = { clicks += 1 }
    layer.mouseDown(with: try event(.leftMouseDown, x: 10))
    layer.mouseUp(with: try event(.leftMouseUp, x: 11))
    spin(upTo: 0.3) { false }
    XCTAssertEqual(clicks, 1)
    XCTAssertEqual(ends, 0)
    XCTAssertFalse(layer.isDragging, "a click never drags")
  }

  /// Docked, a press that moves is neither a drag nor a click.
  func testDockedADragMovesNothingAndEndsNothing() throws {
    layer.allowsDrag = false
    var dragged = 0
    layer.dragWindow = { _, _ in dragged += 1 }
    layer.mouseDown(with: try event(.leftMouseDown, x: 10))
    layer.mouseDragged(with: try event(.leftMouseDragged, x: 40))
    spin(upTo: 0.3) { false }
    XCTAssertEqual(dragged, 0)
    XCTAssertEqual(ends, 0)
  }

  /// ⟲ D-L2: docked, a press that moved at least the drag threshold is not a click (it would open or close the
  /// question part); a press that moved less still is.
  func testDockedAPressThatMovesIsNotAClick() throws {
    layer.allowsDrag = false
    var clicks = 0
    layer.onClick = { clicks += 1 }
    layer.mouseDown(with: try event(.leftMouseDown, x: 10))
    layer.mouseDragged(with: try event(.leftMouseDragged, x: 10 + CorcInteractionView.dragThreshold))
    layer.mouseUp(with: try event(.leftMouseUp, x: 10 + CorcInteractionView.dragThreshold))
    XCTAssertEqual(clicks, 0, "a press that moved is not a click")
    XCTAssertFalse(layer.isDragging, "docked, nothing drags")
    layer.mouseDown(with: try event(.leftMouseDown, x: 10))
    layer.mouseDragged(with: try event(.leftMouseDragged, x: 11))
    layer.mouseUp(with: try event(.leftMouseUp, x: 11))
    XCTAssertEqual(clicks, 1, "a tremble under the threshold is still a click")
  }
}
