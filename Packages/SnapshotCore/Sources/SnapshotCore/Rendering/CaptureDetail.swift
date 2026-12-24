import AppKit

/// How much of a capture is not its most common color. A capture that failed silently (the whole
/// window drawn as its background) is near zero; the emptiest real window (a Settings tab with an
/// empty form) still has its toolbar, buttons and labels.
public enum CaptureDetail {
  /// Below this share a shot is treated as blank and the run fails. Measured: a blanked window 0.003;
  /// the emptiest real shots (Settings ▸ Terminal and Editor, dark) 0.015.
  public static let blankThreshold = 0.006

  /// The share of sampled pixels (every `step`th in each direction) whose color, at 5 bits per channel,
  /// is not the image's most common one.
  public static func share(of rep: NSBitmapImageRep, step: Int = 3) -> Double {
    var counts: [UInt32: Int] = [:]
    var total = 0
    for x in stride(from: 0, to: rep.pixelsWide, by: step) {
      for y in stride(from: 0, to: rep.pixelsHigh, by: step) {
        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
        let key =
          (UInt32(color.redComponent * 31) << 15) | (UInt32(color.greenComponent * 31) << 10)
          | (UInt32(color.blueComponent * 31) << 5) | UInt32(color.alphaComponent * 31)
        counts[key, default: 0] += 1
        total += 1
      }
    }
    guard total > 0, let dominant = counts.values.max() else { return 0 }
    return 1 - Double(dominant) / Double(total)
  }
}
