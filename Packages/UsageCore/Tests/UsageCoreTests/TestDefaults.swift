import Foundation
import XCTest

// Kept byte-identical in SettingsCore, TerminalTheming and UsageCore (Tests/<P>Tests/TestDefaults.swift).

/// A `UserDefaults` suite for one test, kept in its own temporary folder. A plain suite name leaves a
/// plist in `~/Library/Preferences` that `removePersistentDomain` empties but never deletes; an
/// absolute-path name keeps the plist in the folder, and `remove()` deletes it.
struct TestDefaults {
  let defaults: UserDefaults
  private let suitePath: String
  private let folder: URL

  /// `name` labels the folder and the plist, e.g. the test class.
  init(_ name: String) throws {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(name).\(UUID().uuidString)", isDirectory: true)
    suitePath = folder.appendingPathComponent(name).path
    defaults = try XCTUnwrap(UserDefaults(suiteName: suitePath))
    // Last, so a failed init leaves no folder behind.
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  /// Empties the domain first: cfprefsd caches it and would serve the values again after the folder goes.
  /// A failure fails the test but does not throw, so the rest of a tearDown still runs.
  func remove(file: StaticString = #filePath, line: UInt = #line) {
    defaults.removePersistentDomain(forName: suitePath)
    do {
      try FileManager.default.removeItem(at: folder)
    } catch {
      XCTFail("Could not delete the test defaults folder: \(error)", file: file, line: line)
    }
  }
}
