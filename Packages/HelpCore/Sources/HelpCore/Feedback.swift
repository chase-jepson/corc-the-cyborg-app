import Foundation

/// Where Help ▸ Send Feedback… and Report an Issue… go: this project's public GitHub issues.
///
/// An issue is public, so the prefilled text holds the app version and the macOS version and nothing else.
/// Both are checked for shape first. No session text, path, account name or log can enter: the only inputs are
/// the two versions. The person reads and edits the text on GitHub before they submit it.
public enum FeedbackIssue {
  public static let issuesURL = URL(string: "https://github.com/chase-jepson/corc-the-cyborg-app/issues")!

  /// GitHub's new-issue page with the starting text filled in. Nothing is submitted.
  public static func newIssueURL(appVersion: String?, macOS: OperatingSystemVersion) -> URL {
    var components = URLComponents(
      url: issuesURL.appendingPathComponent("new"), resolvingAgainstBaseURL: false)!
    components.queryItems = [URLQueryItem(name: "body", value: body(appVersion: appVersion, macOS: macOS))]
    return components.url!
  }

  static func body(appVersion: String?, macOS: OperatingSystemVersion) -> String {
    """
    <!-- This issue is public. Leave out session text, file paths, account names and logs. -->

    What happened:

    What I expected:

    Steps to reproduce (if useful):

    App version: \(version(appVersion))
    macOS: \(macOS.majorVersion).\(macOS.minorVersion).\(macOS.patchVersion)
    """
  }

  /// Digits and dots only; anything else reads as "unknown".
  private static func version(_ input: String?) -> String {
    guard let input, input.count <= 32,
      input.range(of: #"\A[0-9]+(\.[0-9]+){0,3}\z"#, options: .regularExpression) != nil
    else { return "unknown" }
    return input
  }
}
