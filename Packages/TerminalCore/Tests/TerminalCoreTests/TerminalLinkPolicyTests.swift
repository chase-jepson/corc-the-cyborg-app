import XCTest

@testable import TerminalCore

final class TerminalLinkPolicyTests: XCTestCase {
  func testAcceptsWebLinks() {
    for raw in [
      "https://example.com", "http://example.com", "HTTPS://Example.com/a", "HtTp://example.com",
      "https://example.com:8443/path/x?q=1&r=2#frag",
    ] {
      XCTAssertNotNil(TerminalLinkPolicy.webURL(for: raw), raw)
    }
  }

  func testRefusesOtherSchemesAndPaths() {
    for raw in [
      "file:///etc/hosts", "javascript:alert(1)", "ssh://host", "mailto:a@b.com",
      "x-apple.systempreferences:com.apple.preference", "/usr/local/bin", "example.com", "magnet:?xt=urn:btih:1",
    ] {
      XCTAssertNil(TerminalLinkPolicy.webURL(for: raw), raw)
    }
  }

  func testRefusesMalformedLinks() {
    XCTAssertNil(TerminalLinkPolicy.webURL(for: ""))
    XCTAssertNil(TerminalLinkPolicy.webURL(for: "https://exa\nmple.com"))
    XCTAssertNil(TerminalLinkPolicy.webURL(for: "https://exa mple.com"))
    XCTAssertNil(TerminalLinkPolicy.webURL(for: "https://example.com/\u{1B}[0m"))
    XCTAssertNil(TerminalLinkPolicy.webURL(for: "https://"))
    XCTAssertNil(TerminalLinkPolicy.webURL(for: "https:///path"))
  }

  func testRefusesOverlongLinks() {
    let prefix = "https://example.com/"
    XCTAssertNotNil(TerminalLinkPolicy.webURL(for: prefix + String(repeating: "a", count: 2048 - prefix.count)))
    XCTAssertNil(TerminalLinkPolicy.webURL(for: prefix + String(repeating: "a", count: 2049 - prefix.count)))
  }
}
