import CommandOSShell
import Darwin
import Foundation

/// The launch sweep's reach past a crashed run's recorded CLI and its group (PP3, O5, A4). A process
/// is the run's — and may be signalled — only when one of these proves it, each checked against the
/// kernel's start time again right before every signal:
///
/// - `run.json` recorded it (the CLI, or a descendant its tree watch saw) and its start time still
///   matches. A reused pid with another start time is a stranger.
/// - It carries the run's environment tag (`RunProcessTree.environmentEntry`, a fresh UUID).
/// - It is a child of a process proven by these rules, found by walking the tree again now: one
///   started after the run's last look, or after the crash.
///
/// Each proven process is stopped (SIGSTOP) the moment it is proven — the recorded ones before the
/// tag scan, which reads every process of the user, and each tagged one as the scan finds it — so it
/// can start nothing the walk would miss; scan and walk repeat until a round finds nothing new.
/// Then every proven process but the recorded CLI gets SIGKILL, with the group it leads if it leads
/// its own (no stranger can join a group whose leader lives). The recorded CLI stays stopped for
/// `RunProcessReaper`, which ends it and its group by the A5 rules. Never signalled: launchd, this
/// process, or this process's group.
///
/// Honest limits, measured on macOS 27: the tag is seen only on a binary outside the OS (node,
/// python, a Rust or Go CLI) — the kernel shows an OS binary's environment (`/bin/sh`, `perl`) to
/// root only — and only on a process that kept the environment it started with. A process that
/// left the recorded tree and shows no tag is not found.
enum RunTreeSweep {
  struct Result: Equatable, Sendable {
    /// Processes SIGKILLed besides the recorded CLI, by pid.
    let killed: [Int32]
    /// What the sweep could not look for, as full sentences: they go to the log and to the run's
    /// record.
    let notes: [String]
  }

  /// The user's processes that carry `entry`, each handed over the moment it is found
  /// (`ProcessTable.processes(carrying:whenFound:)`; tests look at the processes at that moment).
  typealias TagScan = (String, (ProcessStartIdentity) -> Void) -> [ProcessStartIdentity]?

  /// Rounds of tag scan and walk, at most. A round finds the children started before their parents
  /// stopped, so a tree that is still forking is caught within a few.
  static let maximumRounds = 6
  /// Between rounds, so a fork already under way when its parent stopped has finished and shows.
  static let settleTime: Duration = .milliseconds(25)

  static func killDescendants(
    of record: PlaybookRunRecord, scan: TagScan = { ProcessTable.processes(carrying: $0, whenFound: $1) }
  ) async -> Result {
    var notes = gaps(in: record)
    let entry = record.processTree?.environmentEntry
    var proven: [Int32: ProcessStartIdentity] = [:]
    for recorded in [record.process].compactMap({ $0 }) + (record.processTree?.descendants ?? []) {
      if let live = livingIdentity(of: recorded) { proven[live.pid] = live }
    }
    // Before anything slow: the tag scan reads every process of the user (~15 ms with 650), and a
    // proven process left running meanwhile could start one that escapes (review MED-1).
    proven.values.forEach { signal($0, SIGSTOP) }
    for round in 0..<maximumRounds {
      let before = proven.count
      if let entry {
        let listed = scan(entry) { found in
          guard proven[found.pid] == nil else { return }
          proven[found.pid] = found
          signal(found, SIGSTOP)
        }
        if listed == nil, round == 0 {
          notes.append("The launch sweep could not read the process list, so it looked for the audit's processes by run.json only.")
        }
      }
      walk(&proven)
      guard !proven.isEmpty, round == 0 || proven.count > before else { break }
      try? await Task.sleep(for: settleTime)
    }
    var killed: [Int32] = []
    for identity in proven.values where record.process.map(identity.isSameProcess) != true {
      let wasRunning = RunProcessReaper.isRunning(identity.pid)
      if signal(identity, SIGKILL), wasRunning { killed.append(identity.pid) }
    }
    return Result(killed: killed.sorted(), notes: notes)
  }

  /// What `run.json` says the sweep can't fully look for (review L3).
  private static func gaps(in record: PlaybookRunRecord) -> [String] {
    guard let tree = record.processTree else { return [] }
    var gaps: [String] = []
    if tree.environmentEntry == nil {
      gaps.append(
        "The launch sweep could not look for the audit's processes by its environment tag: the tag in run.json is not one a run makes.")
    }
    if tree.unrecordedDescendants > 0 {
      gaps.append(
        "\(tree.unrecordedDescendants) of the audit's processes were never recorded (run.json keeps \(RunProcessTree.descendantLimit) at most), so the launch sweep may have missed some.")
    }
    return gaps
  }

  /// Adds every child of a proven process that still is that process, their children, and so on;
  /// each is stopped as it is found, and read only while its parent is still that parent.
  private static func walk(_ proven: inout [Int32: ProcessStartIdentity]) {
    var queue = Array(proven.values)
    while let parent = queue.popLast() {
      guard livingIdentity(of: parent) != nil else { continue }
      for pid in ProcessTable.children(of: parent.pid) where proven[pid] == nil {
        guard let child = ProcessStartIdentity.read(pid: pid, parent: parent.pid) else { continue }
        proven[pid] = child
        signal(child, SIGSTOP)
        queue.append(child)
      }
    }
  }

  /// Sends `signal` to `identity` while it is still that process and may be signalled; a process
  /// that leads its own group gets it as a group too. Returns whether it was sent.
  @discardableResult
  static func signal(_ identity: ProcessStartIdentity, _ signal: Int32) -> Bool {
    guard let live = livingIdentity(of: identity) else { return false }
    Darwin.kill(live.pid, signal)
    if live.processGroupID == live.pid { killpg(live.pid, signal) }
    return true
  }

  /// The process `recorded` names now, when it is still that one (same start time), and is not
  /// launchd, this process, or in this process's group.
  static func livingIdentity(of recorded: ProcessStartIdentity) -> ProcessStartIdentity? {
    guard recorded.pid > 1, recorded.pid != getpid(), let live = ProcessStartIdentity.read(pid: recorded.pid),
      live.isSameProcess(as: recorded), live.processGroupID > 1, live.processGroupID != getpgrp()
    else { return nil }
    return live
  }
}
