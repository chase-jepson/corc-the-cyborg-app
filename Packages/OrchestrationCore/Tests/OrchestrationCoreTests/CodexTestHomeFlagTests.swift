#if DEBUG
import CommandOSShell
import Foundation
import XCTest

@testable import OrchestrationCore

/// CX0, A9: `--corc-codex-home <folder>`, Debug only. Fixtures are fake "real" Codex homes under /private/tmp: the
/// owner's are never touched.
final class CodexTestHomeFlagTests: XCTestCase {
  private var root: URL!
  private var real: String { root.appendingPathComponent("owner/.codex").path }
  private var realWork: String { root.appendingPathComponent("owner/.codex-work").path }

  override func setUpWithError() throws {
    root = URL(fileURLWithPath: "/private/tmp/cx0-flag-\(UUID().uuidString)")
    try FileManager.default.createDirectory(atPath: real + "/inside", withIntermediateDirectories: true)
    // The marker everywhere a refusal is tested: so the rule about real homes is what refuses, not the marker's.
    let marker = CodexTestHomeFlag.markerName
    for folder in [real, real + "/inside", root.appendingPathComponent("owner").path] {
      try Data().write(to: URL(fileURLWithPath: folder + "/" + marker))
    }
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: root)
  }

  /// A folder set up as a test home: it holds the marker.
  private func folder(_ name: String) throws -> String {
    let path = root.appendingPathComponent(name).path
    try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    try Data().write(to: URL(fileURLWithPath: path + "/" + CodexTestHomeFlag.markerName))
    return path
  }

  private func link(_ name: String, to target: String) throws -> String {
    let path = root.appendingPathComponent(name).path
    try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
    return path
  }

  private func home(_ arguments: [String]) -> Result<String?, CodexTestHomeProblem> {
    CodexTestHomeFlag.home(in: ["Corc"] + arguments, realHomes: [real, realWork])
  }

  /// ⟲ No flag: no test home. The flag and a test folder of its own: that folder.
  func testTheFlagNamesTheTestHome() throws {
    XCTAssertEqual(home([]), .success(nil))
    let test = try folder("test-home")
    XCTAssertEqual(home(["--corc-codex-home", test]), .success(test))
  }

  /// ⟲ The flag's form follows every place flag's rules: one full path, once, no `.` or `..` step.
  func testTheFlagsFormIsChecked() throws {
    let test = try folder("test-home")
    XCTAssertEqual(home(["--corc-codex-home"]), .failure(.flag(.missingPath)))
    XCTAssertEqual(home(["--corc-codex-home", "relative"]), .failure(.flag(.notAbsolute("relative"))))
    XCTAssertEqual(home(["--corc-codex-home", test, "--corc-codex-home", test]), .failure(.flag(.repeated)))
    XCTAssertEqual(home(["--corc-codex-home=\(test)"]), .failure(.flag(.malformed("--corc-codex-home=\(test)"))))
    XCTAssertEqual(home(["--corc-codex-home", test + "/../test-home"]), .failure(.flag(.unsafePath(test + "/../test-home"))))
    let file = root.appendingPathComponent("a-file").path
    try Data().write(to: URL(fileURLWithPath: file))
    XCTAssertEqual(home(["--corc-codex-home", file]), .failure(.flag(.notAFolder(file))))
    let missing = root.appendingPathComponent("missing").path
    XCTAssertEqual(home(["--corc-codex-home", missing]), .failure(.noFolder(missing)))
  }

  /// ⟲ (LOW-7) A folder with no marker is refused: wrong folders such as `~/.claude`, which no real Codex home rule
  /// names. A marker that is a link is none.
  func testAFolderWithoutTheMarkerIsRefused() throws {
    let wrong = root.appendingPathComponent("not-set-up").path
    try FileManager.default.createDirectory(atPath: wrong, withIntermediateDirectories: true)
    XCTAssertEqual(home(["--corc-codex-home", wrong]), .failure(.noMarker(wrong)))
    let elsewhere = root.appendingPathComponent("a-marker-elsewhere").path
    try Data().write(to: URL(fileURLWithPath: elsewhere))
    try FileManager.default.createSymbolicLink(
      atPath: wrong + "/" + CodexTestHomeFlag.markerName, withDestinationPath: elsewhere)
    XCTAssertEqual(home(["--corc-codex-home", wrong]), .failure(.noMarker(wrong)))
  }

  /// ⟲ (LOW-7) Every child gets the RESOLVED path: a link to a test home, or other letter case, names the folder itself.
  func testTheHomeIsTheResolvedPath() throws {
    let test = try folder("test-home")
    let linked = try link("link-to-test-home", to: test)
    XCTAssertEqual(home(["--corc-codex-home", linked]), .success(test))
    let upper = test.uppercased()
    if FileManager.default.fileExists(atPath: upper) {
      XCTAssertEqual(home(["--corc-codex-home", upper]), .success(test))
    }
  }

  /// ⟲ (LOW-7) A real home that can't be looked at for a reason other than "not there" is a refusal, not a pass.
  func testARealHomeThatCantBeLookedAtIsRefused() throws {
    let test = try folder("test-home")
    let locked = root.appendingPathComponent("locked").path
    let real = locked + "/.codex"
    try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked) }
    XCTAssertEqual(
      CodexTestHomeFlag.home(in: ["Corc", "--corc-codex-home", test], realHomes: [real]),
      .failure(.realHomeUnreadable(real)))
  }

  /// ⟲ (LOW-7) Before each child: the same folder passes; one swapped for a new folder of the same name, or for a link
  /// to itself, is `changedDuringRun`; a marker removed during the run is refused too.
  func testTheRecheckSeesASwappedHome() throws {
    let test = try folder("test-home")
    let launch = try XCTUnwrap(CodexTestHomeFlag.identity(of: test))
    let realHomes = [real, realWork]
    XCTAssertNil(CodexTestHomeFlag.recheck(home: test, identity: launch, realHomes: realHomes))

    let moved = root.appendingPathComponent("moved").path
    try FileManager.default.moveItem(atPath: test, toPath: moved)
    XCTAssertEqual(CodexTestHomeFlag.recheck(home: test, identity: launch, realHomes: realHomes), .changedDuringRun(test))
    try FileManager.default.createSymbolicLink(atPath: test, withDestinationPath: moved)
    XCTAssertEqual(CodexTestHomeFlag.recheck(home: test, identity: launch, realHomes: realHomes), .changedDuringRun(test))
    try FileManager.default.removeItem(atPath: test)
    _ = try folder("test-home")
    XCTAssertEqual(CodexTestHomeFlag.recheck(home: test, identity: launch, realHomes: realHomes), .changedDuringRun(test))

    try FileManager.default.removeItem(atPath: test)
    try FileManager.default.moveItem(atPath: moved, toPath: test)
    XCTAssertNil(CodexTestHomeFlag.recheck(home: test, identity: launch, realHomes: realHomes), "the same folder is back")
    try FileManager.default.removeItem(atPath: test + "/" + CodexTestHomeFlag.markerName)
    XCTAssertEqual(CodexTestHomeFlag.recheck(home: test, identity: launch, realHomes: realHomes), .noMarker(test))
  }

  /// ⟲ A real Codex home is refused however it is reached: itself, a link to it, a folder inside it, a folder
  /// reached through a link in a parent step, other letter case, the target of a real home that is a link.
  func testARealHomeIsRefusedHoweverItIsReached() throws {
    XCTAssertEqual(home(["--corc-codex-home", real]), .failure(.realHome(real)))
    let linked = try link("link-to-real", to: real)
    XCTAssertEqual(home(["--corc-codex-home", linked]), .failure(.realHome(linked)))
    XCTAssertEqual(home(["--corc-codex-home", real + "/inside"]), .failure(.realHome(real + "/inside")))
    let via = try link("via", to: real)
    XCTAssertEqual(home(["--corc-codex-home", via + "/inside"]), .failure(.realHome(via + "/inside")))
    let upper = real.uppercased() + "/INSIDE"
    if FileManager.default.fileExists(atPath: upper) {
      XCTAssertEqual(home(["--corc-codex-home", upper]), .failure(.realHome(upper)))
    }
    XCTAssertEqual(
      CodexTestHomeFlag.home(in: ["Corc", "--corc-codex-home", real], realHomes: [linked]), .failure(.realHome(real)),
      "a real home that is a link: its target is refused too")
  }

  /// ⟲ A folder that holds a real home is refused (Codex there would sit one step from the owner's files).
  func testAFolderThatHoldsARealHomeIsRefused() throws {
    let owner = root.appendingPathComponent("owner").path
    XCTAssertEqual(home(["--corc-codex-home", owner]), .failure(.holdsRealHome(owner)))
  }

  /// ⟲ The work account's real home is refused too; a real home that is not on this Mac refuses nothing; one that
  /// is a link to nothing refuses every test home (where that Codex writes is unknown).
  func testEveryRealHomeCounts() throws {
    try FileManager.default.createDirectory(atPath: realWork, withIntermediateDirectories: true)
    try Data().write(to: URL(fileURLWithPath: realWork + "/" + CodexTestHomeFlag.markerName))
    XCTAssertEqual(home(["--corc-codex-home", realWork]), .failure(.realHome(realWork)))
    let test = try folder("test-home")
    XCTAssertEqual(
      CodexTestHomeFlag.home(in: ["Corc", "--corc-codex-home", test], realHomes: [root.appendingPathComponent("none").path]),
      .success(test))
    let nowhere = try link("nowhere", to: root.appendingPathComponent("gone").path)
    XCTAssertEqual(
      CodexTestHomeFlag.home(in: ["Corc", "--corc-codex-home", test], realHomes: [nowhere]),
      .failure(.realHomeLinksNowhere(nowhere)))
  }

  /// The account database's home adds the same folder names: a run under another HOME still refuses the real ones.
  func testTheAccountHomeIsAdded() throws {
    let account = String(cString: try XCTUnwrap(getpwuid(getuid())?.pointee.pw_dir))
    let homes = CodexTestHomeFlag.withAccountHome(["/private/tmp/cx0-fake-home/.codex", "/private/tmp/cx0-fake-home/.codex-work"])
    XCTAssertEqual(
      homes,
      [
        "/private/tmp/cx0-fake-home/.codex", "/private/tmp/cx0-fake-home/.codex-work", account + "/.codex",
        account + "/.codex-work",
      ])
    XCTAssertEqual(CodexTestHomeFlag.withAccountHome([account + "/.codex"]), [account + "/.codex"], "no repeats")
  }

  // MARK: Where Codex may run (review-cx0-d1 MED-2)

  private func launchRefusal(
    _ folder: String, config: String = "", profile: String? = nil, forced: Bool = false
  ) throws -> CodexTestHomeProblem? {
    let testHome = try self.folder("test-home")
    try Data(config.utf8).write(to: URL(fileURLWithPath: testHome + "/config.toml"))
    if let profile {
      try Data(profile.utf8).write(to: URL(fileURLWithPath: CodexMessageToolsProfile.path(codexHome: testHome)))
    }
    return CodexTestHomeFlag.launchRefusal(
      folder: folder, codexHome: testHome, realHomes: [real, realWork], systemConfigs: [], isForcedConfig: { forced })
  }

  private var owner: String { root.appendingPathComponent("owner").path }

  /// ⟲ A launch folder of the owner's home reaches the real home: refused, by the folder and what it would read.
  func testALaunchInTheOwnersHomeIsRefused() throws {
    XCTAssertEqual(try launchRefusal(owner), .launchReachesRealHome(folder: owner, layer: owner))
  }

  /// ⟲ A folder under the owner's home is fine when the walk stops short of it: no `.git`, the folder alone; a `.git`
  /// of its own stops there. A `.git` in the owner's home sends it up to the real home: refused. So do
  /// `project_root_markers` (the walk goes to `/`) and a forced config, which could set them.
  func testTheWalkDecides() throws {
    let project = owner + "/Projects/repo"
    try FileManager.default.createDirectory(atPath: project, withIntermediateDirectories: true)
    XCTAssertNil(try launchRefusal(project))
    XCTAssertEqual(
      try launchRefusal(project, config: "project_root_markers = [\".hg\"]\n"),
      .launchReachesRealHome(folder: project, layer: owner))
    XCTAssertEqual(try launchRefusal(project, forced: true), .launchReachesRealHome(folder: project, layer: owner))
    // CX2: under `-p`, Corc's file is a config it reads, and its user lines can name them too.
    XCTAssertEqual(
      try launchRefusal(project, profile: "project_root_markers = [\".hg\"]\n"),
      .launchReachesRealHome(folder: project, layer: owner))
    XCTAssertNil(try launchRefusal(project, profile: CodexMessageToolsProfile.contents), "Corc's own lines name none")

    try FileManager.default.createDirectory(atPath: project + "/.git", withIntermediateDirectories: true)
    try Data().write(to: URL(fileURLWithPath: project + "/.git/HEAD"))
    XCTAssertNil(try launchRefusal(project), "its own git root stops the walk")
    try FileManager.default.removeItem(atPath: project + "/.git")

    try FileManager.default.createDirectory(atPath: owner + "/.git", withIntermediateDirectories: true)
    try Data().write(to: URL(fileURLWithPath: owner + "/.git/HEAD"))
    XCTAssertEqual(try launchRefusal(project), .launchReachesRealHome(folder: project, layer: owner))
  }

  /// ⟲ The folder is judged where it really is: a link to the owner's home is refused. A folder that isn't there is
  /// left to the launch. A folder elsewhere is fine.
  func testTheLaunchFolderIsResolved() throws {
    let linked = try link("link-to-owner", to: owner)
    XCTAssertEqual(try launchRefusal(linked), .launchReachesRealHome(folder: linked, layer: owner))
    XCTAssertNil(try launchRefusal(root.appendingPathComponent("missing").path))
    let elsewhere = root.appendingPathComponent("elsewhere").path
    try FileManager.default.createDirectory(atPath: elsewhere, withIntermediateDirectories: true)
    XCTAssertNil(try launchRefusal(elsewhere))
  }

  /// ⟲ A child is Codex by its name or by being the toolchain's binary, through a link; anything else is not.
  func testACodexChildIsToldByItsNameOrItsBinary() throws {
    XCTAssertTrue(CodexTestHomeFlag.isCodex(executable: "codex", codexExecutablePath: ""))
    XCTAssertTrue(CodexTestHomeFlag.isCodex(executable: "/opt/homebrew/bin/codex", codexExecutablePath: ""))
    let binary = root.appendingPathComponent("a-wrapper").path
    try Data().write(to: URL(fileURLWithPath: binary))
    let linked = try link("another-name", to: binary)
    XCTAssertTrue(CodexTestHomeFlag.isCodex(executable: linked, codexExecutablePath: binary))
    XCTAssertFalse(CodexTestHomeFlag.isCodex(executable: "/usr/bin/git", codexExecutablePath: binary))
    XCTAssertFalse(CodexTestHomeFlag.isCodex(executable: "claude", codexExecutablePath: binary))
  }

  /// Each problem says what to pass instead.
  func testEachProblemSaysWhatToPass() {
    XCTAssertEqual(
      CodexTestHomeProblem.realHome("/x/.codex").description,
      "/x/.codex is a real Codex account's home, or inside one. Pass --corc-codex-home a test folder of its own.")
    XCTAssertEqual(
      CodexTestHomeProblem.flag(.missingPath).description,
      "--corc-codex-home needs a path. Pass --corc-codex-home followed by a full path, once.")
    XCTAssertEqual(
      CodexTestHomeProblem.noFolder("/x/t").description,
      "There is no folder at /x/t. Pass --corc-codex-home a test folder of its own.")
    XCTAssertEqual(
      CodexTestHomeProblem.launchReachesRealHome(folder: "/x/p", layer: "/x").description,
      "Corc won't start Codex in /x/p on a test home: Codex would read /x/.codex/config.toml, a real Codex account's "
        + "config, as a project layer. Use a project with its own git root, outside that folder.")
  }
}
#endif
