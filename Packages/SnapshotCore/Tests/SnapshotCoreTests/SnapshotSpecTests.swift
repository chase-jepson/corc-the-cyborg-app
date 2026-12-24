import Foundation
import XCTest

@testable import SnapshotCore

/// `spec.json` is typed by hand by later lanes: a mistake must fail loudly with the field's name, never
/// fall back to the standard set.
final class SnapshotSpecTests: XCTestCase {
  private func decode(_ json: String) throws -> SnapshotSpec {
    try SnapshotSpec.decode(from: Data(json.utf8))
  }

  private func assertRefused(_ json: String, mentioning parts: [String], file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertThrowsError(try decode(json), file: file, line: line) { error in
      let message = String(describing: error)
      for part in parts {
        XCTAssertTrue(message.contains(part), "\"\(message)\" does not mention \"\(part)\"", file: file, line: line)
      }
    }
  }

  func testTheStandardSpecIsValid() throws {
    try SnapshotSpec.standard.validate()
  }

  func testAnEmptyObjectIsTheStandardSpec() throws {
    XCTAssertEqual(try decode("{}"), .standard)
  }

  func testAMissingFieldKeepsTheStandardValue() throws {
    let spec = try decode(#"{"appearances": ["dark"], "fixture": {"projects": ["solo"]}}"#)
    XCTAssertEqual(spec.appearances, [.dark])
    XCTAssertEqual(spec.fixture.projects, ["solo"])
    XCTAssertEqual(spec.fixture.panes, SnapshotSpec.standard.fixture.panes)
    XCTAssertEqual(spec.fixture.openFile, SnapshotSpec.standard.fixture.openFile)
    XCTAssertEqual(spec.surfaces, SnapshotSpec.standard.surfaces)
    XCTAssertEqual(spec.workspaceSizes, SnapshotSpec.standard.workspaceSizes)
  }

  func testAnUnknownKeyIsRefusedByName() {
    assertRefused(#"{"surface": ["workspace"]}"#, mentioning: ["unknown key", "\"surface\"", "surfaces"])
    assertRefused(#"{"fixture": {"project": ["a"]}}"#, mentioning: ["fixture", "\"project\""])
    assertRefused(#"{"fixture": {"panes": [{"script": "x", "command": "y"}]}}"#, mentioning: ["\"command\""])
  }

  func testAnUnknownSurfaceListsTheKnownOnes() {
    assertRefused(#"{"surfaces": ["settings"]}"#, mentioning: ["unknown surface \"settings\"", "settings.general"])
    assertRefused(#"{"appearances": ["sepia"]}"#, mentioning: ["unknown appearance \"sepia\""])
  }

  func testSurfacesMustBeListedOnce() {
    assertRefused(#"{"surfaces": []}"#, mentioning: ["surfaces"])
    assertRefused(#"{"surfaces": ["help", "help"]}"#, mentioning: ["twice"])
    assertRefused(#"{"appearances": []}"#, mentioning: ["appearances"])
  }

  func testSizesAreWidthByHeight() throws {
    XCTAssertEqual(try decode(#"{"workspaceSizes": ["1440x900"]}"#).workspaceSizes, [SnapshotSize(width: 1440, height: 900)])
    for bad in ["1440 x 900", "1440x", "x900", "1440x900x2", "+1440x900", "1440X900"] {
      assertRefused(#"{"workspaceSizes": ["\#(bad)"]}"#, mentioning: ["workspaceSizes", "1280x820"])
    }
  }

  func testSizesMustBeUsable() {
    assertRefused(#"{"workspaceSizes": ["300x200"]}"#, mentioning: ["300x200", "outside"])
    assertRefused(#"{"workspaceSizes": ["1280x820", "1280x820"]}"#, mentioning: ["twice"])
    assertRefused(#"{"workspaceSizes": []}"#, mentioning: ["workspaceSizes"])
  }

  func testTheWorkspaceIsTheOnlySurfaceThatNeedsASize() throws {
    let spec = try decode(#"{"surfaces": ["help"], "workspaceSizes": []}"#)
    XCTAssertEqual(spec.workspaceSizes, [])
  }

  func testNumbersStayInRange() {
    assertRefused(#"{"scale": 3}"#, mentioning: ["scale"])
    assertRefused(#"{"settleSeconds": -1}"#, mentioning: ["settleSeconds"])
    assertRefused(#"{"settleSeconds": 31}"#, mentioning: ["settleSeconds"])
    assertRefused(#"{"timeoutSeconds": 5}"#, mentioning: ["timeoutSeconds"])
    assertRefused(#"{"scale": "2"}"#, mentioning: ["scale", "expected"])
  }

  func testDefaultsKeepTheirJSONType() throws {
    let spec = try decode(#"{"defaults": {"a": true, "b": 3, "c": 1.5, "d": "agent", "e": ["x", "y"]}}"#)
    XCTAssertEqual(
      spec.defaults,
      ["a": .bool(true), "b": .int(3), "c": .double(1.5), "d": .string("agent"), "e": .strings(["x", "y"])])
  }

  func testADefaultMustBeAPlainValue() {
    assertRefused(#"{"defaults": {"a": null}}"#, mentioning: ["defaults"])
    assertRefused(#"{"defaults": {"a": {"b": 1}}}"#, mentioning: ["defaults", "array of strings"])
    assertRefused(#"{"defaults": {"": 1}}"#, mentioning: ["empty key"])
  }

  func testProjectNamesArePlainFolderNames() throws {
    XCTAssertEqual(try decode(#"{"fixture": {"projects": ["api-server", "v2.app_1"]}}"#).fixture.projects, ["api-server", "v2.app_1"])
    for bad in ["../escape", "a/b", ".hidden", "", "-flag", "caf\u{e9}"] {
      assertRefused(#"{"fixture": {"projects": ["\#(bad)"]}}"#, mentioning: ["fixture.projects"])
    }
    assertRefused(#"{"fixture": {"projects": []}}"#, mentioning: ["fixture.projects"])
    assertRefused(#"{"fixture": {"projects": ["a", "a"]}}"#, mentioning: ["twice"])
  }

  func testTheOpenFileStaysInsideTheProject() throws {
    XCTAssertNil(try decode(#"{"fixture": {"openFile": null}}"#).fixture.openFile)
    XCTAssertEqual(try decode(#"{"fixture": {"openFile": "README.md"}}"#).fixture.openFile, "README.md")
    for bad in ["../outside.txt", "/etc/hosts", "Sources//Demo", ""] {
      assertRefused(#"{"fixture": {"openFile": "\#(bad)"}}"#, mentioning: ["fixture.openFile"])
    }
  }

  func testAPaneNeedsOnlyAScript() throws {
    let panes = try decode(#"{"fixture": {"panes": [{"script": "run ls"}, {"kind": "agent", "script": "echo hi"}]}}"#)
      .fixture.panes
    XCTAssertEqual(
      panes,
      [
        SnapshotPaneSpec(kind: .shell, label: "zsh", script: "run ls"),
        SnapshotPaneSpec(kind: .agent, label: "agent", script: "echo hi"),
      ])
  }

  func testAPaneCanRunInAnotherFixtureProject() throws {
    let panes = try decode(
      #"{"fixture": {"projects": ["a", "b"], "panes": [{"script": "ls", "project": "b"}, {"script": "ls"}]}}"#
    ).fixture.panes
    XCTAssertEqual(panes.map(\.project), ["b", nil])
  }

  func testAPaneProjectMustBeAFixtureProject() {
    assertRefused(
      #"{"fixture": {"projects": ["a", "b"], "panes": [{"script": "ls", "project": "c"}]}}"#,
      mentioning: ["fixture.panes", "\"c\""])
  }

  func testAPaneMustBeUsable() {
    assertRefused(#"{"fixture": {"panes": [{"label": "zsh"}]}}"#, mentioning: ["script"])
    assertRefused(#"{"fixture": {"panes": [{"script": "  "}]}}"#, mentioning: ["script is empty"])
    assertRefused(#"{"fixture": {"panes": [{"label": " ", "script": "ls"}]}}"#, mentioning: ["label"])
    assertRefused(#"{"fixture": {"panes": [{"kind": "claude", "script": "ls"}]}}"#, mentioning: ["unknown pane kind"])
  }

  func testNotJSONIsRefused() {
    assertRefused("surfaces: workspace", mentioning: ["not valid JSON"])
    assertRefused("[]", mentioning: ["expected"])
  }
}
