import Foundation

/// One PNG a run writes.
public struct SnapshotShot: Equatable, Sendable {
  public let surface: SnapshotSurface
  public let appearance: SnapshotAppearance
  /// The window size in points; nil for a surface that has its own fixed size (Settings, Help).
  public let size: SnapshotSize?

  public init(surface: SnapshotSurface, appearance: SnapshotAppearance, size: SnapshotSize?) {
    self.surface = surface
    self.appearance = appearance
    self.size = size
  }

  /// `workspace-1280x820-light.png`, `settings-general-dark.png`, `help-light.png`.
  public var fileName: String {
    let parts = [surface.fileStem, size?.description, appearance.rawValue].compactMap { $0 }
    return parts.joined(separator: "-") + ".png"
  }
}

public enum SnapshotPlan {
  /// Every shot of `spec`: appearance by appearance (the app switches appearance once per group),
  /// surfaces in spec order, the workspace and Playbooks once per size.
  public static func shots(for spec: SnapshotSpec) -> [SnapshotShot] {
    spec.appearances.flatMap { appearance in
      spec.surfaces.flatMap { surface -> [SnapshotShot] in
        surface.takesWindowSizes
          ? spec.workspaceSizes.map { SnapshotShot(surface: surface, appearance: appearance, size: $0) }
          : [SnapshotShot(surface: surface, appearance: appearance, size: nil)]
      }
    }
  }
}
