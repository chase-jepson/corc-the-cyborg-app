import CryptoKit
import XCTest

@testable import CorcAvatarHost

final class CorcSoundFilesTests: XCTestCase {
  /// Pinned from `Scripts/make-corc-sounds.swift`. A changed tone changes the hash on purpose: Chase approves tones by ear.
  static let expected: [CorcSoundCue: (sha256: String, seconds: Double)] = [
    .newAsk: ("8577dac737ea96f77ec74edf2caa10b7a8c803644c0d58a7e742dc71b42c7250", 0.26),
    .answerReady: ("7d1aaa529746d98dcdccf529bb753f2b0f1249a8ae14b630633e5cf03120fd3a", 0.20),
    .failed: ("db21312a65621ca5806438ce0a25dde3d28036004b5ad1d22605fd4030ad085c", 0.45),
  ]

  static func sha256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// The repo root, from this file's place: Packages/CorcAvatarCore/Tests/CorcAvatarHostTests/<file>.
  static var repoRoot: URL {
    URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  }

  func testEachBundledToneMatchesItsPinnedHashAndDuration() throws {
    let folder = try CorcSoundFiles.audioFolder()
    for cue in CorcSoundCue.allCases {
      let data = try Data(contentsOf: folder.appendingPathComponent(cue.fileName))
      let want = try XCTUnwrap(Self.expected[cue])
      XCTAssertEqual(Self.sha256(data), want.sha256, cue.fileName)
      let wave = try WaveInfo(data)
      XCTAssertEqual(wave.seconds, want.seconds, accuracy: 0.001, cue.fileName)
      XCTAssertLessThan(wave.seconds, 0.6, cue.fileName)
    }
  }

  func testTheTonesAreGentle16BitMono44kAndStartAndEndAtSilence() throws {
    let folder = try CorcSoundFiles.audioFolder()
    for cue in CorcSoundCue.allCases {
      let wave = try WaveInfo(Data(contentsOf: folder.appendingPathComponent(cue.fileName)))
      XCTAssertEqual(wave.channels, 1, cue.fileName)
      XCTAssertEqual(wave.sampleRate, 44_100, cue.fileName)
      XCTAssertEqual(wave.bitsPerSample, 16, cue.fileName)
      XCTAssertLessThan(wave.peak, 0.5, "\(cue.fileName) is too loud")
      XCTAssertGreaterThan(wave.peak, 0.1, "\(cue.fileName) is too quiet")
      XCTAssertEqual(wave.first, 0, cue.fileName)
      XCTAssertLessThan(abs(Int(wave.last)), 40, cue.fileName)
    }
  }

  /// Runs the real script twice into two fresh folders. The files must be byte-identical to each other and to the
  /// committed tones. Time-bounded: the script is killed after 150 s.
  func testTheScriptIsDeterministicAndReproducesTheCommittedTones() throws {
    let script = Self.repoRoot.appendingPathComponent("Scripts/make-corc-sounds.swift")
    let root = URL(fileURLWithPath: "/private/tmp/corc-sfx1-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let runs = [root.appendingPathComponent("one"), root.appendingPathComponent("two")]
    for run in runs { try Self.runScript(script, into: run) }
    let committed = try CorcSoundFiles.audioFolder()
    for cue in CorcSoundCue.allCases {
      let one = try Data(contentsOf: runs[0].appendingPathComponent(cue.fileName))
      let two = try Data(contentsOf: runs[1].appendingPathComponent(cue.fileName))
      XCTAssertEqual(one, two, "\(cue.fileName) differs between two runs")
      XCTAssertEqual(one, try Data(contentsOf: committed.appendingPathComponent(cue.fileName)), "\(cue.fileName) is not what the script makes")
    }
  }

  private static func runScript(_ script: URL, into folder: URL) throws {
    let errorLog = folder.deletingLastPathComponent().appendingPathComponent("stderr-\(folder.lastPathComponent).txt")
    try FileManager.default.createDirectory(at: errorLog.deletingLastPathComponent(), withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: errorLog.path, contents: nil)
    let errorHandle = try FileHandle(forWritingTo: errorLog)
    defer { try? errorHandle.close() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["swift", script.path, folder.path]
    process.currentDirectoryURL = URL(fileURLWithPath: "/private/tmp")
    process.standardOutput = FileHandle.nullDevice
    process.standardError = errorHandle
    try process.run()
    let deadline = Date().addingTimeInterval(150)
    while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.1) }
    let timedOut = process.isRunning
    if timedOut {
      process.terminate()
      process.waitUntilExit()
    }
    let tail = (try? String(contentsOf: errorLog, encoding: .utf8)).map { String($0.suffix(600)) } ?? ""
    XCTAssertFalse(timedOut, "make-corc-sounds.swift did not finish in 150 s. stderr tail: \(tail)")
    XCTAssertEqual(process.terminationStatus, 0, "make-corc-sounds.swift failed. stderr tail: \(tail)")
  }

  func testAMissingAudioFolderThrowsAnErrorThatNamesIt() throws {
    let root = URL(fileURLWithPath: "/private/tmp/corc-sfx1-nobundle-\(UUID().uuidString)")
    let bundle = root.appendingPathComponent(CorcRuntime.resourceBundleName)
    try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertThrowsError(try CorcSoundFiles.audioFolder(searching: [root])) { error in
      XCTAssertTrue("\(error)".contains("Audio"), "\(error)")
    }
  }
}

/// A minimal reader for the 44-byte-header WAV files the script writes.
struct WaveInfo {
  let channels: Int
  let sampleRate: Int
  let bitsPerSample: Int
  let samples: [Int16]
  var seconds: Double { Double(samples.count) / Double(sampleRate) }
  var peak: Double { Double(samples.map { abs(Int($0)) }.max() ?? 0) / 32768 }
  var first: Int16 { samples.first ?? 0 }
  var last: Int16 { samples.last ?? 0 }

  struct Malformed: Error {}

  init(_ data: Data) throws {
    let bytes = [UInt8](data)
    guard bytes.count > 44, String(decoding: bytes[0..<4], as: UTF8.self) == "RIFF",
      String(decoding: bytes[8..<12], as: UTF8.self) == "WAVE", String(decoding: bytes[36..<40], as: UTF8.self) == "data"
    else { throw Malformed() }
    func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
    channels = u16(22)
    sampleRate = u16(24) | u16(26) << 16
    bitsPerSample = u16(34)
    samples = stride(from: 44, to: bytes.count - 1, by: 2).map { Int16(bitPattern: UInt16(u16($0))) }
  }
}
