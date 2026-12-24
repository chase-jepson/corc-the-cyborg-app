import Foundation

/// Loads a JSON fixture from `Fixtures/` next to this file (extracted by the scripts in `Tools/`).
enum Fixture {
  static func json(_ name: String) throws -> [String: Any] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appendingPathComponent("Fixtures").appendingPathComponent(name)
    let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
    guard let dictionary = object as? [String: Any] else { throw FixtureError.notAnObject(name) }
    return dictionary
  }

  enum FixtureError: Error {
    case notAnObject(String)
  }
}
