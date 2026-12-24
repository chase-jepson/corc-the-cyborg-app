/// How big Corc's avatar is (step 6 plan §4.8). The panel's width in points; the bubble sizes itself.
public enum CorcSize: String, CaseIterable, Identifiable, Sendable {
  case small
  case medium
  case large

  public var id: String { rawValue }

  /// The avatar's side, in points: Small 64, Medium 100, Large 150.
  public var points: Int {
    switch self {
    case .small: 64
    case .medium: 100
    case .large: 150
    }
  }

  public var label: String {
    switch self {
    case .small: "Small"
    case .medium: "Medium"
    case .large: "Large"
    }
  }
}

/// Settings ▸ Corc as one value (step 6 plan §4.8, T8): every key under `commandos.settings.corc.`.
/// Each field is already valid: a stored value of the wrong type, or a size name this build does not
/// know, reads as the default.
public struct CorcSettings: Equatable, Sendable {
  /// Show Corc. Off hides the avatar and loses nothing: the banners and notifications stay.
  public var shows: Bool
  /// Float when the main window is minimized (or closed).
  public var floatsWhenMinimized: Bool
  /// Always on top while floating.
  public var staysOnTopWhileFloating: Bool
  /// Show asks in Corc's bubble.
  public var showsAsksInBubble: Bool
  /// Sounds. Off by default (Chase's ruling).
  public var soundsEnabled: Bool
  /// Animate Corc. Off, or Reduce Motion on, gives stills and blinks only.
  public var animates: Bool
  public var size: CorcSize

  public static let standard = CorcSettings(
    shows: true, floatsWhenMinimized: true, staysOnTopWhileFloating: true, showsAsksInBubble: true,
    soundsEnabled: false, animates: true, size: .medium)

  public init(
    shows: Bool, floatsWhenMinimized: Bool, staysOnTopWhileFloating: Bool, showsAsksInBubble: Bool,
    soundsEnabled: Bool, animates: Bool, size: CorcSize
  ) {
    self.shows = shows
    self.floatsWhenMinimized = floatsWhenMinimized
    self.staysOnTopWhileFloating = staysOnTopWhileFloating
    self.showsAsksInBubble = showsAsksInBubble
    self.soundsEnabled = soundsEnabled
    self.animates = animates
    self.size = size
  }
}

extension CorcSettings {
  /// The stored values, each missing or unusable one read as its default.
  init(reading reader: StoredReader) {
    let standard = Self.standard
    self.init(
      shows: reader.flag(.corcShow) ?? standard.shows,
      floatsWhenMinimized: reader.flag(.corcFloatWhenMinimized) ?? standard.floatsWhenMinimized,
      staysOnTopWhileFloating: reader.flag(.corcAlwaysOnTopWhileFloating) ?? standard.staysOnTopWhileFloating,
      showsAsksInBubble: reader.flag(.corcShowAsksInBubble) ?? standard.showsAsksInBubble,
      soundsEnabled: reader.flag(.corcSounds) ?? standard.soundsEnabled,
      animates: reader.flag(.corcAnimate) ?? standard.animates,
      size: reader.text(.corcSize).flatMap(CorcSize.init(rawValue:)) ?? standard.size)
  }

  /// What `UserDefaults` holds for a Corc key (`SettingKey.corc`).
  func stored(_ key: SettingKey) -> StoredValue {
    switch key {
    case .corcShow: .bool(shows)
    case .corcFloatWhenMinimized: .bool(floatsWhenMinimized)
    case .corcAlwaysOnTopWhileFloating: .bool(staysOnTopWhileFloating)
    case .corcShowAsksInBubble: .bool(showsAsksInBubble)
    case .corcSounds: .bool(soundsEnabled)
    case .corcAnimate: .bool(animates)
    case .corcSize: .string(size.rawValue)
    default: preconditionFailure("\(key.rawValue) is not a Corc setting")
    }
  }
}
