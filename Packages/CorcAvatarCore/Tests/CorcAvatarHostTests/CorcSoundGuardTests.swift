import XCTest

@testable import CorcAvatarHost

/// No test may make real sound, and only one source file may build a player. This scans every Swift file under
/// every `Packages/<X>/Tests` and `Packages/<X>/Sources`. The gate's beep check (`Scripts/check-test-beeps.sh`)
/// only catches the alert sound, so it would not catch a played tone.
/// The App folder is not scanned: U4 builds the live player there.
final class CorcSoundGuardTests: XCTestCase {
  static let forbidden = [
    "CorcLiveSoundPlayer", "AVAudioPlayer", "AVPlayer", "AVQueuePlayer", "AVAudioEngine", "AVSpeechSynthesizer",
    "NSSpeechSynthesizer", "NSSound", "AudioServicesPlay",
  ]

  /// Repo-relative paths that may name the forbidden words: the live player's own file, and this file.
  static let allowed: Set<String> = [
    "Packages/CorcAvatarCore/Sources/CorcAvatarHost/Sounds/CorcLiveSoundPlayer.swift",
    "Packages/CorcAvatarCore/Tests/CorcAvatarHostTests/CorcSoundGuardTests.swift",
  ]

  /// A file that cannot be read as UTF-8 is an offence, never "clean".
  static func offences(in files: [(path: String, data: Data?)], allowed: Set<String> = allowed) -> [String] {
    files.flatMap { file -> [String] in
      guard let data = file.data, let text = String(data: data, encoding: .utf8) else {
        return ["\(file.path) could not be read as UTF-8"]
      }
      if allowed.contains(file.path) { return [] }
      return forbidden.filter { text.contains($0) }.map { "\(file.path) uses \($0)" }
    }
  }

  struct Scan {
    var files = [(path: String, data: Data?)]()
    /// Packages that have a Tests folder but gave no scanned test file.
    var packagesWithoutTestFiles = [String]()
  }

  static func scan() throws -> Scan {
    let root = CorcSoundFilesTests.repoRoot
    let packages = root.appendingPathComponent("Packages")
    var scan = Scan()
    for package in try FileManager.default.contentsOfDirectory(atPath: packages.path).sorted() {
      let tests = packages.appendingPathComponent(package).appendingPathComponent("Tests")
      // Sources are scanned in every package; the one-test-file floor applies only where a Tests folder exists.
      let hasTestsFolder = FileManager.default.fileExists(atPath: tests.path)
      var testFileCount = 0
      for folder in ["Tests", "Sources"] {
        let base = packages.appendingPathComponent(package).appendingPathComponent(folder)
        guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
        for case let url as URL in walker where url.pathExtension == "swift" {
          if folder == "Tests" { testFileCount += 1 }
          scan.files.append((String(url.path.dropFirst(root.path.count + 1)), try? Data(contentsOf: url)))
        }
      }
      if hasTestsFolder && testFileCount == 0 { scan.packagesWithoutTestFiles.append(package) }
    }
    return scan
  }

  func testNoTestPlaysSoundAndOnlyTheLivePlayersFileBuildsOne() throws {
    let scan = try Self.scan()
    XCTAssertEqual(scan.packagesWithoutTestFiles, [], "a package with a Tests folder gave no scanned test file")
    XCTAssertTrue(scan.files.contains { $0.path == "Packages/CorcAvatarCore/Sources/CorcAvatarHost/Sounds/CorcLiveSoundPlayer.swift" })
    XCTAssertEqual(Self.offences(in: scan.files), [])
  }

  func testTheScanFlagsEveryForbiddenNameInATestOrASourceFile() {
    for name in Self.forbidden {
      let data = Data("let x = \(name)()".utf8)
      XCTAssertEqual(Self.offences(in: [("Packages/X/Tests/XTests.swift", data)]).count, 1, name)
      XCTAssertEqual(Self.offences(in: [("Packages/X/Sources/X/Helper.swift", data)]).count, 1, name)
    }
    XCTAssertEqual(Self.offences(in: [("ok.swift", Data("FakeCorcSoundPlayer()".utf8))]), [])
  }

  func testAnAllowedPathIsNotFlaggedButASameNamedFileElsewhereIs() {
    let data = Data("CorcLiveSoundPlayer".utf8)
    let live = "Packages/CorcAvatarCore/Sources/CorcAvatarHost/Sounds/CorcLiveSoundPlayer.swift"
    XCTAssertEqual(Self.offences(in: [(live, data)]), [])
    XCTAssertEqual(Self.offences(in: [("Packages/Y/Sources/Y/CorcLiveSoundPlayer.swift", data)]).count, 1)
    XCTAssertEqual(Self.offences(in: [("Packages/Y/Tests/YTests/CorcSoundGuardTests.swift", data)]).count, 1)
  }

  func testAnUnreadableOrNonUTF8FileFailsTheScan() {
    XCTAssertEqual(Self.offences(in: [("a.swift", nil)]).count, 1)
    XCTAssertEqual(Self.offences(in: [("b.swift", Data([0xFF, 0xFE, 0x41]))]).count, 1)
  }
}
