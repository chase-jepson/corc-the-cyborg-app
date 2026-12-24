import Foundation

/// One jump the editor is asked to make — Go to Line, a project-search result, a Find match: select
/// `range` (UTF-16 offsets) and scroll it into view. Each jump the model asks for has a new `serial`,
/// so a jump to the same range as the last one is made again, and a text view built later (a tab,
/// project or theme switch) can tell a jump it must not repeat over the caret kept for it.
public struct EditorJump: Equatable, Sendable {
  public let range: Range<Int>
  public let serial: Int

  public init(range: Range<Int>, serial: Int) {
    self.range = range
    self.serial = serial
  }
}
