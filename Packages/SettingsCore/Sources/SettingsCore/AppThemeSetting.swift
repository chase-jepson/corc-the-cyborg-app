import ThemeCore

// The app theme setting (unpublished plan "themes" §4). Its key is `SettingKey.appTheme` and its
// value a `ThemeID`; this file holds the default and how the editor's theme setting reads as an
// `EditorOverride`, so the theme resolution can take both.

extension SettingDefaults {
  /// Owner ruling 2026-10-26: Corc, the avatar's colors, is the default. System stays selectable.
  public static let appTheme = ThemeID.corc
}

extension EditorThemeSetting {
  /// Settings ▸ Editor ▸ Theme as `ThemeResolution.resolve` takes it: Automatic follows the app theme.
  public var override: EditorOverride {
    switch self {
    case .automatic: .automatic
    case .light: .light
    case .dark: .dark
    }
  }
}
