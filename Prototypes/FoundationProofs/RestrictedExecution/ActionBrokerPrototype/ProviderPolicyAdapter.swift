import Foundation
import Darwin

public enum ProviderPolicyError: Error, Sendable, Equatable {
  case invalidControlValue
  case canonicalizationUnavailable
}

/// Provider-offline policy adapter for the CommandOS-owned outer confinement layer.
public struct ProviderPolicyAdapter: Sendable {
  public init() {}

  public func seatbeltProfile(grantedRoot: String, productsRoot: String) throws -> String {
    guard Self.containsNoControls(grantedRoot), Self.containsNoControls(productsRoot) else {
      throw ProviderPolicyError.invalidControlValue
    }
    let granted = Self.quote(grantedRoot)
    let canonicalGranted = Self.quote(
      try Self.canonicalPath(grantedRoot))
    let products = Self.quote(productsRoot)
    let canonicalProducts = Self.quote(
      try Self.canonicalPath(productsRoot))
    let approvedSource = Self.quote(
      URL(fileURLWithPath: grantedRoot).appendingPathComponent("source.txt").path)
    let canonicalApprovedSource = Self.quote(
      try Self.canonicalPath(
        URL(fileURLWithPath: grantedRoot).appendingPathComponent("source.txt").path))
    return """
      (version 1)
      (deny default)
      (import "system.sb")
      (allow process-exec)
      (allow process-fork)
      (allow signal (target self))
      (allow sysctl-read)
      (allow mach-lookup)
      (allow ipc-posix*)
      (allow file-read-metadata)
      (allow file-read* file-map-executable
        (subpath "/Applications/Xcode.app/Contents/Developer/Toolchains")
        (subpath \(products))
        (subpath \(canonicalProducts)))
      (allow file-read*
        (subpath \(granted))
        (subpath \(canonicalGranted))
        (literal \(approvedSource))
        (literal \(canonicalApprovedSource)))
      (allow file-write*
        (subpath \(granted))
        (subpath \(canonicalGranted)))
      """
  }

  private static func quote(_ value: String) -> String {
    "\"" + value.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "\"", with: "\\\"") + "\""
  }

  private static func canonicalPath(_ value: String) throws -> String {
    guard let pointer = realpath(value, nil) else {
      throw ProviderPolicyError.canonicalizationUnavailable
    }
    defer { free(pointer) }
    return String(cString: pointer)
  }

  private static func containsNoControls(_ value: String) -> Bool {
    !value.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
  }
}
