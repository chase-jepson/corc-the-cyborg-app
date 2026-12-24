import Darwin
import Foundation

/// Runs `MCPServer` over stdin and stdout, one request at a time, until stdin ends or stdout breaks.
/// Only protocol lines go to stdout.
public enum MCPStdio {
  /// A longer input line is answered with a parse error and skipped.
  public static let maximumLineBytes = 4 * 1024 * 1024

  public static func serve(_ server: MCPServer, input: Int32 = STDIN_FILENO, output: Int32 = STDOUT_FILENO) {
    var reader = LineReader(descriptor: input, cap: maximumLineBytes)
    while let item = reader.next() {
      let response: Data?
      switch item {
      case .line(let line):
        response = wait { await server.handle(line: line) }
      case .tooLong:
        response = wait { await server.handle(line: Data()) }
      }
      if let response, !DescriptorIO.writeAll(response, to: output) { return }
    }
  }

  /// Runs `work` to its end on another thread while this one waits.
  private static func wait(_ work: @escaping @Sendable () async -> Data?) -> Data? {
    let box = ResultBox()
    let done = DispatchSemaphore(value: 0)
    Task.detached {
      box.value = await work()
      done.signal()
    }
    done.wait()
    return box.value
  }

  private final class ResultBox: @unchecked Sendable {
    var value: Data?
  }
}

/// Splits a descriptor's bytes into lines (newline and a trailing CR dropped; empty lines skipped).
struct LineReader {
  enum Item: Equatable {
    case line(Data)
    /// A line longer than the cap; its bytes are dropped up to its newline.
    case tooLong
  }

  let descriptor: Int32
  let cap: Int
  private var pending = Data()
  private var isSkipping = false
  private var isAtEnd = false

  init(descriptor: Int32, cap: Int) {
    self.descriptor = descriptor
    self.cap = cap
  }

  mutating func next() -> Item? {
    while true {
      if let newline = pending.firstIndex(of: 0x0A) {
        var line = Data(pending[pending.startIndex..<newline])
        pending = Data(pending[pending.index(after: newline)...])
        if isSkipping {
          isSkipping = false
          continue
        }
        if line.count > cap { return .tooLong }
        if line.last == 0x0D { line.removeLast() }
        if line.isEmpty { continue }
        return .line(line)
      }
      if pending.count > cap {
        pending = Data()
        if !isSkipping {
          isSkipping = true
          return .tooLong
        }
      }
      if isAtEnd { return nil }
      var buffer = [UInt8](repeating: 0, count: 64 * 1024)
      let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
      if count < 0, errno == EINTR { continue }
      if count <= 0 {
        isAtEnd = true
        // A last line without a newline still counts.
        if !pending.isEmpty, !isSkipping { pending.append(0x0A) }
        continue
      }
      pending.append(contentsOf: buffer[0..<count])
    }
  }
}
