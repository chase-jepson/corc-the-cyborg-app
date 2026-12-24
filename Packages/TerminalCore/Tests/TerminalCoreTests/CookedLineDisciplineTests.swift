import Foundation
import XCTest

@testable import TerminalCore

/// A pane's shell runs on a cooked PTY; its line editor must know the input is UTF-8.
final class CookedLineDisciplineTests: XCTestCase {
  private func sttyFlags() throws -> [String] {
    let session = PTYSession(
      configuration: .init(
        harnessPath: "/bin/stty", arguments: ["-a"], lineDiscipline: .defaultCooked))
    try session.start()
    var output = Data()
    _ = try session.readAll(sink: { output.append($0.bytes) })
    return String(decoding: output, as: UTF8.self).split(whereSeparator: { $0.isWhitespace }).map(String.init)
  }

  func testTheCookedPTYHasIUTF8AndKeepsTheSystemDefaults() throws {
    let flags = try sttyFlags()
    XCTAssertTrue(flags.contains("iutf8"), "stty -a: \(flags)")
    for flag in ["icanon", "echo", "isig", "icrnl", "onlcr", "opost"] {
      XCTAssertTrue(flags.contains(flag), "\(flag) missing from stty -a: \(flags)")
    }
  }
}
