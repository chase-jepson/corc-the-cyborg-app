import Foundation

/// The identity of the text view that shows one tab: its workspace and its file. `CodeEditorView`'s
/// coordinator keeps, for its whole life, the workspace it reports edits to and the text it put on
/// screen. So a text view must never pass to another file, nor to the same file in another project's
/// workspace: each project keeps its tabs (owner ruling 2026-10-01), so two projects — one inside the
/// other — can both have a file open, and a text view kept across the switch would show the first
/// project's text and send keystrokes to the first project's tab.
public struct EditorTextViewIdentity: Hashable, Sendable {
  public let workspace: ObjectIdentifier
  public let url: URL

  public init(workspace: AnyObject, url: URL) {
    self.workspace = ObjectIdentifier(workspace)
    self.url = url
  }
}
