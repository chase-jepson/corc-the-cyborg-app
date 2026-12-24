import Foundation

/// The words a question and a Help section are compared on (item 8): case and accents folded, split at
/// every character that is not an ASCII letter or digit, common English words dropped, and each word cut
/// to a light stem so "messaging" and "messages", "rotate" and "rotates" meet.
enum CorcTerms {
  static func terms(_ text: String) -> [String] {
    let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased()
    var terms: [String] = []
    var word = ""
    func flush() {
      if word.count >= 2, !stopWords.contains(word) { terms.append(stem(word)) }
      word = ""
    }
    for scalar in folded.unicodeScalars {
      if scalar.isASCII, CharacterSet.alphanumerics.contains(scalar) {
        word.unicodeScalars.append(scalar)
      } else {
        flush()
      }
    }
    flush()
    return terms
  }

  /// Plural and verb endings, then a final `e`: `messages`/`messaging` → `messag`, `running` → `run`.
  static func stem(_ word: String) -> String {
    var w = word
    if w.count > 4, w.hasSuffix("ies") {
      w = String(w.dropLast(3)) + "y"
    } else if w.hasSuffix("sses") {
      w = String(w.dropLast(2))
    } else if w.count > 5, w.hasSuffix("ing") {
      w = undoubled(String(w.dropLast(3)))
    } else if w.count > 4, w.hasSuffix("ed") {
      w = undoubled(String(w.dropLast(2)))
    } else if w.count > 3, w.hasSuffix("es"), let third = w.dropLast(2).last, "sxz".contains(third) {
      w = String(w.dropLast(2))
    } else if w.count > 3, w.hasSuffix("s"), !w.hasSuffix("ss"), !w.hasSuffix("us") {
      w = String(w.dropLast())
    }
    if w.count > 3, w.hasSuffix("e") { w = String(w.dropLast()) }
    return w
  }

  /// `runn` → `run`; a double `l` or `s` stays (`install`, `pass`).
  private static func undoubled(_ word: String) -> String {
    let letters = Array(word)
    guard letters.count > 2, letters[letters.count - 1] == letters[letters.count - 2], !"ls".contains(letters.last!)
    else { return word }
    return String(letters.dropLast())
  }

  static let stopWords: Set<String> = [
    "a", "an", "the", "is", "are", "was", "were", "be", "been", "being", "am", "i", "me", "my", "mine", "you", "your",
    "yours", "we", "our", "it", "its", "this", "that", "these", "those", "to", "of", "in", "on", "at", "by", "for",
    "with", "from", "into", "onto", "about", "as", "and", "or", "but", "if", "so", "than", "then", "there", "here",
    "do", "does", "did", "doing", "done", "how", "what", "why", "when", "where", "which", "who", "whom", "whose",
    "can", "could", "will", "would", "should", "shall", "may", "might", "must", "just", "only", "also", "get", "got",
    "gets", "let", "lets", "make", "makes", "any", "some", "all", "every", "each", "one", "ones", "thing", "things",
    "stuff", "not", "no", "yes", "still", "now", "new", "old", "up", "down", "out", "off", "over", "again", "very",
    "really", "much", "many", "more", "most", "own", "same", "other", "have", "has", "had", "having", "want", "wants",
    "need", "needs", "like", "say", "says", "said", "see", "seen", "go", "goes", "went", "use", "used", "using", "im",
    "ive", "dont", "doesnt", "isnt", "cant", "wont", "they", "them", "their", "thats", "whats",
  ]
}
