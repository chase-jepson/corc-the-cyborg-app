import Foundation

/// Where Corc floated last: Corc's (the avatar's) bottom right corner on screen, kept between launches (plan §4.7, "at the
/// last floating spot"). Not a Corc setting: Settings never shows it, and nothing but a drag writes it.
struct CorcFloatingSpot {
  static let key = "commandos.corc.floatingAnchor"

  let defaults: UserDefaults

  func load() -> CGPoint? {
    guard let text = defaults.string(forKey: Self.key) else { return nil }
    let parts = text.split(separator: ",").compactMap { Double($0) }
    guard parts.count == 2, parts.allSatisfy(\.isFinite) else { return nil }
    return CGPoint(x: parts[0], y: parts[1])
  }

  func save(_ point: CGPoint) {
    defaults.set("\(Int(point.x.rounded())),\(Int(point.y.rounded()))", forKey: Self.key)
  }
}
