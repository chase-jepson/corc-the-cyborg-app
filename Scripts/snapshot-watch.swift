// Watches a snapshot run from outside the app (Scripts/snapshot.sh builds and starts it).
//
//   snapshot-watch <pid>
//
// Every 100 ms while <pid> runs it records how many of the process's windows the window server has on
// screen, every window any other process puts on screen that was not there when the run began (a
// permission or Keychain prompt belongs to another process), whether the process is the frontmost
// app, every file it has open under the real home (a sample: the watcher runs with the real home, and
// the app must only use its run folder; AppKit's own read-only look into the input-method folders is
// listed apart), and every process descended from it (session panes run in
// their own sessions, so once the app exits they no longer point back to it). When <pid> exits, or
// on SIGTERM, it prints one summary line per fact; snapshot.sh judges them and ends any descendant
// still running.
import AppKit
import Darwin

let pollInterval: TimeInterval = 0.1

guard CommandLine.arguments.count == 2, let target = pid_t(CommandLine.arguments[1]) else {
  FileHandle.standardError.write(Data("usage: snapshot-watch <pid>\n".utf8))
  exit(64)
}

func isRunning(_ pid: pid_t) -> Bool {
  kill(pid, 0) == 0 || errno == EPERM
}

/// The window server's layer for the pointer: it puts small windows there as the cursor changes.
let cursorLayer = Int(CGWindowLevelForKey(.cursorWindow))
/// The processes that draw system prompts: Keychain and authorization (SecurityAgent), notification
/// permission (UserNotificationCenter), and "open this app?"-style questions (CoreServicesUIAgent).
let promptOwners: Set<String> = ["SecurityAgent", "UserNotificationCenter", "CoreServicesUIAgent"]

func onScreenWindows() -> [[String: Any]] {
  CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
}

func owner(_ window: [String: Any]) -> pid_t? {
  (window[kCGWindowOwnerPID as String] as? Int).map(pid_t.init)
}

func number(_ window: [String: Any]) -> Int {
  window[kCGWindowNumber as String] as? Int ?? -1
}

func describe(_ window: [String: Any]) -> String {
  let name = window[kCGWindowOwnerName as String] as? String ?? "?"
  let layer = window[kCGWindowLayer as String] as? Int ?? 0
  let bounds = window[kCGWindowBounds as String] as? [String: Any] ?? [:]
  let size = "\(bounds["Width"] as? Int ?? 0)x\(bounds["Height"] as? Int ?? 0)"
  return "\(name) pid=\(owner(window).map(String.init) ?? "?") layer=\(layer) size=\(size)"
}

/// Every process's parent, from the kernel's process table.
func parents() -> [pid_t: pid_t] {
  var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
  var size = 0
  guard sysctl(&mib, 4, nil, &size, nil, 0) == 0 else { return [:] }
  let stride = MemoryLayout<kinfo_proc>.stride
  var table = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
  size = table.count * stride
  guard sysctl(&mib, 4, &table, &size, nil, 0) == 0 else { return [:] }
  var result: [pid_t: pid_t] = [:]
  for entry in table.prefix(size / stride) {
    result[entry.kp_proc.p_pid] = entry.kp_eproc.e_ppid
  }
  return result
}

/// One file `pid` has open.
struct OpenFile {
  let path: String
  let isReadOnlyDirectory: Bool
}

/// The real home's folders AppKit's text input system reads for any app (a read-only handle on the
/// folder itself, now and then); anything else under the real home still counts.
let systemReadFolders = ["Library/Input Methods", "Library/Keyboard Layouts"]

/// The files `pid` has open right now.
func openFiles(of pid: pid_t) -> [OpenFile] {
  let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
  guard size > 0 else { return [] }
  let count = Int(size) / MemoryLayout<proc_fdinfo>.stride
  var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: count)
  let filled = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &descriptors, size)
  return descriptors.prefix(Int(filled) / MemoryLayout<proc_fdinfo>.stride).compactMap { descriptor in
    guard descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return nil }
    var info = vnode_fdinfowithpath()
    let infoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
    guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, infoSize) == infoSize else {
      return nil
    }
    let path = withUnsafeBytes(of: info.pvip.vip_path) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
    let isDirectory = (info.pvip.vip_vi.vi_stat.vst_mode & S_IFMT) == S_IFDIR
    // FWRITE (0x2) in the descriptor's open flags: opened for writing.
    let isWritable = info.pfi.fi_openflags & 0x2 != 0
    return OpenFile(path: path, isReadOnlyDirectory: isDirectory && !isWritable)
  }
}

func descendants(of root: pid_t) -> Set<pid_t> {
  let parentOf = parents()
  var found: Set<pid_t> = []
  var frontier: Set<pid_t> = [root]
  while !frontier.isEmpty {
    let children = Set(parentOf.filter { frontier.contains($0.value) }.map(\.key)).subtracting(found)
    found.formUnion(children)
    frontier = children
  }
  return found
}

let realHome = NSHomeDirectory() + "/"
let frontmostBefore = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
var realHomeFiles: Set<String> = []
var systemReads: Set<String> = []
var seenWindows = Set(onScreenWindows().map(number))
var newWindows: [String] = []
var promptWindows = 0

// snapshot.sh stops the watcher with SIGTERM when it is interrupted: still print what was seen.
var isStopping = false
signal(SIGTERM, SIG_IGN)
let stopSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
stopSource.setEventHandler { isStopping = true }
stopSource.resume()
var polls = 0
var onScreenMaximum = 0
var frontmostPolls = 0
var seen: Set<pid_t> = []
while isRunning(target), !isStopping {
  polls += 1
  let windows = onScreenWindows()
  onScreenMaximum = max(onScreenMaximum, windows.filter { owner($0) == target }.count)
  for window in windows where !seenWindows.contains(number(window)) {
    seenWindows.insert(number(window))
    if owner(window) != target, window[kCGWindowLayer as String] as? Int != cursorLayer {
      newWindows.append(describe(window))
      if promptOwners.contains(window[kCGWindowOwnerName as String] as? String ?? "") { promptWindows += 1 }
    }
  }
  if NSWorkspace.shared.frontmostApplication?.processIdentifier == target { frontmostPolls += 1 }
  seen.formUnion(descendants(of: target))
  for file in openFiles(of: target) where file.path.hasPrefix(realHome) {
    let isSystemRead =
      file.isReadOnlyDirectory && systemReadFolders.contains(String(file.path.dropFirst(realHome.count)))
    if isSystemRead { systemReads.insert(file.path) } else { realHomeFiles.insert(file.path) }
  }
  // Lets NSWorkspace take in app-activation changes between polls.
  RunLoop.main.run(until: Date().addingTimeInterval(pollInterval))
}
let frontmostAfter = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "none"
print("polls=\(polls)")
print("on_screen_max=\(onScreenMaximum)")
print("frontmost_polls=\(frontmostPolls)")
print("frontmost_before=\(frontmostBefore)")
print("frontmost_after=\(frontmostAfter)")
print("new_windows=\(newWindows.count)")
print("prompt_windows=\(promptWindows)")
newWindows.prefix(20).forEach { print("new_window=\($0)") }
print("real_home_files=\(realHomeFiles.count)")
realHomeFiles.sorted().prefix(10).forEach { print("real_home_file=\($0)") }
print("real_home_system_reads=\(systemReads.count)")
systemReads.sorted().forEach { print("real_home_system_read=\($0)") }
print("descendants=\(seen.sorted().map(String.init).joined(separator: " "))")
