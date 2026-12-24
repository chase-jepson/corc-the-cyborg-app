import Darwin
import Foundation

/// Reads the kernel's process table: a process's children, this user's processes, and the
/// environment a process was started with. Every read fails safe — what can't be read is reported as
/// absent, never guessed — because the launch sweep kills on what these say (PP3, A4).
///
/// Measured on macOS 27 (2026-10-01): `KERN_PROCARGS2` gives another process's environment only for
/// binaries that are not part of the OS. For an OS binary (`/bin/sh`, `/bin/sleep`, `/bin/zsh`,
/// `/usr/bin/perl`) a non-root caller gets the arguments and no environment; node, the Xcode python
/// and a locally built binary (ad hoc or hardened) show theirs. A zombie or another user's process
/// can't be read at all (EINVAL). The environment is the one at exec: a process that unsets a
/// variable still shows it; only a new exec with the variable left out drops it.
public enum ProcessTable {
  /// Children read per parent at first. A tree watch looks at every recorded process 10 times a
  /// second, so the buffer stays small until a parent fills it.
  static let childCapacity = 256
  /// Past this many children of one parent, the rest are not read.
  static let maximumChildCapacity = 16_384

  /// The processes whose parent is `parent` now, zombies included (`proc_listchildpids`, which
  /// returns a count). A full buffer is read again with more room.
  public static func children(of parent: Int32) -> [Int32] {
    children(of: parent, capacity: childCapacity)
  }

  static func children(of parent: Int32, capacity initial: Int) -> [Int32] {
    guard parent > 0 else { return [] }
    var capacity = initial
    while true {
      var pids = [Int32](repeating: 0, count: capacity)
      let count = pids.withUnsafeMutableBytes { raw in
        proc_listchildpids(parent, raw.baseAddress, Int32(raw.count))
      }
      guard count > 0 else { return [] }
      if Int(count) < capacity || capacity >= maximumChildCapacity {
        return Array(pids.prefix(min(Int(count), capacity))).filter { $0 > 0 }
      }
      capacity *= 4
    }
  }

  /// Every process in process group `group` now (`proc_listpids` with `PROC_PGRP_ONLY`); nil when the list can't be read whole. A group signal reaches each one, whatever its
  /// parent: a `git` that left a hook's tree but kept the hook's group is here (lane-mark14 item 2).
  public static func members(ofGroup group: Int32) -> [Int32]? {
    guard group > 0 else { return nil }
    var capacity = 64
    for _ in 0..<4 {
      var pids = [Int32](repeating: 0, count: capacity)
      let bytes = pids.withUnsafeMutableBytes { raw in
        proc_listpids(UInt32(PROC_PGRP_ONLY), UInt32(group), raw.baseAddress, Int32(raw.count))
      }
      guard bytes >= 0 else { return nil }
      let count = Int(bytes) / MemoryLayout<Int32>.size
      if count < capacity { return pids.prefix(count).filter { $0 > 0 } }
      capacity *= 4
    }
    return nil
  }

  /// Every process whose user is `uid`; nil when the kernel's list can't be read whole.
  /// `proc_listpids` returns bytes, and only an estimate when asked for the size, so a full buffer
  /// is read again with more room.
  public static func processes(ofUser uid: uid_t) -> [Int32]? {
    let estimate = proc_listpids(UInt32(PROC_UID_ONLY), UInt32(uid), nil, 0)
    guard estimate > 0 else { return nil }
    var capacity = Int(estimate) / MemoryLayout<Int32>.size + 64
    for _ in 0..<3 {
      var pids = [Int32](repeating: 0, count: capacity)
      let bytes = pids.withUnsafeMutableBytes { raw in
        proc_listpids(UInt32(PROC_UID_ONLY), UInt32(uid), raw.baseAddress, Int32(raw.count))
      }
      guard bytes > 0 else { return nil }
      let count = Int(bytes) / MemoryLayout<Int32>.size
      if count < capacity { return pids.prefix(count).filter { $0 > 0 } }
      capacity *= 2
    }
    return nil
  }

  /// This user's processes whose environment holds exactly `entry` (`NAME=value`), never this
  /// process; nil when the process list can't be read. A process whose environment can't be read is
  /// not listed. Each is read the same before and after its environment, so the environment is that
  /// process's; `whenFound` gets each one the moment it is found, so a caller can stop it before the
  /// rest of the scan (which reads every process of the user) is done.
  public static func processes(
    carrying entry: String, whenFound: (ProcessStartIdentity) -> Void = { _ in }
  ) -> [ProcessStartIdentity]? {
    guard let pids = processes(ofUser: getuid()) else { return nil }
    var reader = EnvironmentReader()
    let me = getpid()
    var found: [ProcessStartIdentity] = []
    for pid in pids where pid > 1 && pid != me {
      guard let before = ProcessStartIdentity.read(pid: pid), reader.environment(of: pid)?.contains(entry) == true,
        let after = ProcessStartIdentity.read(pid: pid), after.isSameProcess(as: before)
      else { continue }
      found.append(after)
      whenFound(after)
    }
    return found
  }

  /// The environment `pid` was started with; nil when it can't be read. An OS binary reads as no
  /// environment at all (see above).
  public static func environment(of pid: Int32) -> [String]? {
    var reader = EnvironmentReader()
    return reader.environment(of: pid)
  }

  /// The file name of the executable `pid` runs now (`proc_pidpath`'s last part); nil when it can't be read (gone, a zombie, another
  /// user's). A process that `exec`s another program reads as that program from then on.
  public static func executableName(of pid: Int32) -> String? {
    guard pid > 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let length = Int(proc_pidpath(pid, &buffer, UInt32(buffer.count)))
    guard length > 0 else { return nil }
    let bytes = buffer.prefix(min(length, buffer.count)).prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
    let name = URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self)).lastPathComponent
    return name.isEmpty ? nil : name
  }

  /// The arguments `pid` was started with, the program's own name first (`argv`); nil when they can't be
  /// read. An OS binary shows them too (only its environment is hidden, see above). They are the ones at
  /// exec: a process that rewrites its own `argv` still shows the old ones.
  public static func arguments(of pid: Int32) -> [String]? {
    var reader = EnvironmentReader()
    return reader.arguments(of: pid)
  }

  /// `KERN_PROCARGS2` with one buffer for many reads (the kernel's limit, 1 MB on macOS 27).
  struct EnvironmentReader {
    private var buffer: [UInt8] = []

    mutating func environment(of pid: Int32) -> [String]? {
      read(pid) { ProcessTable.environment(fromProcessArguments: $0) }
    }

    mutating func arguments(of pid: Int32) -> [String]? {
      read(pid) { ProcessTable.arguments(fromProcessArguments: $0) }
    }

    private mutating func read(_ pid: Int32, _ parse: (UnsafeRawBufferPointer) -> [String]?) -> [String]? {
      guard pid > 0 else { return nil }
      if buffer.isEmpty { buffer = [UInt8](repeating: 0, count: ProcessTable.argumentLimit) }
      var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
      var size = buffer.count
      let status = buffer.withUnsafeMutableBytes { raw in
        sysctl(&mib, UInt32(mib.count), raw.baseAddress, &size, nil, 0)
      }
      guard status == 0, size <= buffer.count else { return nil }
      return buffer.withUnsafeBytes { raw in parse(UnsafeRawBufferPointer(rebasing: raw.prefix(size))) }
    }
  }

  /// `KERN_ARGMAX`: the most a process's arguments and environment can take.
  static let argumentLimit: Int = {
    var mib: [Int32] = [CTL_KERN, KERN_ARGMAX]
    var value: Int32 = 0
    var size = MemoryLayout<Int32>.size
    guard sysctl(&mib, 2, &value, &size, nil, 0) == 0, value > 0 else { return 1_048_576 }
    return Int(value)
  }()

  /// The environment strings in a `KERN_PROCARGS2` buffer: `argc` (Int32), the exec path, NUL
  /// padding, `argc` arguments, then the environment up to an empty string (what follows is the
  /// kernel's own `apple` strings). nil when the buffer does not have that shape. An argument that is
  /// empty reads as padding, which shifts the count onto the environment: entries are lost, never
  /// gained, so an argument is never read as an environment entry. A last string with no NUL is cut
  /// off and dropped.
  static func environment(fromProcessArguments bytes: UnsafeRawBufferPointer) -> [String]? {
    guard let parts = parts(ofProcessArguments: bytes) else { return nil }
    let end = bytes.count
    var index = parts.environmentStart
    var environment: [String] = []
    while index < end, bytes[index] != 0, let entryEnd = endOfString(in: bytes, from: index) {
      environment.append(String(decoding: UnsafeRawBufferPointer(rebasing: bytes[index..<entryEnd]), as: UTF8.self))
      index = entryEnd + 1
    }
    return environment
  }

  /// The `argc` arguments in a `KERN_PROCARGS2` buffer, in order; nil when the buffer does not have that
  /// shape. A first argument that is empty reads as padding (see `environment(fromProcessArguments:)`), so
  /// the list then starts one late and ends in an environment entry: a caller that matches the whole list
  /// against a known shape never takes that for a match of a shorter one.
  static func arguments(fromProcessArguments bytes: UnsafeRawBufferPointer) -> [String]? {
    parts(ofProcessArguments: bytes)?.arguments
  }

  /// A `KERN_PROCARGS2` buffer's arguments, and where its environment starts.
  private static func parts(
    ofProcessArguments bytes: UnsafeRawBufferPointer
  ) -> (arguments: [String], environmentStart: Int)? {
    let end = bytes.count
    guard end >= MemoryLayout<Int32>.size else { return nil }
    let argc = Int(bytes.loadUnaligned(as: Int32.self))
    guard argc >= 0, argc < end else { return nil }
    guard let pathEnd = endOfString(in: bytes, from: MemoryLayout<Int32>.size) else { return nil }
    var index = pathEnd + 1
    while index < end, bytes[index] == 0 { index += 1 }
    var arguments: [String] = []
    for _ in 0..<argc {
      guard let argumentEnd = endOfString(in: bytes, from: index) else { return nil }
      arguments.append(String(decoding: UnsafeRawBufferPointer(rebasing: bytes[index..<argumentEnd]), as: UTF8.self))
      index = argumentEnd + 1
    }
    return (arguments, index)
  }

  /// The index of the NUL that ends the string at `start`; nil when there is none.
  private static func endOfString(in bytes: UnsafeRawBufferPointer, from start: Int) -> Int? {
    var index = start
    while index < bytes.count {
      if bytes[index] == 0 { return index }
      index += 1
    }
    return nil
  }
}
