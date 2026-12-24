import Foundation

/// The frame around a write's body (`PromptBody`), as the writer makes it and as a prompt record shows
/// it (V1h delta 2). The start line carries the body's size, so a record proves on its own that the body
/// arrived whole: Claude 2.1.295 can lose the head of a paste (its start marker split after `ESC`) or the
/// 1,022 characters after a stall of 2 s or more inside it, and a body nonce found in one frame line only,
/// or with the wrong size between the two, once read as "delivered".
///
/// - Start: `Corc body <nonce> starts (<N> non-space characters)`, then a line break. It may follow
///   the preface with no break: Codex and a logged-out Claude store the two pastes run together.
/// - End: a line break, `Corc body <nonce> ends`, then a line break or the record's end. Either
///   line break may be CR LF.
/// - Writers say `Corc body`. Readers also accept `CommandOS body` (`CorcWords.bodyFrame`): a record or a
///   queue an older build framed keeps the old words, and the same nonce and size checks hold for both.
/// - N counts the characters between the two lines that are not whitespace: a CLI that changes line
///   breaks, tabs or spaces still matches; a lost read (about 1 KB) never does. Characters are counted as
///   if each TAB were a space (V1i S2): Claude 2.1.295 turns a TAB into 4 spaces, and a combining mark
///   after it then joins a space. (Its other count-changing edit, `<pasted_content` stored as
///   `<\pasted_content`, the sanitizer makes first: `PromptSanitizer`.)
/// - Outside every whole frame, a literal `[200~` or `[201~` — a paste marker whose `ESC` the CLI took as
///   the Escape key — means a paste broke: no body counts (fail closed). Inside one it is the body's text.
///
/// The check reads the record's UTF-8 bytes, and its work grows with the record's length only
/// (review-cl1b S1): a start line meets only the nearest end line of its nonce below it, and the sizes
/// come from one pass over the text the frames span.
enum BodyFrame {
  typealias Bytes = UnsafeBufferPointer<UInt8>

  /// `prefix` is the words a writer says. Only a test passes another (`CorcWords.bodyFrame.legacy`): it replays a
  /// capture an older build made.
  static func startLine(_ nonce: String, size: Int, prefix: String = BodyFrame.prefix) -> String {
    "\(prefix)\(nonce)\(startWord)\(size)\(sizeWords)"
  }

  static func endLine(_ nonce: String, prefix: String = BodyFrame.prefix) -> String { "\(prefix)\(nonce)\(endWord)" }

  /// What the start line counts: the characters that are not whitespace, each TAB read as a space.
  static func size<Text: StringProtocol>(of text: Text) -> Int {
    tabsAsSpaces(text).reduce(0) { $1.isWhitespace ? $0 : $0 + 1 }
  }

  /// `text` with each TAB a space, scalar by scalar: Foundation's `replacingOccurrences` leaves a TAB
  /// that a combining mark follows. Both are one UTF-8 byte, so offsets stay the same.
  private static func tabsAsSpaces<Text: StringProtocol>(_ text: Text) -> String {
    var scalars = String.UnicodeScalarView()
    scalars.append(contentsOf: text.unicodeScalars.lazy.map { $0 == "\t" ? " " : $0 })
    return String(scalars)
  }

  static let pasteMarkerTexts = ["[200~", "[201~"]

  private static let prefix = CorcWords.bodyFrame.current
  private static let startWord = " starts ("
  private static let sizeWords = " non-space characters)"
  private static let endWord = " ends"

  /// Both spellings of the prefix, as a reader looks for them (`CorcWords.bodyFrame`).
  private static let prefixesBytes = CorcWords.bodyFrame.accepted.map { Array($0.utf8) }
  private static let linesAndPrefixesBytes = CorcWords.bodyFrame.accepted.map { Array("\n\($0)".utf8) }
  private static let startWordBytes = Array(startWord.utf8)
  private static let sizeWordsBytes = Array(sizeWords.utf8)
  private static let endWordBytes = Array(endWord.utf8)
  /// The words after a nonce that put it in a frame line, whole or not.
  private static let framingWords = [Array(" starts".utf8), endWordBytes]
  private static let pasteMarkers = pasteMarkerTexts.map { Array($0.utf8) }
  private static let lineFeed: UInt8 = 0x0A
  private static let carriageReturn: UInt8 = 0x0D
  /// The most digits a start line's size is read with.
  private static let maxSizeDigits = 7

  /// One whole hex run in a record (`PromptMarkers`), by its UTF-8 byte offsets.
  struct Run {
    let start: Int
    let end: Int
    let marker: String
  }

  /// Every marker run that sits in a frame line, whole or not, in text order: "Corc body " (or the old "CommandOS body ") right
  /// before it, or " starts" / " ends" right after it. One lost span, however placed, leaves one of the
  /// two (review-v1h). Found by searching for those words: a text without them costs one quick pass.
  static func framedRuns(in bytes: Bytes) -> [Run] {
    var byStart: [Int: Run] = [:]
    for prefixBytes in prefixesBytes {
      for at in occurrences(of: prefixBytes, in: bytes) {
        if let run = PromptMarkers.run(startingAt: at + prefixBytes.count, in: bytes) { byStart[run.start] = run }
      }
    }
    for word in framingWords {
      for at in occurrences(of: word, in: bytes) {
        let after = at + word.count
        guard after == bytes.count || !PromptMarkers.isWordByte(bytes[after]),
          let run = PromptMarkers.run(endingAt: at, in: bytes)
        else { continue }
        byStart[run.start] = run
      }
    }
    return byStart.values.sorted { $0.start < $1.start }
  }

  /// The framed markers (lowercased) `bytes` holds whole: a start line and, after it, the nearest end line
  /// of the same nonce, with the start line's size between them — and no broken paste outside every such
  /// frame. Only the nearest end can close a start: a body never holds an end line (the sanitizer prefixes
  /// every line that reads like Corc's), so a farther one is never its own. A start line whose size is
  /// over what a body can hold (`PromptSanitizer.maxBodyBytes`) is never whole.
  static func wholeMarkers(of framed: [Run], in bytes: Bytes) -> Set<String> {
    var endsByMarker: [String: [End]] = [:]
    for run in framed {
      if let end = end(of: run, in: bytes) { endsByMarker[run.marker, default: []].append(end) }
    }
    let pairs: [(start: Start, end: End)] = framed.compactMap { run in
      guard let start = start(of: run, in: bytes), start.size <= PromptSanitizer.maxBodyBytes,
        let ends = endsByMarker[run.marker], let end = nearest(ends, atOrAfter: start.innerStart)
      else { return nil }
      return (start, end)
    }
    let counts = nonSpaceCounts(over: pairs.map { $0.start.innerStart..<$0.end.innerEnd }, in: bytes)
    var whole = Set<String>()
    var spans: [Range<Int>] = []
    for (start, end) in pairs {
      guard let before = counts[start.innerStart], let through = counts[end.innerEnd], through - before == start.size
      else { continue }
      whole.insert(start.marker)
      spans.append(start.lineStart..<end.lineEnd)
    }
    return hasPasteMarker(bytes, outside: spans) ? [] : whole
  }

  private struct Start {
    let marker: String
    let size: Int
    let lineStart: Int
    let innerStart: Int
  }

  private struct End {
    let marker: String
    let innerEnd: Int
    let lineEnd: Int
  }

  /// `run` as a start line's nonce: the prefix before it; " starts (", the size and its words, and a line
  /// break after it.
  private static func start(of run: Run, in bytes: Bytes) -> Start? {
    guard let prefixBytes = prefixesBytes.first(where: { follows($0, before: run.start, in: bytes) }),
      let afterWord = skip(startWordBytes, from: run.end, in: bytes)
    else { return nil }
    var index = afterWord
    var size = 0
    while index < bytes.count, index - afterWord < maxSizeDigits, PromptMarkers.isDigitByte(bytes[index]) {
      size = size * 10 + Int(bytes[index] &- 0x30)
      index += 1
    }
    guard index > afterWord, let afterSize = skip(sizeWordsBytes, from: index, in: bytes),
      let lineBreak = skip([lineFeed], from: afterSize, in: bytes) ?? skip([carriageReturn, lineFeed], from: afterSize, in: bytes)
    else { return nil }
    return Start(marker: run.marker, size: size, lineStart: run.start - prefixBytes.count, innerStart: lineBreak)
  }

  /// `run` as an end line's nonce: a line break and the prefix before it, " ends" and a line break or the
  /// record's end after it.
  private static func end(of run: Run, in bytes: Bytes) -> End? {
    guard let lineAndPrefixBytes = linesAndPrefixesBytes.first(where: { follows($0, before: run.start, in: bytes) }),
      let lineEnd = skip(endWordBytes, from: run.end, in: bytes),
      lineEnd == bytes.count || bytes[lineEnd] == lineFeed || bytes[lineEnd] == carriageReturn
    else { return nil }
    return End(marker: run.marker, innerEnd: run.start - lineAndPrefixBytes.count, lineEnd: lineEnd)
  }

  /// The first of `ends` (in text order) whose inner end is at or after `offset`.
  private static func nearest(_ ends: [End], atOrAfter offset: Int) -> End? {
    var low = 0
    var high = ends.count
    while low < high {
      let middle = (low + high) / 2
      if ends[middle].innerEnd < offset { low = middle + 1 } else { high = middle }
    }
    return low < ends.count ? ends[low] : nil
  }

  /// For each bound of `spans`: how many non-whitespace characters come before it, counted from the start
  /// of the merged stretch of text it lies in. Each stretch is walked once, so many spans over the same
  /// text cost no more than one. A bound inside a CR LF (an end line after CR LF) gets the count after it:
  /// CR LF is whitespace.
  private static func nonSpaceCounts(over spans: [Range<Int>], in bytes: Bytes) -> [Int: Int] {
    let bounds = Set(spans.flatMap { [$0.lowerBound, $0.upperBound] }).sorted()
    var counts: [Int: Int] = [:]
    var next = 0
    for stretch in merged(spans) {
      var offset = stretch.lowerBound
      var count = 0
      func record(through limit: Int) {
        while next < bounds.count, bounds[next] <= limit {
          counts[bounds[next]] = count
          next += 1
        }
      }
      let text = Bytes(rebasing: bytes[stretch])
      if text.allSatisfy({ $0 < 0x80 }) {
        // ASCII: every byte is a character of its own, but CR LF, which is whitespace like its two bytes.
        for byte in text {
          record(through: offset)
          offset += 1
          if !isASCIIWhitespace(byte) { count += 1 }
        }
      } else {
        // A TAB and a space are one byte each: the offsets stay the record's.
        for character in tabsAsSpaces(String(decoding: text, as: UTF8.self)) {
          record(through: offset)
          offset += character.utf8.count
          if !character.isWhitespace { count += 1 }
        }
      }
      record(through: stretch.upperBound)
    }
    return counts
  }

  /// `Character.isWhitespace` for an ASCII character: tab, line feed, vertical tab, form feed, CR, space.
  static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte &- 0x09 < 5
  }

  /// `ranges` joined where they overlap or touch, in order.
  private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
    var joined: [Range<Int>] = []
    for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
      if let last = joined.last, range.lowerBound <= last.upperBound {
        joined[joined.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
      } else {
        joined.append(range)
      }
    }
    return joined
  }

  /// `word` ends right at `index`.
  private static func follows(_ word: [UInt8], before index: Int, in bytes: Bytes) -> Bool {
    index >= word.count && matches(word, at: index - word.count, in: bytes)
  }

  /// The index after `word` when it starts at `index`.
  private static func skip(_ word: [UInt8], from index: Int, in bytes: Bytes) -> Int? {
    index + word.count <= bytes.count && matches(word, at: index, in: bytes) ? index + word.count : nil
  }

  private static func matches(_ word: [UInt8], at index: Int, in bytes: Bytes) -> Bool {
    for (offset, byte) in word.enumerated() where bytes[index + offset] != byte { return false }
    return true
  }

  /// Every place `word` starts in `bytes`, in order (libc's `memmem`).
  private static func occurrences(of word: [UInt8], in bytes: Bytes) -> [Int] {
    guard let base = bytes.baseAddress, !word.isEmpty, bytes.count >= word.count else { return [] }
    var found: [Int] = []
    word.withUnsafeBytes { needle in
      var from = 0
      while from + word.count <= bytes.count,
        let hit = memmem(base + from, bytes.count - from, needle.baseAddress, needle.count)
      {
        let at = UnsafePointer(hit.assumingMemoryBound(to: UInt8.self)) - base
        found.append(at)
        from = at + 1
      }
    }
    return found
  }

  /// A literal paste marker outside every one of `spans`.
  private static func hasPasteMarker(_ bytes: Bytes, outside spans: [Range<Int>]) -> Bool {
    var gaps: [Range<Int>] = []
    var from = 0
    for span in merged(spans) {
      gaps.append(from..<span.lowerBound)
      from = span.upperBound
    }
    gaps.append(from..<bytes.count)
    return gaps.contains { gap in pasteMarkers.contains { contains($0, in: Bytes(rebasing: bytes[gap])) } }
  }

  private static func contains(_ word: [UInt8], in bytes: Bytes) -> Bool {
    guard let base = bytes.baseAddress, bytes.count >= word.count else { return false }
    return word.withUnsafeBytes { memmem(base, bytes.count, $0.baseAddress, $0.count) != nil }
  }
}
