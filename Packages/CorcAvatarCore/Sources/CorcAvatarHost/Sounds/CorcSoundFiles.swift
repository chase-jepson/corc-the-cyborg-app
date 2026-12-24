import Foundation

/// Finds the bundled tones. Same bundle lookup as `CorcRuntime`, so a missing bundle or folder is a thrown error.
public enum CorcSoundFiles {
  public static func audioFolder(searching folders: [URL] = CorcRuntime.defaultSearchFolders) throws -> URL {
    try CorcRuntime.resourceFolder(named: "Audio", searching: folders)
  }
}
