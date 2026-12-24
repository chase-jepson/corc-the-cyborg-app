import Foundation
@testable import OrchestrationCore
import XCTest

/// The user's effective status line, resolved at launch for the launch folder, read-only (plan §3.3 #2,
/// A5 addendum, advisory 11): managed settings when present; else `.claude/settings.local.json` >
/// `.claude/settings.json` > the account's `settings.json`. His `padding` is kept; a command that is
/// CommandOS's own status-line helper is dropped (I29).
final class ClaudeStatusLineResolverTests: XCTestCase {
  private let folder = "/private/tmp/project"
  private let account = "/private/tmp/claude-personal"
  private var managed: String { ClaudeStatusLineResolver.managedSettingsPath }
  private var local: String { "\(folder)/.claude/settings.local.json" }
  private var project: String { "\(folder)/.claude/settings.json" }
  private var user: String { "\(account)/settings.json" }

  private func settings(_ command: String, padding: Int? = nil) -> Data {
    var statusLine: [String: Any] = ["type": "command", "command": command]
    if let padding { statusLine["padding"] = padding }
    return try! JSONSerialization.data(withJSONObject: ["statusLine": statusLine, "theme": "dark"])
  }

  private func resolve(_ files: [String: Data], helperPath: String? = nil) -> ClaudeStatusLine? {
    ClaudeStatusLineResolver.resolve(
      launchDirectory: folder, accountConfigDirectory: account, helperPath: helperPath, read: { files[$0] })
  }

  func testTheFilesAreInClaudesPrecedence() {
    XCTAssertEqual(
      ClaudeStatusLineResolver.settingsFiles(launchDirectory: folder, accountConfigDirectory: account),
      [managed, local, project, user])
  }

  /// ⟲ Each source beats the ones below it.
  func testTheHighestSourceWithAStatusLineWins() {
    let all = [managed: settings("managed"), local: settings("local"), project: settings("project"), user: settings("user")]
    XCTAssertEqual(resolve(all)?.command, "managed")
    XCTAssertEqual(resolve(all.filter { $0.key != managed })?.command, "local")
    XCTAssertEqual(resolve([project: settings("project"), user: settings("user")])?.command, "project")
    XCTAssertEqual(resolve([user: settings("user")])?.command, "user")
    XCTAssertNil(resolve([:]))
  }

  /// A file with no status line, or one Claude can't read, is skipped: the next source decides.
  func testAFileWithoutAUsableStatusLineIsSkipped() {
    let noStatusLine = try! JSONSerialization.data(withJSONObject: ["theme": "dark"])
    let blank = settings("   ")
    let notJSON = Data("{not json".utf8)
    let otherType = try! JSONSerialization.data(withJSONObject: ["statusLine": ["type": "static", "command": "x"]])
    for skipped in [noStatusLine, blank, notJSON, otherType] {
      XCTAssertEqual(resolve([local: skipped, user: settings("user")])?.command, "user")
    }
  }

  func testHisPaddingIsKept() {
    XCTAssertEqual(resolve([user: settings("echo hi", padding: 3)]), ClaudeStatusLine(command: "echo hi", padding: 3))
    XCTAssertNil(resolve([user: settings("echo hi")])?.padding)
  }

  /// ⟲ A command that is Corc's own status-line helper is never chained to (I29), spaces in its path and all.
  func testCommandOSsOwnStatusLineIsDropped() {
    let own = "'/Applications/Corc the Cyborg.app/Contents/Helpers/commandos-agent' 'statusline' '--data-root' '/x'"
    XCTAssertNil(resolve([user: settings(own)]))
    XCTAssertEqual(resolve([user: settings("commandos-agent-status --fast")])?.command, "commandos-agent-status --fast")
  }

  /// Reading never writes: a missing file is nil, and an existing one comes back as it is.
  func testReadingAFileChangesNothing() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("i1a-statusline-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("settings.json")
    XCTAssertNil(ClaudeStatusLineResolver.readSettingsFile(file.path))
    let bytes = settings("echo hi")
    try bytes.write(to: file)
    let before = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
    XCTAssertEqual(ClaudeStatusLineResolver.readSettingsFile(file.path), bytes)
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date, before)
  }

  // MARK: Reading a settings file (review-i1a LOW-2)

  private func scratch() throws -> URL {
    let folder = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
      .appendingPathComponent("i1a-fix-statusline-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
  }

  /// The read on a thread of its own, waited for at most 5 s: a read that blocks fails the test, never
  /// hangs it.
  private func boundedRead(_ path: String) throws -> Data? {
    try XCTUnwrap(BoundedWork.run(timeout: 5) { ClaudeStatusLineResolver.readSettingsFile(path) }, "the read blocked")
  }

  /// ⟲ The cap is the opened file's own size: a symbolic link to a file over 4 MB is not read, while a
  /// link to a small settings file is (Claude follows it too). A file of exactly the cap is read.
  func testTheSizeCapHoldsThroughASymbolicLink() throws {
    let folder = try scratch()
    let big = folder.appendingPathComponent("big.json")
    try Data(count: ClaudeStatusLineResolver.maximumSettingsBytes + 1).write(to: big)
    let bigLink = folder.appendingPathComponent("settings.json")
    try FileManager.default.createSymbolicLink(at: bigLink, withDestinationURL: big)
    XCTAssertNil(try boundedRead(bigLink.path))
    let small = folder.appendingPathComponent("small.json")
    let bytes = settings("echo hi")
    try bytes.write(to: small)
    let smallLink = folder.appendingPathComponent("linked.json")
    try FileManager.default.createSymbolicLink(at: smallLink, withDestinationURL: small)
    XCTAssertEqual(try boundedRead(smallLink.path), bytes)
    let exact = folder.appendingPathComponent("exact.json")
    try Data(count: ClaudeStatusLineResolver.maximumSettingsBytes).write(to: exact)
    XCTAssertEqual(try boundedRead(exact.path)?.count, ClaudeStatusLineResolver.maximumSettingsBytes)
  }

  /// ⟲ Only a regular file is read: a FIFO (whose plain open would wait for a writer) and a folder are not.
  func testOnlyARegularFileIsRead() throws {
    let folder = try scratch()
    let fifo = folder.appendingPathComponent("settings.json").path
    XCTAssertEqual(mkfifo(fifo, 0o600), 0)
    XCTAssertNil(try boundedRead(fifo))
    XCTAssertNil(try boundedRead(folder.path))
  }

  /// ⟲ A lookup waits only so long: a read that hangs makes his status line unknown — the launch then
  /// passes none of its own — within the timeout, not after the read.
  func testALookupThatHangsIsUnknownInTime() throws {
    let release = DispatchSemaphore(value: 0)
    defer { release.signal() }
    let started = Date()
    let lookup = ClaudeStatusLineResolver.lookUp(
      launchDirectory: folder, accountConfigDirectory: account, helperPath: nil, timeout: 0.2,
      read: { _ in
        release.wait()
        return nil
      })
    XCTAssertEqual(lookup, .unknown)
    XCTAssertLessThan(Date().timeIntervalSince(started), 3)
    let data = settings("echo hi")
    let user = user
    let found = ClaudeStatusLineResolver.lookUp(
      launchDirectory: folder, accountConfigDirectory: account, helperPath: nil, timeout: 5,
      read: { path in path == user ? data : nil })
    XCTAssertEqual(found, .found(ClaudeStatusLine(command: "echo hi")))
    XCTAssertEqual(
      ClaudeStatusLineResolver.lookUp(
        launchDirectory: folder, accountConfigDirectory: account, helperPath: nil, timeout: 5, read: { _ in nil }),
      .none)
  }
}

/// V1h delta 5 (the Claude Code 2.1.295 binary): the managed policy is more than `managed-settings.json`
/// — every `managed-settings.d/*.json` merges over it in name order, and an MDM plist (the user's own
/// first) beats the files. Read-only; remote managed settings can't be read.
final class ClaudeManagedSettingsTests: XCTestCase {
  private let folder = "/private/tmp/project"
  private let account = "/private/tmp/claude-personal"
  private let dropIns = ClaudeManagedSettings.dropInFolder
  private var managed: String { ClaudeManagedSettings.settingsPath }
  private var userPlist: String { ClaudeManagedSettings.preferencesPaths(user: "owner")[0] }
  private var devicePlist: String { ClaudeManagedSettings.preferencesPaths(user: "owner")[1] }
  private var userSettings: String { "\(account)/settings.json" }

  private func json(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }

  private func plist(_ object: [String: Any]) -> Data {
    try! PropertyListSerialization.data(fromPropertyList: object, format: .binary, options: 0)
  }

  private func resolve(_ files: [String: Data], dropIns names: [String] = []) -> ClaudeStatusLine? {
    ClaudeStatusLineResolver.resolve(
      launchDirectory: folder, accountConfigDirectory: account, helperPath: nil, read: { files[$0] },
      list: { [dropIns] path in path == dropIns ? names : nil }, user: "owner")
  }

  /// The MDM plists, the user's own first.
  func testThePlistsAreTheUsersThenTheDevices() {
    XCTAssertEqual(
      ClaudeManagedSettings.preferencesPaths(user: "owner"),
      ["/Library/Managed Preferences/owner/com.anthropic.claudecode.plist",
       "/Library/Managed Preferences/com.anthropic.claudecode.plist"])
    XCTAssertEqual(ClaudeManagedSettings.preferencesPaths(user: nil), ["/Library/Managed Preferences/com.anthropic.claudecode.plist"])
  }

  /// ⟲ Each drop-in merges over the file and the drop-ins before it, key by key: one sets the command,
  /// a later one only the padding. A hidden file and a file that isn't JSON by name are not read.
  func testDropInsMergeOverTheManagedFileKeyByKey() {
    let files = [
      managed: json(["statusLine": ["type": "command", "command": "base", "padding": 1]]),
      "\(dropIns)/10-command.json": json(["statusLine": ["command": "drop-in"]]),
      "\(dropIns)/20-padding.json": json(["statusLine": ["padding": 4]]),
      "\(dropIns)/.30-hidden.json": json(["statusLine": ["command": "hidden"]]),
      "\(dropIns)/40-notes.txt": json(["statusLine": ["command": "notes"]]),
      userSettings: json(["statusLine": ["type": "command", "command": "user"]]),
    ]
    let names = ["40-notes.txt", "20-padding.json", ".30-hidden.json", "10-command.json"]
    XCTAssertEqual(resolve(files, dropIns: names), ClaudeStatusLine(command: "drop-in", padding: 4))
  }

  /// ⟲ Name order is Claude's (UTF-16 code units, as JavaScript sorts): "10" comes before "2", so "2" wins.
  func testDropInsComeInNameOrder() {
    let files = [
      "\(dropIns)/2.json": json(["statusLine": ["type": "command", "command": "two"]]),
      "\(dropIns)/10.json": json(["statusLine": ["type": "command", "command": "ten"]]),
    ]
    XCTAssertEqual(resolve(files, dropIns: ["2.json", "10.json"])?.command, "two")
  }

  /// ⟲ A drop-in alone is the policy: it beats the user's own status line.
  func testADropInAloneBeatsTheUser() {
    let files = [
      "\(dropIns)/policy.json": json(["statusLine": ["type": "command", "command": "policy"]]),
      userSettings: json(["statusLine": ["type": "command", "command": "user"]]),
    ]
    XCTAssertEqual(resolve(files, dropIns: ["policy.json"])?.command, "policy")
    XCTAssertEqual(resolve(files)?.command, "user", "no drop-in listed")
  }

  /// ⟲ An MDM plist with settings is the policy, the user's own before the device's; the files' settings
  /// don't apply then. One `plutil` can't turn into JSON (a date value) is skipped, as Claude skips it.
  func testAnMDMPlistIsThePolicy() {
    let files = [
      userPlist: plist(["statusLine": ["type": "command", "command": "mdm-user"]]),
      devicePlist: plist(["statusLine": ["type": "command", "command": "mdm-device"]]),
      managed: json(["statusLine": ["type": "command", "command": "file"]]),
    ]
    XCTAssertEqual(resolve(files)?.command, "mdm-user")
    XCTAssertEqual(resolve(files.filter { $0.key != userPlist })?.command, "mdm-device")
    let dated = plist(["statusLine": ["type": "command", "command": "dated"], "since": Date(timeIntervalSince1970: 0)])
    XCTAssertEqual(resolve(files.merging([userPlist: dated]) { $1 })?.command, "mdm-device")
  }

  /// ⟲ review-cl1b LOW-7 (the 2.1.295 binary's tier pick): an MDM plist that holds only keys that steer the
  /// sources (`managedSourcesBehavior`, `wslInheritsWindowsSettings`) is no source at all; one whose values
  /// are only empty objects loses to files with real settings. With both real, MDM wins.
  func testAnMDMPlistWithoutPolicyContentLosesToTheFiles() {
    let file = json(["statusLine": ["type": "command", "command": "file"]])
    let steering = plist(["managedSourcesBehavior": "first-wins", "wslInheritsWindowsSettings": false])
    XCTAssertEqual(resolve([userPlist: steering, managed: file])?.command, "file")
    let empty = plist(["permissions": [String: Any](), "sandbox": ["network": [String: Any]()]])
    XCTAssertEqual(resolve([userPlist: empty, managed: file])?.command, "file")
    let real = plist(["permissions": ["deny": ["Bash(rm:*)"]]])
    XCTAssertNil(resolve([userPlist: real, managed: file]), "MDM with real settings is the policy; it sets no status line")
  }

  /// A policy with no status line leaves it to the next source: the files are not the policy then, and
  /// the user's own decides.
  func testAPolicyWithoutAStatusLineLeavesItToTheUser() {
    let files = [
      userPlist: plist(["theme": "dark"]),
      managed: json(["statusLine": ["type": "command", "command": "file"]]),
      userSettings: json(["statusLine": ["type": "command", "command": "user"]]),
    ]
    XCTAssertEqual(resolve(files)?.command, "user")
  }
}
