import Darwin
import Foundation

/// The helper's own threads: a large stack, and an alternate signal stack so a crash handler still
/// runs after a stack overflow. A secondary thread's default stack is 512 KB, which a recursive decode
/// of deeply nested input can exhaust (`JSONDepth` refuses such input first; this is the second wall).
enum Worker {
  static let stackBytes = 16 * 1024 * 1024
  static let signalStackBytes = 256 * 1024

  /// Runs `work` on a new 16 MB thread that has its own signal stack.
  static func start(_ work: @escaping @Sendable () -> Void) {
    let thread = Thread {
      installSignalStack()
      work()
    }
    thread.stackSize = stackBytes
    thread.start()
  }

  /// Gives the calling thread an alternate signal stack (`sigaltstack` is per thread). Never freed: the
  /// helper process ends soon after.
  static func installSignalStack() {
    guard let memory = malloc(signalStackBytes) else { return }
    var stack = stack_t(ss_sp: memory, ss_size: signalStackBytes, ss_flags: 0)
    sigaltstack(&stack, nil)
  }
}

/// The signals a crash raises — a bad access, a stack overflow, a Swift trap (`fatalError`, a failed
/// unwrap), an abort — and one handler for all of them, run on the alternate signal stack.
enum CrashSignals {
  static let numbers: [Int32] = [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE, SIGSYS]

  /// Installs `handler` for every crash signal (`SA_ONSTACK`); returns the actions it replaced.
  @discardableResult
  static func handle(with handler: @escaping @convention(c) (Int32) -> Void) -> [(Int32, sigaction)] {
    numbers.map { number in
      var action = sigaction()
      action.__sigaction_u.__sa_handler = handler
      action.sa_flags = SA_ONSTACK
      sigemptyset(&action.sa_mask)
      var previous = sigaction()
      sigaction(number, &action, &previous)
      return (number, previous)
    }
  }

  static func restore(_ previous: [(Int32, sigaction)]) {
    for (number, action) in previous {
      var action = action
      sigaction(number, &action, nil)
    }
  }
}
