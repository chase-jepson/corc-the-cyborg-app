import Darwin
import Foundation

/// One run's state, on the run's own thread: the deadline loop, then the stop, sweep and reap.
struct BoundedRun {
  let spec: BoundedProcessSpec
  let control: BoundedProcessControl
  let hooks: BoundedProcessHooks
  let uptime: @Sendable () -> TimeInterval
  let didSweep: @Sendable (ProcessStartIdentity) -> Void
  let child: SpawnedChild
  private var tree: ProcessTreeTracker
  private var input: InputWriter
  private var output: OutputReader
  private var lines: LineSplitter?
  private var deadline: TimeInterval
  private var lastTreeRefresh: TimeInterval
  private var drainStarted: Date?
  /// Why the loop ended while the child still ran.
  private var stop: BoundedProcessStop?

  init(
    spec: BoundedProcessSpec, control: BoundedProcessControl, hooks: BoundedProcessHooks,
    uptime: @escaping @Sendable () -> TimeInterval, didSweep: @escaping @Sendable (ProcessStartIdentity) -> Void,
    child: SpawnedChild
  ) {
    self.spec = spec
    self.control = control
    self.hooks = hooks
    self.uptime = uptime
    self.didSweep = didSweep
    self.child = child
    tree = ProcessTreeTracker(root: child.identity)
    input = InputWriter(
      descriptor: child.stdin, data: spec.standardInput, closesAtEnd: spec.inputEnd == .afterInput)
    output = OutputReader(
      stdout: child.stdout, stderr: child.stderr, stdoutLimit: spec.stdoutLimit, stderrLimit: spec.stderrLimit)
    lines = hooks.didReadLine == nil ? nil : LineSplitter(maximumLength: BoundedProcess.maximumLineLength)
    deadline = uptime() + spec.timeout
    lastTreeRefresh = -.infinity
  }

  mutating func loop() {
    while !(child.hasExited && output.isDrained) {
      if let reason = pendingStop() {
        stop = reason
        return
      }
      refreshTreeIfDue()
      let chunk = output.pollOnce(input: &input)
      if !chunk.isEmpty, deliver(chunk) {
        stop = .hookKilled
        return
      }
      if child.hasExited, !output.isDrained, drainStarted == nil { drainStarted = Date() }
      // A grandchild may hold the pipes open after the child exits; do not wait on it for long.
      if let drainStarted, Date().timeIntervalSince(drainStarted) > BoundedProcess.drainGrace { return }
    }
  }

  /// Stops a child that still runs, sweeps the tree, reaps the child and drains what is left.
  mutating func stopAndReap() -> BoundedProcessResult {
    // Decided before stdin closes: a child that exits on that EOF was still stopped.
    let isRunning = !child.hasExited
    input.close()
    if isRunning {
      stopRunningChild(reason: stop ?? .deadline)
    } else {
      stop = nil
    }
    return sweepAndReap()
  }

  /// Ends a child that a stop reached before its resume. It has run no instruction, so it has
  /// nothing to clean up and gets no SIGTERM grace: the sweep's SIGKILL ends it at once.
  mutating func killUnresumed() -> BoundedProcessResult {
    stop = control.isKillRequested ? .killRequested : .stopRequested
    input.close()
    return sweepAndReap()
  }

  /// SIGKILL to what is left of the tree, then the reap, and the output still in the pipes.
  private mutating func sweepAndReap() -> BoundedProcessResult {
    // Not reported: what this last look finds gets the SIGKILL now, so nothing is left to put on
    // record, and a run that already ended must not fail on a record it no longer needs.
    tree.refresh()
    signalTree(SIGKILL)
    child.waitUntilExited()
    hooks.willReap(child.identity)
    killUntilNothingIsAlive()
    let termination = child.reap()
    let rest = output.sweep()
    if !rest.isEmpty { _ = deliver(rest) }
    if let last = lines?.flush() { _ = hooks.didReadLine?(last) }
    SpawnedChild.closeAll([child.stdout, child.stderr])
    return BoundedProcessResult(
      identity: child.identity, termination: termination, spawnError: nil, stop: stop,
      stdout: output.stdout, stderr: output.stderr, standardInputBytesWritten: input.bytesWritten)
  }

  private func pendingStop() -> BoundedProcessStop? {
    if control.isKillRequested { return .killRequested }
    if control.isStopRequested { return .stopRequested }
    if uptime() >= deadline { return .deadline }
    return nil
  }

  private mutating func stopRunningChild(reason: BoundedProcessStop) {
    stop = reason
    guard reason != .hookKilled, reason != .killRequested else {
      signalTree(SIGKILL)
      return
    }
    signalTree(SIGTERM)
    // A stopped child keeps a SIGTERM it handles pending until it runs again. SIGCONT lets the
    // handler run now (a shell's kill does the same).
    signalTree(SIGCONT)
    if !child.waitForExit(timeout: spec.killGrace, control: control) { signalTree(SIGKILL) }
  }

  /// SIGKILL to the group and the recorded tree, pass after pass, until nothing in them is alive or
  /// `killSweepBudget` has passed (`ProcessTreeTracker.killUntilNothingIsAlive`, which a pane's
  /// retirement shares). Runs last before the reap: until then the child's pid, and so its group id,
  /// cannot name anyone else, and the later the last pass, the fewer late forks it can miss.
  private mutating func killUntilNothingIsAlive() {
    let child = child
    let didSweep = didSweep
    tree.killUntilNothingIsAlive(
      budget: BoundedProcess.killSweepBudget, interval: BoundedProcess.killSweepInterval,
      signalRoot: { child.signalChildAndGroup(SIGKILL) }, afterPass: { didSweep(child.identity) })
  }

  /// The child, its group and every recorded descendant outside it.
  private func signalTree(_ signal: Int32) {
    child.signalChildAndGroup(signal)
    tree.signalDescendants(signal)
  }

  /// On the real clock, not the injected deadline clock: a test that freezes the deadline must not
  /// freeze the tree watch.
  private mutating func refreshTreeIfDue() {
    let now = BoundedProcess.awakeUptime()
    guard now - lastTreeRefresh >= BoundedProcess.treeRefreshInterval else { return }
    lastTreeRefresh = now
    report(tree.refresh())
  }

  /// Hands newly recorded descendants to the hook; a look that found none is not news.
  private func report(_ recorded: [ProcessStartIdentity]) {
    guard !recorded.isEmpty else { return }
    hooks.didRecordDescendants(recorded)
  }

  /// Hands new stdout to the hooks and applies what they decide. True when a hook wants a kill.
  private mutating func deliver(_ chunk: Data) -> Bool {
    if let lineHook = hooks.didReadLine, var splitter = lines {
      let complete = splitter.take(chunk)
      lines = splitter
      for line in complete where apply(lineHook(line)) { return true }
    }
    if let stdoutHook = hooks.didReadStdout, apply(stdoutHook(output.stdout)) { return true }
    return false
  }

  private mutating func apply(_ decision: BoundedProcessDecision) -> Bool {
    switch decision {
    case .proceed:
      return false
    case .finish(let grace):
      input.close()
      deadline = min(deadline, uptime() + grace)
      return false
    case .kill:
      return true
    }
  }
}
