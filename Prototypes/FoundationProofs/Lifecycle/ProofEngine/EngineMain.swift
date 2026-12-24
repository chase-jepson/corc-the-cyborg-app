import Foundation
import LifecycleProtocol

// Entry point for the launchd-managed engine agent. It listens on the proof Mach service and
// validates every peer before honoring a mutating call.

@main
enum EngineMain {
  static func main() {
    // Peer identity is always enforced. The negative-control RED is captured by a source revert of
    // the enforcement block (see the 2b report), not a runtime flag.
    let delegate = EngineService(enforcePeerIdentity: true)
    let listener = NSXPCListener(machServiceName: ProofIdentifiers.machServiceName)
    listener.delegate = delegate
    listener.resume()
    RunLoop.current.run()
  }
}
