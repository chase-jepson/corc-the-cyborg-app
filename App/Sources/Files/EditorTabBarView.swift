import AppKit
import CommandOSShell
import FileWorkspaceCore
import SwiftUI
import ThemeCoreSwiftUI

/// The strip of open editor tabs above the editor, and the editor's only header. Each tab shows its
/// filename and a close slot: the × while the pointer is over the tab, else an unsaved-changes dot,
/// else the × on the active tab (`EditorTabCloseSlot`). Selecting a tab activates it; closing a dirty
/// tab asks first (`TabClosePrompt`) so unsaved edits are never dropped silently. A tab whose file is
/// not on disk shows its name struck through, and says so in its tooltip and to VoiceOver.
struct EditorTabBarView: View {
  var model: FileWorkspaceViewModel

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 0) {
        ForEach(model.tabs.buffers, id: \.url) { buffer in
          EditorTab(model: model, url: buffer.url)
          Divider()
        }
      }
    }
    .frame(height: 32)
    .cockpitStrip()
  }
}

/// One tab. A tap picks it, so for VoiceOver and Full Keyboard Access it is one button element whose
/// default action activates it and whose Close action asks like the × does (Q25). Picking it hands
/// typing to its text, as Xcode and VS Code do (QA pass 6 BUG-3).
private struct EditorTab: View {
  var model: FileWorkspaceViewModel
  let url: URL
  @State private var isHovered = false

  /// The × and the dot share this square, so the tab is the same width whichever shows.
  private static let slotSide: CGFloat = 16

  var body: some View {
    let isActive = model.tabs.activeURL == url
    let isDirty = model.isDirty(url)
    let isNotOnDisk = model.isNotOnDisk(url)
    let slot = EditorTabCloseSlot.showing(isHovered: isHovered, isActive: isActive, isDirty: isDirty)
    HStack(spacing: 6) {
      Text(url.lastPathComponent)
        .lineLimit(1)
        .font(.callout)
        // A plain value, never a branch: the tab keeps its identity when its file goes or comes back.
        .strikethrough(isNotOnDisk)
      closeSlot(slot)
    }
    .padding(.horizontal, 10)
    .frame(maxHeight: .infinity)
    .background(isActive ? AnyShapeStyle(ThemeRoleStyle(.selectionTint)) : AnyShapeStyle(Color.clear))
    .contentShape(Rectangle())
    .onTapGesture { choose() }
    .onHover { isHovered = $0 }
    .help(isNotOnDisk ? "\(model.pathInProject(url)) — \(NotOnDiskText.tabState)" : model.pathInProject(url))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(url.lastPathComponent)
    .accessibilityValue(
      [isDirty ? "Unsaved changes" : nil, isNotOnDisk ? NotOnDiskText.tabState : nil]
        .compactMap { $0 }.joined(separator: ", "))
    .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    .accessibilityAction { choose() }
    // `requestClose`, never `close`: a tab with unsaved edits asks first (A5).
    .accessibilityAction(named: "Close") { model.requestClose(url) }
  }

  /// Shows the tab's file and gives its text keyboard focus once the editor is rebuilt: the old text
  /// view goes with the switch and left the window itself holding focus, so typed keys were dropped.
  private func choose() {
    model.activate(url)
    WorkspaceKeyboardFocus.returnFocus(after: .tabChosen) { model.hostWindow }
  }

  /// The dot and the × both stay in the tree and show by opacity, never by an `if`, so the slot keeps
  /// its width and the name never shifts under the pointer (wave-1 A4).
  private func closeSlot(_ slot: EditorTabCloseSlot) -> some View {
    ZStack {
      Circle()
        .fill(.secondary)
        .frame(width: 6, height: 6)
        .opacity(slot.showsUnsavedDot ? 1 : 0)
      Button {
        model.requestClose(url)
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 9, weight: .bold))
      }
      .buttonStyle(.borderless)
      .help("Close tab")
      .opacity(slot.showsCloseButton ? 1 : 0)
      // Hidden means unreachable too: no pointer, no Full Keyboard Access focus, no VoiceOver stop.
      .allowsHitTesting(slot.showsCloseButton)
      .disabled(!slot.showsCloseButton)
      .accessibilityHidden(!slot.showsCloseButton)
    }
    .frame(width: Self.slotSide, height: Self.slotSide)
  }
}

/// The close-tab prompt for a tab with unsaved edits: Save (Return), Don't Save (⌘D) or Cancel (Esc),
/// as the quit alert asks (`UnsavedChangesAlert`). The buttons, their keys and their order are
/// `TabCloseChoice.promptButtons` (tested in FileWorkspaceCore): the alert answers with a button's
/// position, so this builds the buttons from that list and reads the answer back from it. An `NSAlert`
/// rather than a SwiftUI dialog, so the three keys are certain; a sheet on the workspace window, so
/// the window's sheet tracking (`MainWindowSheets`) keeps project switches off while it shows. What
/// each answer does is `EditorTabs.answeringClosePrompt` (tested in FileWorkspaceCore).
@MainActor
enum TabClosePrompt {
  /// Asks about `url`, then calls `answer` once. Without a window it asks in an app-modal alert.
  static func ask(about url: URL, in window: NSWindow?, answer: @escaping @MainActor (TabCloseChoice) -> Void) {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = UnsavedChangesText.closeTabQuestion(for: url)
    alert.informativeText = UnsavedChangesText.changesLostNote
    for button in TabCloseChoice.promptButtons {
      PromptButtonKey.bind(button.key, to: alert.addButton(withTitle: button.title))
    }
    guard let window else { return answer(choice(for: alert.runModal())) }
    alert.beginSheetModal(for: window) { response in answer(choice(for: response)) }
  }

  /// `.alertFirstButtonReturn` answers for the first button added, the next value for the second, …
  private static func choice(for response: NSApplication.ModalResponse) -> TabCloseChoice {
    TabCloseChoice.forButton(at: response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue)
  }
}
