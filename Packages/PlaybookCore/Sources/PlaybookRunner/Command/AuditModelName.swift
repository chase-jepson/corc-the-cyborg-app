import Foundation

/// The model goes on an audit CLI's command line as one argument, so it must be a plain resolved
/// name: a letter or digit first (never a `-` the CLI would read as a flag), then letters, digits and
/// `. _ - [ ]`, at most 64 characters. `default` must already be resolved (D13). The same rule as
/// `PlaybookParser`'s, checked again where the argv is built.
enum AuditModelName {
  static let maximumLength = 64

  static func problem(_ model: String) -> AuditCommandError? {
    let scalars = model.unicodeScalars
    let isPlain = (1...maximumLength).contains(scalars.count)
      && scalars.first.map(isASCIIAlphanumeric) == true
      && scalars.allSatisfy { isASCIIAlphanumeric($0) || "._-[]".unicodeScalars.contains($0) }
    return isPlain && model != "default" ? nil : .invalidModel(model)
  }

  private static func isASCIIAlphanumeric(_ scalar: Unicode.Scalar) -> Bool {
    ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
  }
}
