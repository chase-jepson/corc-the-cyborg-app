import Foundation
import XCTest

/// Themes plan A14.1: the toolbar, both sidebars and popovers are the system's in every theme — only the
/// forced appearance and the tint reach them. The app has no test target, so the rule is pinned in the
/// source of the views that live there: none of them may draw a theme color (a `ThemeRoleStyle` other
/// than the accent, which A14.4 lets sidebar icons take), a theme surface, or a theme modifier. Their
/// status colors use `SystemRoleStyle` (System's inks in every theme; pinned by pixels in
/// `NavigationLayerStyleTests`).
///
/// Toolbar items and popovers also live inside content files (the Sessions pane's Grid, Worktrees and
/// New Session; the workspace's Agents; the window's Waiting dot and Usage): in EVERY app file, the
/// code inside `.toolbar { }`, `.toolbarTitleMenu { }` and `.popover(…) { }`, and the body of each
/// `some ToolbarContent`, is checked the same way (review LOW 2). The content around them may be themed.
///
/// Not listed: `UsageAccountRow` — its bars follow the theme by owner default P11 (the usage "normal"
/// bar takes the theme's success color), in the Usage popover as they did in the old sidebar.
final class NavigationLayerSourceTests: XCTestCase {
  private static let appSources = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()  // ThemeCoreTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // ThemeCore
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // repository root
    .appendingPathComponent("App/Sources")

  /// The Git panel, whole: it is the sidebar's Git tab.
  private static let navigationFolders = ["Git"]
  private static let navigationFiles = [
    "WorkspaceSidebar.swift",  // the left sidebar
    "Files/FileTreeView.swift",  // its Files tab
    "Files/ProjectSearchView.swift",  // its Search tab
    "ProjectMenu.swift",  // the title's project menu and the toolbar's Waiting dot
    "Usage/UsageToolbarButton.swift",  // the toolbar's Usage button
    "Usage/UsageSidebarSection.swift",  // its popover
    "Playbooks/PlaybooksToolbarButton.swift",  // the toolbar's Playbooks button
    "Sessions/NewSessionForm.swift",  // the New Session popover
    "Orchestration/RelaunchAskView.swift",  // a Relaunch's popover (R23)
    "Help/HelpSidebar.swift",  // Help's sidebar
  ]

  /// Where a region of navigation-layer code starts inside any file. For `.popover(` the region is the
  /// trailing content closure after its arguments.
  private static let regionMarkers = [".toolbar {", ".toolbarTitleMenu {", ".popover(", "some ToolbarContent {"]

  /// Code that brings a named theme's colors in.
  private static let themeColorMarkers = [
    "ThemeRoleStyle(", "CockpitStyle.surface", "CockpitStyle.separator", "cockpitContentForeground(",
    "cockpitStrip(", "cockpitSheetBackground(", "cockpitFormBackground(", "themedRoot(", "cockpitTheme",
    ".roles.ink(",
  ]
  /// The one theme style the navigation layer may use (A14.4: sidebar icons take the tint).
  private static let allowed = ["ThemeRoleStyle(.accent)"]

  private func navigationLayerFiles() throws -> [URL] {
    let files = Self.navigationFiles.map { Self.appSources.appendingPathComponent($0) }
    let folders = try Self.navigationFolders.flatMap { folder in
      try FileManager.default.contentsOfDirectory(
        at: Self.appSources.appendingPathComponent(folder), includingPropertiesForKeys: nil
      ).filter { $0.pathExtension == "swift" }
    }
    return files + folders
  }

  func testEveryNavigationLayerFileIsWhereThisTestLooks() throws {
    for file in try navigationLayerFiles() {
      XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "\(file.lastPathComponent) moved; re-pin")
    }
    XCTAssertGreaterThan(try navigationLayerFiles().count, Self.navigationFiles.count, "no Git panel files found")
  }

  func testTheNavigationLayerDrawsNoThemeColor() throws {
    for file in try navigationLayerFiles() {
      let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
      assertNoThemeColor(in: Array(lines.enumerated()), file: file)
    }
  }

  /// Toolbar items and popovers built inside content files: only those regions are checked.
  func testToolbarAndPopoverRegionsDrawNoThemeColor() throws {
    let files = try FileManager.default.subpathsOfDirectory(atPath: Self.appSources.path)
      .filter { $0.hasSuffix(".swift") }
      .map { Self.appSources.appendingPathComponent($0) }
    var regionCount = 0
    for file in files {
      let source = try String(contentsOf: file, encoding: .utf8)
      let lines = source.components(separatedBy: "\n")
      for range in Self.navigationRegions(in: source) {
        regionCount += 1
        assertNoThemeColor(in: Array(lines.enumerated())[range], file: file)
      }
    }
    // The Sessions pane's, the workspace's and the window's toolbars, and the popovers, at least.
    XCTAssertGreaterThanOrEqual(regionCount, 8, "the regions moved or were renamed; re-pin")
  }

  private func assertNoThemeColor(
    in lines: some Sequence<(offset: Int, element: String)>, file: URL, line: UInt = #line
  ) {
    for (index, text) in lines {
      let code = text.trimmingCharacters(in: .whitespaces)
      if code.hasPrefix("//") { continue }
      let checked = Self.allowed.reduce(code) { $0.replacingOccurrences(of: $1, with: "") }
      for marker in Self.themeColorMarkers where checked.contains(marker) {
        XCTFail("\(file.lastPathComponent):\(index + 1) draws a theme color (\(marker)): \(code)", line: line)
      }
    }
  }

  /// The line ranges (0-based, inclusive) of the navigation-layer regions in `source`: from each
  /// region marker's opening brace to its matching closing brace.
  static func navigationRegions(in source: String) -> [ClosedRange<Int>] {
    let characters = Array(source)
    let lineStarts = [0] + characters.indices.filter { characters[$0] == "\n" }.map { $0 + 1 }
    func line(of index: Int) -> Int { (lineStarts.lastIndex { $0 <= index }) ?? 0 }
    func matching(_ open: Character, _ close: Character, from start: Int) -> Int? {
      var depth = 0
      for index in start..<characters.count {
        if characters[index] == open { depth += 1 }
        if characters[index] == close {
          depth -= 1
          if depth == 0 { return index }
        }
      }
      return nil
    }
    var regions: [ClosedRange<Int>] = []
    for marker in regionMarkers {
      var searchStart = source.startIndex
      while let found = source.range(of: marker, range: searchStart..<source.endIndex) {
        searchStart = found.upperBound
        var brace = source.distance(from: source.startIndex, to: found.upperBound) - 1
        if marker.hasSuffix("(") {
          // Past the arguments, then the trailing closure (if any) is the popover's content.
          guard let argumentsEnd = matching("(", ")", from: brace) else { continue }
          brace = argumentsEnd + 1
          while brace < characters.count, characters[brace] == " " { brace += 1 }
          guard brace < characters.count, characters[brace] == "{" else { continue }
        }
        guard let end = matching("{", "}", from: brace) else { continue }
        regions.append(line(of: brace)...line(of: end))
      }
    }
    return regions
  }
}
