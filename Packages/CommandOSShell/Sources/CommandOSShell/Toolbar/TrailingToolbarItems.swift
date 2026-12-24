import SwiftUI

/// The window's trailing toolbar items behind a flexible space, which pins them to the trailing edge
/// in place of the system title (`WindowTitleMenu` hides it). Declare it on the root of a
/// `NavigationSplitView`'s DETAIL column, never in the window's root `.toolbar`; the detail's deeper
/// views add their items after these.
///
/// QA B3 (2026-09-30): after ⌘W and Window ▸ Corc the Cyborg, the trailing items sat beside the title, with
/// about 220 pt empty at the right edge of a 1280-pt window (at 1024 pt, Grid / Single went into the
/// overflow menu).
/// A close takes the split view's columns out of the toolbar and leaves the root's items; the reopen
/// adds the sidebar's items back (a flexible space, the sidebar button, the tracking separator) to the
/// toolbar that still holds the root's. SwiftUI then takes the root's flexible space for the sidebar's:
/// it moves the title after the sidebar button and adds no second flexible space, so none is left after
/// the title. Every root form a scene probe tried failed this way: `ToolbarSpacer(.flexible)`, a
/// `Spacer` item, both, and two spacers before a `Spacer` item, in the navigation or automatic placement.
/// A flexible space in the detail column leaves and comes back with its column, after the sidebar's
/// items, so it keeps its place. The items it pins must come from the detail too: a root item sits
/// before every detail item, so it would stay beside the title. (Measured in the real app's window
/// scene, closed and reopened, with the Window Server's ordering calls dropped so no window showed.)
public struct TrailingToolbarItems<Content: ToolbarContent>: ToolbarContent {
  private let content: Content

  public init(@ToolbarContentBuilder content: () -> Content) {
    self.content = content()
  }

  public var body: some ToolbarContent {
    // Before macOS 26 the system title stays, and it fills the width itself.
    if #available(macOS 26, *) {
      ToolbarSpacer(.flexible)
    }
    content
  }
}
