import Foundation
import WebKit

/// Serves the host's verified files under `corc://app/`. Anything outside the table is a 404, and only GET is allowed.
final class CorcSchemeHandler: NSObject, WKURLSchemeHandler {
  static let scheme = "corc"
  static let host = "app"
  /// The page's own policy as a header too, so it holds even if the meta tag is ever edited out.
  static let policy = "default-src 'none'; script-src corc:; style-src corc:; img-src corc:"

  private let files: [String: Data]

  init(files: [String: Data]) {
    self.files = files
  }

  static func mimeType(for path: String) -> String {
    switch (path as NSString).pathExtension {
    case "html": "text/html"
    case "js": "text/javascript"
    case "css": "text/css"
    case "svg": "image/svg+xml"
    default: "application/octet-stream"
    }
  }

  /// The bytes for a request URL, or nil when the request must be refused.
  func data(for url: URL?, method: String?) -> (path: String, data: Data)? {
    guard let url, url.scheme == Self.scheme, url.host == Self.host, method == nil || method == "GET" else { return nil }
    let path = String(url.path.dropFirst())
    guard let data = files[path] else { return nil }
    return (path, data)
  }

  func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
    let request = urlSchemeTask.request
    guard let hit = data(for: request.url, method: request.httpMethod), let url = request.url else {
      let refused = HTTPURLResponse(url: request.url ?? URL(string: "corc://app/")!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
      urlSchemeTask.didReceive(refused)
      urlSchemeTask.didFinish()
      return
    }
    let headers = [
      "Content-Type": "\(Self.mimeType(for: hit.path)); charset=utf-8",
      "Content-Length": String(hit.data.count),
      "Cache-Control": "no-store",
      "Content-Security-Policy": Self.policy,
    ]
    urlSchemeTask.didReceive(HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!)
    urlSchemeTask.didReceive(hit.data)
    urlSchemeTask.didFinish()
  }

  func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {}
}
