import XCTest

@testable import SessionPaneCore

final class MenuBarMenuTests: XCTestCase {
  private func pane(_ title: String, _ kind: SessionPaneMetadata.Kind, waiting: Bool) -> MenuBarPane {
    MenuBarPane(id: UUID(), title: title, kind: kind, isWaiting: waiting)
  }

  private let fixedTail: [MenuBarMenuItem] = [.openCorc, .separator, .settings, .quit]

  func testNoWaitingPaneMeansNoWaitingSection() {
    let panes = [pane("Claude 1", .agent, waiting: false), pane("zsh", .shell, waiting: false)]
    XCTAssertEqual(
      MenuBarMenu.items(panes: panes, isCorcShown: true), [.toggleCorc(title: "Hide Corc")] + fixedTail)
    XCTAssertEqual(MenuBarMenu.items(panes: [], isCorcShown: true).count, 5)
  }

  func testWaitingAgentsAreListedWhateverTheProvider() {
    // Claude and Codex panes are both agents: each provider alone, and together.
    let claude = pane("Claude 1", .agent, waiting: true)
    let codex = pane("Codex 1", .agent, waiting: true)
    for panes in [[claude], [codex], [claude, codex]] {
      let expected = panes.map { MenuBarMenuItem.waitingPane(id: $0.id, title: $0.title) }
      XCTAssertEqual(
        MenuBarMenu.items(panes: panes, isCorcShown: true),
        expected + [.separator, .toggleCorc(title: "Hide Corc")] + fixedTail)
    }
  }

  func testAShellFlaggedWaitingIsNeverListed() {
    let shell = pane("zsh", .shell, waiting: true)
    let agent = pane("Claude 1", .agent, waiting: true)
    XCTAssertFalse(MenuBarMenu.items(panes: [shell], isCorcShown: true).contains(.waitingPane(id: shell.id, title: "zsh")))
    XCTAssertEqual(MenuBarMenu.items(panes: [shell], isCorcShown: true).count, 5)
    XCTAssertEqual(MenuBarMenu.assetName(for: [shell]), MenuBarMenu.plainAssetName)
    XCTAssertEqual(
      MenuBarMenu.items(panes: [shell, agent], isCorcShown: true).first, .waitingPane(id: agent.id, title: "Claude 1"))
  }

  func testShowOrHideFollowsTheShownState() {
    XCTAssertEqual(MenuBarMenu.items(panes: [], isCorcShown: true).first, .toggleCorc(title: "Hide Corc"))
    XCTAssertEqual(MenuBarMenu.items(panes: [], isCorcShown: false).first, .toggleCorc(title: "Show Corc"))
  }

  func testTheRowsKeepTheirOrderAndWords() {
    let items = MenuBarMenu.items(panes: [pane("Claude 1", .agent, waiting: true)], isCorcShown: false)
    XCTAssertEqual(
      items.map { $0.title },
      ["Claude 1", nil, "Show Corc", "Open Corc", nil, "Settings…", "Quit Corc"])
  }

  func testTheIconAssetChangesOnlyWhileAnAgentWaits() {
    let waiting = pane("A", .agent, waiting: true)
    let idle = pane("B", .agent, waiting: false)
    let shell = pane("zsh", .shell, waiting: true)
    XCTAssertEqual(MenuBarMenu.assetName(for: []), "CorcMenuBar")
    XCTAssertEqual(MenuBarMenu.assetName(for: [idle, shell]), "CorcMenuBar")
    XCTAssertEqual(MenuBarMenu.assetName(for: [waiting]), "CorcMenuBarWaiting")
    XCTAssertEqual(MenuBarMenu.assetName(for: [idle, waiting, shell]), "CorcMenuBarWaiting")
    XCTAssertNotEqual(MenuBarMenu.plainAssetName, MenuBarMenu.waitingAssetName)
  }
}
