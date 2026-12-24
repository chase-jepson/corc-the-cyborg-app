import AppKit
import SettingsCore
import SwiftUI
import TerminalTheming
import ThemeCoreSwiftUI

/// Settings ▸ Terminal (SH2): the pane font and size, scrollback, and the Option key. Every control is
/// a pick, so each change is one commit: a font change redraws every running session once at its new
/// size (A7); scrollback and the Option key say in their footers what they reach.
struct TerminalSettingsTab: View {
  @Environment(AppModel.self) private var model
  /// The installed monospaced families, and the one Automatic uses — read when the tab appears.
  @State private var fonts = InstalledFonts()

  /// Scrollback choices (A6: 1,000 to 50,000 lines).
  private static let scrollbackChoices = [1_000, 5_000, 10_000, 25_000, 50_000]

  var body: some View {
    @Bindable var settings = model.settings
    Form {
      Section {
        Picker("Font", selection: family) {
          Text("Automatic (\(fonts.automaticName))").tag("")
          Divider()
          ForEach(fonts.choices(keeping: family.wrappedValue), id: \.self) { name in
            Text(fonts.isInstalled(name) ? name : "\(name) (not installed)").tag(name)
          }
        }
        Picker("Size", selection: $settings.terminalFontSize) {
          ForEach(Array(SettingDefaults.fontSizeRange), id: \.self) { size in
            Text("\(size) pt").tag(size)
          }
        }
      } footer: {
        Text("Automatic picks an installed Nerd Font, so prompt icons show. A change redraws every session at once.")
      }

      Section {
        Picker("Scrollback", selection: $settings.terminalScrollbackLines) {
          ForEach(scrollbackChoices(keeping: settings.terminalScrollbackLines), id: \.self) { lines in
            Text("\(lines.formatted()) lines").tag(lines)
          }
        }
      } footer: {
        Text("More lines apply to running sessions at once. Fewer apply to new sessions only.")
      }

      Section {
        Picker("Option key", selection: $settings.terminalOptionKey) {
          Text("Meta").tag(OptionKeySetting.meta)
          Text("Compose Characters").tag(OptionKeySetting.compose)
        }
        .pickerStyle(.segmented)
      } footer: {
        Text(
          "Meta: Claude Code's ⌥P and ⌥T work. Compose Characters: ⌥E, then E, types é. Applies to new "
            + "sessions; ⌥⌘O switches the focused one.")
      }
    }
    .formStyle(.grouped)
    .cockpitFormBackground()
    .onAppear { fonts = InstalledFonts.current() }
  }

  /// The font family as the picker's tag: "" for Automatic, the same as the stored value.
  private var family: Binding<String> {
    Binding(
      get: {
        if case .family(let name) = model.settings.terminalFont { name } else { "" }
      },
      set: { model.settings.terminalFont = $0.isEmpty ? .automatic : .family($0) })
  }

  /// The choices, plus the saved number if it is not one of them (set before these choices, or by hand).
  private func scrollbackChoices(keeping saved: Int) -> [Int] {
    Self.scrollbackChoices.contains(saved) ? Self.scrollbackChoices : (Self.scrollbackChoices + [saved]).sorted()
  }
}

/// The monospaced families on this Mac, for the Font picker.
struct InstalledFonts {
  var families: [String] = []
  /// What Automatic resolves to on this Mac: a Nerd Font's family, or the system monospaced font.
  var automaticName = "System Monospaced"
  /// Every installed family, monospaced or not: the editor accepts any (an imported VS Code font too).
  var allFamilies: Set<String> = []

  @MainActor
  static func current() -> InstalledFonts {
    let automatic = TerminalFontResolver.installedFont(for: .automatic, size: NSFont.systemFontSize)
    let family = automatic.familyName ?? ""
    return InstalledFonts(
      families: TerminalFontResolver.monospacedFamilies(),
      automaticName: family.isEmpty || family.hasPrefix(".") ? "System Monospaced" : family,
      allFamilies: Set(NSFontManager.shared.availableFontFamilies))
  }

  func isInstalled(_ family: String) -> Bool {
    families.contains(family)
  }

  /// Installed as any kind of family, not only a monospaced one.
  func isInstalledAnywhere(_ family: String) -> Bool {
    allFamilies.contains(family)
  }

  /// The installed families, plus `saved` if it is not installed (uninstalled since it was picked): the
  /// picker then still shows the saved pick, and the terminals use Automatic until it is back.
  func choices(keeping saved: String) -> [String] {
    saved.isEmpty || isInstalled(saved) ? families : families + [saved]
  }
}
