import ThemeCore

/// The one-time switch to the Corc theme (plan §4.9). It is tied to the rename migration's record
/// (`themeSwitched`), not to a marker of its own. Pure: the caller (RN2) reads the record and the
/// stored theme, applies the decision, and writes the record. Release builds only; Debug never writes
/// the real theme.
public struct ThemeSwitchOnce: Sendable, Equatable {
  /// The theme to store; nil leaves the stored theme alone.
  public let setTheme: ThemeID?
  /// Write `themeSwitched: true` into the migration record.
  public let writeThemeSwitched: Bool
  /// The stored theme this switch replaced, for the migration's notice; nil when none was stored or it
  /// was Corc already.
  public let replacedTheme: ThemeID?

  /// `themeSwitched`: the record's field; nil when there is no record (a fresh install, or a deferred
  /// migration). `storedTheme`: the theme in settings; nil when none is stored.
  public static func decide(themeSwitched: Bool?, storedTheme: ThemeID?) -> ThemeSwitchOnce {
    guard themeSwitched == false else {
      return ThemeSwitchOnce(setTheme: nil, writeThemeSwitched: false, replacedTheme: nil)
    }
    return ThemeSwitchOnce(
      setTheme: .corc, writeThemeSwitched: true,
      replacedTheme: storedTheme.flatMap { $0 == .corc ? nil : $0 })
  }

  /// The record's field after the decision is applied: the next launch reads this.
  public func themeSwitchedAfter(_ themeSwitched: Bool?) -> Bool? {
    writeThemeSwitched ? true : themeSwitched
  }
}
