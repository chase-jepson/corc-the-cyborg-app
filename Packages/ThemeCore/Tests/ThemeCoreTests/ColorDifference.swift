import Foundation
import ThemeCore

/// CIEDE2000 between two sRGB colors (D65), the Sharma/Wu/Dalal formulation. Test support: palettes
/// are checked for colors a person can tell apart, which contrast ratios do not measure.
enum ColorDifference {
  static func deltaE2000(_ first: ThemeColor, _ second: ThemeColor) -> Double {
    let (l1, a1, b1) = lab(first)
    let (l2, a2, b2) = lab(second)
    let meanChroma = (hypot(a1, b1) + hypot(a2, b2)) / 2
    let g = 0.5 * (1 - sqrt(pow(meanChroma, 7) / (pow(meanChroma, 7) + pow(25, 7))))
    let (a1p, a2p) = ((1 + g) * a1, (1 + g) * a2)
    let (c1, c2) = (hypot(a1p, b1), hypot(a2p, b2))
    func hue(_ b: Double, _ a: Double) -> Double {
      guard a != 0 || b != 0 else { return 0 }
      let degrees = atan2(b, a) * 180 / .pi
      return degrees < 0 ? degrees + 360 : degrees
    }
    let (h1, h2) = (hue(b1, a1p), hue(b2, a2p))
    let dL = l2 - l1
    let dC = c2 - c1
    var dh = 0.0
    if c1 * c2 != 0 {
      dh = h2 - h1
      if dh > 180 { dh -= 360 } else if dh < -180 { dh += 360 }
    }
    let dH = 2 * sqrt(c1 * c2) * sin(dh * .pi / 360)
    let meanL = (l1 + l2) / 2
    let meanC = (c1 + c2) / 2
    var meanH = h1 + h2
    if c1 * c2 != 0 {
      meanH = abs(h1 - h2) <= 180 ? (h1 + h2) / 2 : (h1 + h2 < 360 ? (h1 + h2 + 360) / 2 : (h1 + h2 - 360) / 2)
    }
    func rad(_ degrees: Double) -> Double { degrees * .pi / 180 }
    let t = 1 - 0.17 * cos(rad(meanH - 30)) + 0.24 * cos(rad(2 * meanH)) + 0.32 * cos(rad(3 * meanH + 6))
      - 0.20 * cos(rad(4 * meanH - 63))
    let theta = 30 * exp(-pow((meanH - 275) / 25, 2))
    let rc = 2 * sqrt(pow(meanC, 7) / (pow(meanC, 7) + pow(25, 7)))
    let sl = 1 + 0.015 * pow(meanL - 50, 2) / sqrt(20 + pow(meanL - 50, 2))
    let sc = 1 + 0.045 * meanC
    let sh = 1 + 0.015 * meanC * t
    let rt = -sin(rad(2 * theta)) * rc
    let (x, y, z) = (dL / sl, dC / sc, dH / sh)
    return sqrt(x * x + y * y + z * z + rt * y * z)
  }

  private static func lab(_ color: ThemeColor) -> (Double, Double, Double) {
    func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
    let (r, g, b) = (linear(color.red), linear(color.green), linear(color.blue))
    let x = (0.4124564 * r + 0.3575761 * g + 0.1804375 * b) / 0.95047
    let y = 0.2126729 * r + 0.7151522 * g + 0.0721750 * b
    let z = (0.0193339 * r + 0.1191920 * g + 0.9503041 * b) / 1.08883
    func f(_ t: Double) -> Double { t > 216.0 / 24389 ? cbrt(t) : (24389.0 / 27 * t + 16) / 116 }
    let (fx, fy, fz) = (f(x), f(y), f(z))
    return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
  }
}
