import Darwin
import Foundation
import LifecycleProtocol

// Shared process-identity helpers, compiled into the app, the Session Host, and the test target
// (the same multi-target-source pattern as HostRegistry.swift). Keeping one copy avoids drift in the
// validation the plan requires before signaling any process.

/// The proof Application Support directory, created if absent.
func proofSupportDirectory() throws -> URL {
  let base = try FileManager.default.url(
    for: .applicationSupportDirectory,
    in: .userDomainMask,
    appropriateFor: nil,
    create: true
  )
  let directory = base.appendingPathComponent(
    ProofIdentifiers.appSupportDirectoryName, isDirectory: true)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory
}

/// The wall-clock start time (seconds) of a PID, or 0 if it cannot be read. Combined with the PID
/// this distinguishes a live process from a recycled PID.
func processStartTimeSeconds(pid: pid_t) -> UInt64 {
  var info = proc_bsdinfo()
  let size = Int32(MemoryLayout<proc_bsdinfo>.size)
  let got = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size)
  guard got == size else { return 0 }
  return UInt64(info.pbi_start_tvsec)
}

/// The live, resolved executable path of a PID (for example `/bin/sh` resolves to `/bin/bash`), or
/// nil if the process is gone. Recording and comparing this — not a hardcoded launch path — lets
/// Stop All fail closed on a recycled PID.
func executablePath(pid: pid_t) -> String? {
  var buffer = [CChar](repeating: 0, count: 4096)
  let length = proc_pidpath(pid, &buffer, 4096)
  return length > 0 ? String(cString: buffer) : nil
}
