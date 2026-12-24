import FileWorkspaceCore
import Foundation
import XCTest

@testable import ProjectMoveCore

/// MV2's defaults part, pure: each stored path in a moved folder rewritten by `ProjectMove.rewrite`, in the
/// App's own forms (FileWorkspaceCore's `RememberedTabs` for the tabs), and the same text from the same values.
final class ProjectMoveAppDefaultsTests: XCTestCase {
  private var fixture: MoveFixture!

  static let keys = [
    ProjectMoveAppDefault(key: "recents", form: .pathList, holdsProjects: true),
    ProjectMoveAppDefault(key: "last", form: .path, holdsProjects: true),
    ProjectMoveAppDefault(key: "tabs", form: .tabLists, holdsProjects: false),
  ]

  override func setUpWithError() throws { fixture = try MoveFixture() }
  override func tearDown() { fixture.remove() }

  private var old: String { fixture.oldRoot.path }
  private var new: String { fixture.newRoot.path }
  private var lanes: String { fixture.lanes.path }

  private func plan(_ stored: [String: Any]) throws -> ProjectMoveDefaults {
    ProjectMoveAppDefaults.plan(try fixture.move(), keys: Self.keys, stored: { stored[$0] })
  }

  private func tabs(_ lists: [String: RememberedTabs]) -> Data { RememberedTabs.encode(lists)! }

  private func change(_ defaults: ProjectMoveDefaults, _ key: String) -> ProjectMoveDefaultsChange? {
    defaults.changes.first { $0.key == key }
  }

  /// ⟲ (mutant: the recents left as they are) Each recent project in a moved folder gets its new path, in place;
  /// one elsewhere, or in the lanes' folder, keeps its own.
  func testTheRecentsAreRewrittenInPlace() throws {
    let other = "/private/tmp/elsewhere/app"
    let recents = [old + "/App", other, lanes + "/x-wt", fixture.worktrees.path + "/fix-1"]
    let result = try plan(["recents": recents])
    let after = try XCTUnwrap(change(result, "recents")?.after)
    XCTAssertEqual(
      ProjectMoveAppDefaults.value(of: after, form: .pathList) as? [String],
      [new + "/App", other, lanes + "/x-wt", fixture.newWorktrees.path + "/fix-1"])
    XCTAssertEqual(change(result, "recents")?.before, ProjectMoveAppDefaults.text(of: recents, form: .pathList))
    XCTAssertEqual(result.projectPaths, recents)
  }

  /// ⟲ (mutant: no merge of two spellings) Two stored spellings of one folder become one recent: the first kept.
  func testTwoSpellingsOfOneFolderBecomeOneRecent() throws {
    let upper = old
    let lower = fixture.parent.path + "/COMMAND-OS"
    let result = try plan(["recents": [upper, "/private/tmp/b", lower]])
    let after = try XCTUnwrap(change(result, "recents")?.after)
    XCTAssertEqual(ProjectMoveAppDefaults.value(of: after, form: .pathList) as? [String], [new, "/private/tmp/b"])
  }

  func testTheLastProjectIsRewritten() throws {
    let result = try plan(["last": old])
    XCTAssertEqual(change(result, "last"), ProjectMoveDefaultsChange(key: "last", before: old, after: new))
    XCTAssertEqual(result.projectPaths, [old])
  }

  /// ⟲ (mutant: the tab lists' keys kept, or their paths) Each tab list moves to its project's new path, with its
  /// tabs and its active tab in the new folder; a list elsewhere is kept as it is.
  func testTheTabListsAreRewritten() throws {
    let elsewhere = RememberedTabs(paths: ["/private/tmp/e/a.swift"], activePath: nil)
    let stored = tabs([
      old: RememberedTabs(paths: [old + "/a.swift", "/private/tmp/e/b.md"], activePath: old + "/a.swift"),
      "/private/tmp/e": elsewhere,
    ])
    let result = try plan(["tabs": stored])
    let after = try XCTUnwrap(change(result, "tabs")?.after)
    let lists = RememberedTabs.decode(ProjectMoveAppDefaults.value(of: after, form: .tabLists) as? Data)
    XCTAssertEqual(lists, [
      new: RememberedTabs(paths: [new + "/a.swift", "/private/tmp/e/b.md"], activePath: new + "/a.swift"),
      "/private/tmp/e": elsewhere,
    ])
    XCTAssertEqual(change(result, "tabs")?.before, String(decoding: stored, as: UTF8.self))
    XCTAssertEqual(result.projectPaths, [], "the tab lists' projects are not counted as stored projects")
  }

  /// ⟲ (mutant: the old key that sorts first keeps its list) Two spellings of one folder, each with a tab list: the
  /// list of the spelling the recents keep (the first one in them) is kept, though the other spelling sorts first.
  func testTheTabListOfTheRecentsSpellingIsKept() throws {
    let upper = fixture.parent.path + "/COMMAND-OS"
    let lists = [
      old: RememberedTabs(paths: [old + "/kept.swift"], activePath: nil),
      upper: RememberedTabs(paths: [upper + "/dropped.swift"], activePath: nil),
    ]
    XCTAssertLessThan(upper, old, "the other spelling sorts first")
    let result = try plan(["recents": ["/private/tmp/a", old, upper], "tabs": tabs(lists)])
    let after = try XCTUnwrap(change(result, "tabs")?.after)
    XCTAssertEqual(
      RememberedTabs.decode(ProjectMoveAppDefaults.value(of: after, form: .tabLists) as? Data),
      [new: RememberedTabs(paths: [new + "/kept.swift"], activePath: nil)])
  }

  /// ⟲ (mutant: the encoder's sorted keys dropped) The tab lists' text after the rewrite is the same for the same
  /// values in any process: JSON with sorted keys (the plan's hash covers it, so `--go` must make it again).
  func testTheTabListsTextIsSorted() throws {
    let names = ["f", "c", "a", "e", "b", "d", "h", "g"]
    var lists: [String: RememberedTabs] = [old: RememberedTabs(paths: [old + "/x"], activePath: nil)]
    for name in names { lists["/private/tmp/\(name)"] = RememberedTabs(paths: [], activePath: nil) }
    let after = try XCTUnwrap(change(try plan(["tabs": tabs(lists)]), "tabs")?.after)
    let expected = "{" + (names.sorted().map { #""/private/tmp/\#($0)":{"paths":[]}"# }
      + [#""\#(new)":{"paths":["\#(new)/x"]}"#]).sorted().joined(separator: ",") + "}"
    XCTAssertEqual(after, expected)
  }

  /// Nothing in a moved folder, nothing to change; a value of another form, or tabs that can't be read, are left.
  func testNothingMovedOrUnreadableChangesNothing() throws {
    XCTAssertEqual(try plan([:]).changes, [])
    XCTAssertEqual(try plan(["recents": ["/private/tmp/a", lanes], "last": "/private/tmp/a"]).changes, [])
    XCTAssertEqual(try plan(["tabs": tabs(["/private/tmp/a": RememberedTabs(paths: ["/private/tmp/a/b"], activePath: nil)])]).changes, [])
    XCTAssertEqual(try plan(["recents": old, "last": [old], "tabs": Data("not json \(old)".utf8)]).changes, [])
  }

  /// The plan's defaults part in the core: the recents' projects are stored roots, the lanes' ones are left behind.
  func testTheProjectsFeedThePlan() throws {
    let result = try plan(["recents": [old, lanes + "/x-wt"], "last": old])
    let saved = try ProjectMovePlanner.plan(try fixture.move(), sources: fixture.sources, defaults: result)
    XCTAssertEqual(saved.defaults.map(\.key), ["last", "recents"])
    XCTAssertEqual(saved.leftBehind, [ProjectMoveLeftBehind(kind: .recentProject, project: lanes + "/x-wt")])
    XCTAssertEqual(saved.messageKeys.map(\.project), [old])
  }
}
