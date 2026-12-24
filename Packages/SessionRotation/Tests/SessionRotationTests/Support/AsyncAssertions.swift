import XCTest

// XCTest's assertions take synchronous autoclosures; these take async ones, so a test can assert on an
// actor's state in one line.

func expectEqual<T: Equatable>(
  _ actual: @autoclosure () async throws -> T, _ expected: @autoclosure () async throws -> T,
  _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) async rethrows {
  let left = try await actual()
  let right = try await expected()
  XCTAssertEqual(left, right, message, file: file, line: line)
}

func expectTrue(
  _ value: @autoclosure () async throws -> Bool, _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) async rethrows {
  let result = try await value()
  XCTAssertTrue(result, message, file: file, line: line)
}

func expectNil<T>(
  _ value: @autoclosure () async throws -> T?, _ message: String = "", file: StaticString = #filePath, line: UInt = #line
) async rethrows {
  let result = try await value()
  XCTAssertNil(result, message, file: file, line: line)
}

func unwrap<T>(
  _ value: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line
) async throws -> T {
  let result = try await value()
  return try XCTUnwrap(result, file: file, line: line)
}
