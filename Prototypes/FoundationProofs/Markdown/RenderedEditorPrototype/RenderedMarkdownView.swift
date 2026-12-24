import AppKit
import MarkdownEngine
import SwiftUI

public struct RenderedMarkdownSettings: Sendable, Equatable {
  public let baseFontSize: CGFloat
  public let highContrast: Bool
  public let reduceMotion: Bool

  public init(baseFontSize: CGFloat = 16, highContrast: Bool = false, reduceMotion: Bool = false) {
    self.baseFontSize = baseFontSize
    self.highContrast = highContrast
    self.reduceMotion = reduceMotion
  }
}

public enum RenderedEditorStrategy: String, Sendable, Equatable {
  case swiftMarkdownEngine
  case previewOnly
  case fullRewrite
}

public struct RenderedEditorEvaluation: Sendable, Equatable {
  public let strategy: RenderedEditorStrategy
  public let directlyEditable: Bool
  public let smallestSpanPreserved: Bool
  public let observedSource: [UInt8]
  public let usedNativeTextView: Bool

  public init(
    strategy: RenderedEditorStrategy,
    directlyEditable: Bool,
    smallestSpanPreserved: Bool,
    observedSource: [UInt8] = [],
    usedNativeTextView: Bool = false
  ) {
    self.strategy = strategy
    self.directlyEditable = directlyEditable
    self.smallestSpanPreserved = smallestSpanPreserved
    self.observedSource = observedSource
    self.usedNativeTextView = usedNativeTextView
  }

  public var passesFidelityGate: Bool { directlyEditable && smallestSpanPreserved }
}

/// Task 7d's native rendered-editor proof surface.
@MainActor
public final class RenderedMarkdownView: NSView {
  public private(set) var snapshot: DocumentSnapshot
  public let documentID: UUID
  public let settings: RenderedMarkdownSettings
  public private(set) var activatedURL: URL?
  private var engineHost: NSHostingView<NativeTextViewWrapper>?
  private var accessibilityNodes: [NSAccessibilityElement] = []

  public init(
    snapshot: DocumentSnapshot,
    documentID: UUID = UUID(),
    settings: RenderedMarkdownSettings = RenderedMarkdownSettings()
  ) {
    self.snapshot = snapshot
    self.documentID = documentID
    self.settings = settings
    super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    installCandidateView()
    rebuildAccessibilityHierarchy()
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) { nil }

  public var candidateTextView: NSTextView? {
    descendants(of: self).compactMap { $0 as? NSTextView }.first
  }
  public var semanticAccessibilityChildren: [NSAccessibilityElement] { accessibilityNodes }
  public var usesSwiftMarkdownEngine: Bool {
    guard let textView = candidateTextView else { return false }
    // MUTATION POINT 3: a preview-only/plain view must not pass the real candidate identity guard.
    return String(reflecting: type(of: textView)).contains("MarkdownEngine.NativeTextView")
  }
  public var isRenderedEditableMode: Bool {
    candidateTextView?.isEditable == true
  }

  @discardableResult
  public func replaceFromView(utf16Range: NSRange, with text: String) -> Bool {
    // MUTATION POINT 5: AppKit's UTF-16 range must cross the existing 7b bridge before it can
    // become a persisted UTF-8 source range. Treating these numbers as bytes fails beside emoji.
    guard utf16Range.location >= 0,
      let lower = TextKitOffsetBridge.utf8Offset(
        ofUTF16: utf16Range.location, in: snapshot.source),
      let upper = TextKitOffsetBridge.utf8Offset(
        ofUTF16: NSMaxRange(utf16Range), in: snapshot.source)
    else { return false }
    let range = SourceRange(startUTF8Offset: lower, endUTF8Offset: upper)
    let map = DocumentNodeMap(snapshot: snapshot)
    guard let target = Self.smallestNode(containing: range, in: map) else { return false }
    let edit = SemanticEdit(
      documentID: documentID, expectedRevision: snapshot.revision, nodeID: target.nodeID,
      operation: .replaceText(range: range, text: text))
    guard case .success(let updated) = DocumentEditor().apply(edit, to: snapshot) else {
      return false
    }
    snapshot = updated
    refreshCandidateFromSnapshot()
    rebuildAccessibilityHierarchy()
    return true
  }

  @discardableResult
  public func toggleTask(nodeID: String) -> Bool {
    toggleTask(nodeID: nodeID, expectedRevision: snapshot.revision)
  }

  private func toggleTask(nodeID: String, expectedRevision: String) -> Bool {
    // MUTATION POINT 10: an accessibility action is valid for one exact source revision.
    guard snapshot.revision == expectedRevision else { return false }
    let map = DocumentNodeMap(snapshot: snapshot)
    guard let node = map.node(nodeID), let checked = node.isChecked else { return false }
    let edit = SemanticEdit(
      documentID: documentID,
      expectedRevision: snapshot.revision,
      nodeID: nodeID,
      operation: .setTaskChecked(!checked))
    guard case .success(let updated) = DocumentEditor().apply(edit, to: snapshot) else {
      return false
    }
    snapshot = updated
    refreshCandidateFromSnapshot()
    rebuildAccessibilityHierarchy()
    return true
  }

  @discardableResult
  public func performUndo() -> Bool {
    guard let textView = candidateTextView,
      let undoManager = textView.undoManager,
      undoManager.canUndo
    else { return false }
    undoManager.undo()
    acceptCandidateText(textView.string)
    return true
  }

  @discardableResult
  public func performRedo() -> Bool {
    guard let textView = candidateTextView,
      let undoManager = textView.undoManager,
      undoManager.canRedo
    else { return false }
    undoManager.redo()
    acceptCandidateText(textView.string)
    return true
  }

  public static func evaluate(
    _ strategy: RenderedEditorStrategy,
    snapshot: DocumentSnapshot,
    replacing range: SourceRange,
    with text: String
  ) -> RenderedEditorEvaluation {
    let adapter: any RenderedEditorProofAdapter
    switch strategy {
    case .swiftMarkdownEngine:
      adapter = MarkdownEngineProofAdapter(snapshot: snapshot)
    case .previewOnly:
      adapter = PreviewOnlyProofAdapter(snapshot: snapshot)
    case .fullRewrite:
      adapter = FullRewriteProofAdapter(snapshot: snapshot)
    }
    let observed = adapter.apply(snapshot: snapshot, replacing: range, with: text)
    let expected = minimalReplacement(snapshot.source, range: range, text: text)
    // One shared fidelity predicate judges every concrete adapter. Strategy labels do not decide
    // editability or fidelity; those are observed from the adapter's real view and output bytes.
    return RenderedEditorEvaluation(
      strategy: strategy,
      directlyEditable: adapter.textView.isEditable,
      smallestSpanPreserved: observed == expected,
      observedSource: observed,
      usedNativeTextView: adapter.usesNativeTextView)
  }

  /// MUTATION POINT 11: this must return the bytes observed after the real candidate binding edit.
  /// Widening or reserializing them reddens the accepted-arm fidelity test.
  fileprivate static func observedCandidateSource(_ view: RenderedMarkdownView) -> [UInt8] {
    view.snapshot.source
  }

  // MARK: - Candidate view

  private func installCandidateView() {
    let host = NSHostingView(rootView: makeCandidateRoot())
    host.translatesAutoresizingMaskIntoConstraints = false
    addSubview(host)
    NSLayoutConstraint.activate([
      host.leadingAnchor.constraint(equalTo: leadingAnchor),
      host.trailingAnchor.constraint(equalTo: trailingAnchor),
      host.topAnchor.constraint(equalTo: topAnchor),
      host.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    engineHost = host
    layoutSubtreeIfNeeded()
    if let textView = candidateTextView {
      NotificationCenter.default.addObserver(
        self,
        selector: #selector(candidateTextDidChange(_:)),
        name: NSText.didChangeNotification,
        object: textView)
    }
    if settings.highContrast {
      candidateTextView?.textColor = .labelColor
      candidateTextView?.insertionPointColor = .labelColor
    }
    if settings.reduceMotion {
      animations = [:]
      layer?.actions = [:]
    }
    applyPresentationOverlays()
    DispatchQueue.main.async { [weak self] in self?.applyPresentationOverlays() }
  }

  private func makeCandidateRoot() -> NativeTextViewWrapper {
    var theme = MarkdownEditorTheme.default
    if settings.highContrast {
      theme.bodyText = .labelColor
      theme.mutedText = .labelColor
      theme.disabledText = .labelColor
      theme.headingMarker = .labelColor
    }
    let services = MarkdownEditorServices(images: SyntheticProofImageProvider())
    let configuration = MarkdownEditorConfiguration(
      theme: theme,
      services: services,
      rawSourceMode: false)
    let binding = Binding<String>(
      get: { [weak self] in self.map { String(decoding: $0.snapshot.source, as: UTF8.self) } ?? "" },
      set: { [weak self] in self?.acceptCandidateText($0) })
    return NativeTextViewWrapper(
      text: binding,
      configuration: configuration,
      fontName: "SF Pro",
      fontSize: settings.baseFontSize,
      documentId: documentID.uuidString,
      isEditable: true)
  }

  private func refreshCandidateFromSnapshot() {
    engineHost?.rootView = makeCandidateRoot()
    layoutSubtreeIfNeeded()
    if settings.highContrast {
      candidateTextView?.textColor = .labelColor
    }
    applyPresentationOverlays()
    DispatchQueue.main.async { [weak self] in self?.applyPresentationOverlays() }
  }

  private func acceptCandidateText(_ newText: String) {
    let oldText = String(decoding: snapshot.source, as: UTF8.self)
    guard newText != oldText,
      let change = Self.scalarSafeDifference(from: oldText, to: newText)
    else { return }
    let range = SourceRange(
      startUTF8Offset: change.oldLowerByte,
      endUTF8Offset: change.oldUpperByte)
    let map = DocumentNodeMap(snapshot: snapshot)
    guard let target = Self.smallestNode(containing: range, in: map) else {
      refreshCandidateFromSnapshot()
      return
    }
    let edit = SemanticEdit(
      documentID: documentID,
      expectedRevision: snapshot.revision,
      nodeID: target.nodeID,
      operation: .replaceText(range: range, text: change.replacement))
    switch DocumentEditor().apply(edit, to: snapshot) {
    case .success(let updated):
      snapshot = updated
      rebuildAccessibilityHierarchy()
      applyPresentationOverlays()
    case .failure:
      refreshCandidateFromSnapshot()
    }
  }

  @objc private func candidateTextDidChange(_ notification: Notification) {
    guard let textView = notification.object as? NSTextView else { return }
    acceptCandidateText(textView.string)
  }

  /// OD-2 presentation seam. The candidate supplies the live TextKit render; CommandOS adds the
  /// forge-specific presentation for the same exact front-matter bytes. GitHub keeps the engine's
  /// thematic-break/content presentation. GitLab and `both` present the protected range as visible
  /// metadata with a semantic background and monospaced font. Source characters never change.
  private func applyFlavorPresentation() {
    guard snapshot.flavor != .strictlyGitHub,
      let textView = candidateTextView,
      let storage = textView.textStorage,
      let span = SourcePreservationMap(snapshot: snapshot).spans(of: .frontMatter).first,
      let range = TextKitOffsetBridge.nsRange(
        for: SourceRange(
          startUTF8Offset: span.range.lowerBound,
          endUTF8Offset: span.range.upperBound),
        in: snapshot.source),
      NSMaxRange(range) <= storage.length
    else { return }
    // MUTATION POINT 6: ignoring `snapshot.flavor` removes these actual TextKit presentation
    // attributes; the GitHub/GitLab text-storage comparison goes RED while source bytes stay equal.
    storage.addAttributes(
      [
        .backgroundColor: NSColor.controlBackgroundColor,
        .foregroundColor: NSColor.secondaryLabelColor,
        .font: NSFont.monospacedSystemFont(
          ofSize: settings.baseFontSize * 0.9,
          weight: .regular),
      ],
      range: range)
  }

  private func applyAccessibilityPresentation() {
    guard settings.highContrast,
      let storage = candidateTextView?.textStorage,
      storage.length > 0
    else { return }
    // MUTATION POINT 9: removing this real TextKit overlay makes high contrast indistinguishable
    // from ordinary presentation and loses the contrast again after candidate restyle.
    storage.addAttributes(
      [
        .foregroundColor: NSColor.labelColor,
        .strokeColor: NSColor.labelColor,
        .strokeWidth: NSNumber(value: -2.0),
      ],
      range: NSRange(location: 0, length: storage.length))
  }

  private func applyPresentationOverlays() {
    applyFlavorPresentation()
    applyAccessibilityPresentation()
  }

  private static func scalarSafeDifference(from old: String, to new: String)
    -> (oldLowerByte: Int, oldUpperByte: Int, replacement: String)?
  {
    let oldScalars = Array(old.unicodeScalars)
    let newScalars = Array(new.unicodeScalars)
    var prefix = 0
    while prefix < oldScalars.count, prefix < newScalars.count,
      oldScalars[prefix] == newScalars[prefix]
    { prefix += 1 }
    var suffix = 0
    while suffix < oldScalars.count - prefix, suffix < newScalars.count - prefix,
      oldScalars[oldScalars.count - suffix - 1] == newScalars[newScalars.count - suffix - 1]
    { suffix += 1 }
    let oldPrefix = String(String.UnicodeScalarView(oldScalars[..<prefix]))
    let oldChangedEnd = oldScalars.count - suffix
    let oldChangedPrefix = String(String.UnicodeScalarView(oldScalars[..<oldChangedEnd]))
    let newChangedEnd = newScalars.count - suffix
    let replacement = String(String.UnicodeScalarView(newScalars[prefix..<newChangedEnd]))
    return (oldPrefix.utf8.count, oldChangedPrefix.utf8.count, replacement)
  }

  // MARK: - Live accessibility hierarchy

  private func rebuildAccessibilityHierarchy() {
    for superseded in accessibilityNodes {
      superseded.setAccessibilityParent(nil)
    }
    let source = String(decoding: snapshot.source, as: UTF8.self)
    var blocks: [NSAccessibilityElement] = []
    // Negative-control accumulator: the correct path never uses this. Mutating the paragraph branch
    // to defer links here reproduces the rejected tail-order behavior and reddens the complete-order test.
    let deferredLinks: [NSAccessibilityElement] = []
    var taskIndex = 0
    let taskNodes = DocumentNodeMap(snapshot: snapshot).nodes.filter { $0.isChecked != nil }
    let lines = source.components(separatedBy: .newlines)
    var index = 0

    if SourcePreservationMap(snapshot: snapshot).frontMatterClassification() != .none {
      let metadata = ActionAccessibilityElement()
      metadata.setAccessibilityRole(.staticText)
      metadata.setAccessibilityLabel(
        snapshot.flavor == .strictlyGitHub
          ? "GitHub thematic-break content" : "GitLab metadata source")
      metadata.setAccessibilityValue("front matter source")
      blocks.append(metadata)
    }

    while index < lines.count {
      let line = lines[index]
      if line.isEmpty || (index < 3 && source.hasPrefix("---\n")) {
        index += 1
        continue
      }
      if let heading = Self.headingText(line) {
        let element = ActionAccessibilityElement()
        element.setAccessibilityRole(.staticText)
        element.setAccessibilitySubrole(NSAccessibility.Subrole(rawValue: "AXHeading"))
        element.setAccessibilityLabel("Heading")
        element.setAccessibilityValue(heading)
        blocks.append(element)
      } else if let task = Self.taskText(line), taskIndex < taskNodes.count {
        let node = taskNodes[taskIndex]
        taskIndex += 1
        let originatingRevision = snapshot.revision
        // MUTATION POINT 2: the live checkbox must expose both a boolean value and a press action.
        let element = ActionAccessibilityElement { [weak self] in
          self?.toggleTask(
            nodeID: node.nodeID,
            expectedRevision: originatingRevision) == true
        }
        element.setAccessibilityRole(.checkBox)
        element.setAccessibilityLabel(task)
        element.setAccessibilityValue(NSNumber(value: node.isChecked ?? false))
        blocks.append(element)
      } else if Self.isTableLine(line) {
        var cursor = index
        var rows: [String] = []
        while cursor < lines.count, Self.isTableLine(lines[cursor]) {
          if let row = Self.tableRowText(lines[cursor]) { rows.append(row) }
          cursor += 1
        }
        if !rows.isEmpty {
          let element = ActionAccessibilityElement()
          element.setAccessibilityRole(.table)
          element.setAccessibilityLabel("Markdown table")
          element.setAccessibilityValue(rows.joined(separator: "; "))
          blocks.append(element)
        }
        index = cursor - 1
      } else if let structural = Self.structuralText(line) {
        let element = ActionAccessibilityElement()
        element.setAccessibilityRole(.staticText)
        element.setAccessibilityValue(structural)
        blocks.append(element)
      } else if !Self.isStructuralLine(line) {
        var paragraphLines = [line]
        var cursor = index + 1
        while cursor < lines.count, !lines[cursor].isEmpty,
          Self.headingText(lines[cursor]) == nil,
          Self.taskText(lines[cursor]) == nil,
          !Self.isStructuralLine(lines[cursor])
        {
          paragraphLines.append(lines[cursor])
          cursor += 1
        }
        let raw = paragraphLines.joined(separator: " ")
        let element = ActionAccessibilityElement()
        element.setAccessibilityRole(.staticText)
        element.setAccessibilityValue(Self.plainText(raw))
        blocks.append(element)
        // Link actions belong at the source position immediately after their containing paragraph,
        // never in a detached tail after later blocks.
        blocks.append(contentsOf: linkElements(in: raw))
        index = cursor - 1
      }
      index += 1
    }
    blocks.append(contentsOf: deferredLinks)
    // MUTATION POINT 1: every block and inline action remains in source reading order.
    accessibilityNodes = blocks
    for element in accessibilityNodes { element.setAccessibilityParent(self) }
    setAccessibilityElement(true)
    setAccessibilityRole(.group)
    setAccessibilityLabel("Rendered Markdown editor")
    setAccessibilityChildren(accessibilityNodes)
  }

  private static func headingText(_ line: String) -> String? {
    guard let space = line.firstIndex(of: " ") else { return nil }
    let marker = line[..<space]
    guard !marker.isEmpty, marker.allSatisfy({ $0 == "#" }), marker.count <= 6 else { return nil }
    return String(line[line.index(after: space)...])
  }

  private static func taskText(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    for marker in ["- [ ] ", "- [x] ", "- [X] ", "* [ ] ", "* [x] "]
    where trimmed.hasPrefix(marker) {
      return String(trimmed.dropFirst(marker.count))
    }
    return nil
  }

  private static func isStructuralLine(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix(">")
      || trimmed.hasPrefix("|") || trimmed.hasPrefix("```") || trimmed == "---"
      || trimmed.hasPrefix("<!--") || trimmed.hasPrefix("<") || trimmed.hasPrefix("[")
      || trimmed.hasPrefix(":::")
  }

  private static func isTableLine(_ line: String) -> Bool {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    return trimmed.hasPrefix("|") && trimmed.hasSuffix("|")
  }

  private static func tableRowText(_ line: String) -> String? {
    let cells = line.split(separator: "|", omittingEmptySubsequences: true)
      .map { $0.trimmingCharacters(in: .whitespaces) }
    guard !cells.isEmpty else { return nil }
    let separatorCharacters = CharacterSet(charactersIn: "-:")
    let isSeparator = cells.allSatisfy {
      !$0.isEmpty && $0.unicodeScalars.allSatisfy(separatorCharacters.contains)
    }
    return isSeparator ? nil : cells.joined(separator: ", ")
  }

  private static func structuralText(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("```") || trimmed == "---" { return nil }
    for marker in ["- ", "* ", "+ ", "> "] where trimmed.hasPrefix(marker) {
      return plainText(String(trimmed.dropFirst(marker.count)))
    }
    if isStructuralLine(line) { return trimmed }
    return nil
  }

  private static func plainText(_ source: String) -> String {
    var text = source
    if let expression = try? NSRegularExpression(pattern: "!?\\[([^]]+)\\]\\([^)]+\\)") {
      text = expression.stringByReplacingMatches(
        in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: "$1")
    }
    for marker in ["**", "__", "*", "_", "`"] {
      text = text.replacingOccurrences(of: marker, with: "")
    }
    return text
  }

  private func linkElements(in source: String) -> [NSAccessibilityElement] {
    guard let expression = try? NSRegularExpression(pattern: "\\[([^]]+)\\]\\(([^)]+)\\)") else {
      return []
    }
    let ns = source as NSString
    return expression.matches(in: source, range: NSRange(location: 0, length: ns.length)).map { match in
      let destination = URL(string: ns.substring(with: match.range(at: 2)))
      let element = ActionAccessibilityElement { [weak self] in
        self?.activatedURL = destination
        return destination != nil
      }
      element.setAccessibilityRole(.link)
      element.setAccessibilityLabel("Link")
      element.setAccessibilityValue(ns.substring(with: match.range(at: 1)))
      element.setAccessibilityURL(destination)
      return element
    }
  }

  // MARK: - Fidelity helpers

  private static func smallestNode(containing range: SourceRange, in map: DocumentNodeMap)
    -> DocumentNode?
  {
    map.nodes
      .filter {
        range.startUTF8Offset >= $0.range.lowerBound
          && range.endUTF8Offset <= $0.range.upperBound
      }
      .min { $0.range.count < $1.range.count }
  }

  private static func minimalReplacement(_ source: [UInt8], range: SourceRange, text: String)
    -> [UInt8]
  {
    guard range.startUTF8Offset >= 0,
      range.endUTF8Offset >= range.startUTF8Offset,
      range.endUTF8Offset <= source.count
    else { return source }
    return Array(source[..<range.startUTF8Offset]) + Array(text.utf8)
      + Array(source[range.endUTF8Offset...])
  }

  private func descendants(of view: NSView) -> [NSView] {
    view.subviews + view.subviews.flatMap(descendants(of:))
  }
}

@MainActor
private protocol RenderedEditorProofAdapter: AnyObject {
  var textView: NSTextView { get }
  var usesNativeTextView: Bool { get }
  func apply(snapshot: DocumentSnapshot, replacing range: SourceRange, with text: String) -> [UInt8]
}

@MainActor
private final class MarkdownEngineProofAdapter: RenderedEditorProofAdapter {
  private let renderedView: RenderedMarkdownView

  init(snapshot: DocumentSnapshot) {
    renderedView = RenderedMarkdownView(snapshot: snapshot)
    renderedView.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    renderedView.layoutSubtreeIfNeeded()
  }

  var textView: NSTextView {
    preconditionFailureIfMissing(renderedView.candidateTextView)
  }

  var usesNativeTextView: Bool {
    String(reflecting: type(of: textView)).contains("MarkdownEngine.NativeTextView")
  }

  func apply(snapshot: DocumentSnapshot, replacing range: SourceRange, with text: String) -> [UInt8] {
    guard let nsRange = TextKitOffsetBridge.nsRange(for: range, in: snapshot.source) else {
      return snapshot.source
    }
    textView.setSelectedRange(nsRange)
    textView.insertText(text, replacementRange: nsRange)
    return RenderedMarkdownView.observedCandidateSource(renderedView)
  }
}

@MainActor
private final class PreviewOnlyProofAdapter: RenderedEditorProofAdapter {
  let textView: NSTextView

  init(snapshot: DocumentSnapshot) {
    textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    textView.string = String(decoding: snapshot.source, as: UTF8.self)
    textView.isEditable = false
  }

  var usesNativeTextView: Bool { false }

  func apply(snapshot: DocumentSnapshot, replacing range: SourceRange, with text: String) -> [UInt8] {
    // A preview refuses the edit attempt and therefore exposes its unchanged source as observation.
    guard textView.isEditable,
      let nsRange = TextKitOffsetBridge.nsRange(for: range, in: snapshot.source)
    else { return Array(textView.string.utf8) }
    textView.insertText(text, replacementRange: nsRange)
    return Array(textView.string.utf8)
  }
}

@MainActor
private final class FullRewriteProofAdapter: RenderedEditorProofAdapter {
  let textView: NSTextView

  init(snapshot: DocumentSnapshot) {
    textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    textView.string = String(decoding: snapshot.source, as: UTF8.self)
    textView.isEditable = true
  }

  var usesNativeTextView: Bool { false }

  func apply(snapshot: DocumentSnapshot, replacing range: SourceRange, with text: String) -> [UInt8] {
    guard let nsRange = TextKitOffsetBridge.nsRange(for: range, in: snapshot.source) else {
      return snapshot.source
    }
    textView.setSelectedRange(nsRange)
    textView.insertText(text, replacementRange: nsRange)
    return DocumentSnapshot(
      utf8String: textView.string,
      flavor: snapshot.flavor).reserializedSource()
  }
}

@MainActor
private func preconditionFailureIfMissing<T>(_ value: T?) -> T {
  guard let value else {
    preconditionFailure("MarkdownEngine adapter did not produce its NativeTextView")
  }
  return value
}

/// Offline deterministic image service for the proof corpus. The fictional `image.png` reference
/// becomes a tiny in-memory RGBA bitmap; no file, network, account, or external renderer is used.
private struct SyntheticProofImageProvider: EmbeddedImageProvider {
  func image(for reference: EmbeddedImageRequest) -> NSImage? {
    guard reference.name == "image.png"
        || reference.name == "https://example.invalid/assets/flow.png",
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: 2,
        pixelsHigh: 2,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 8,
        bitsPerPixel: 32),
      let bytes = bitmap.bitmapData
    else { return nil }
    let pixels: [UInt8] = [
      0x2F, 0x6F, 0xD3, 0xFF, 0x7B, 0xB4, 0xFF, 0xFF,
      0x7B, 0xB4, 0xFF, 0xFF, 0x2F, 0x6F, 0xD3, 0xFF,
    ]
    for index in pixels.indices { bytes[index] = pixels[index] }
    let image = NSImage(size: NSSize(width: 24, height: 16))
    image.addRepresentation(bitmap)
    return image
  }

  func fingerprint() -> AnyHashable { "commandos-synthetic-image-v1" }
}

@MainActor
private final class ActionAccessibilityElement: NSAccessibilityElement {
  /// NSAccessibility's Objective-C callback is imported nonisolated even though AppKit invokes it
  /// on the main thread. This immutable closure is therefore exposed only to that override, which
  /// immediately re-establishes the main-actor precondition.
  private let action: (@MainActor @Sendable () -> Bool)?

  init(action: (@MainActor @Sendable () -> Bool)? = nil) {
    self.action = action
    super.init()
  }

  nonisolated override func accessibilityPerformPress() -> Bool {
    let operation = action
    return MainActor.assumeIsolated { operation?() ?? false }
  }
}
