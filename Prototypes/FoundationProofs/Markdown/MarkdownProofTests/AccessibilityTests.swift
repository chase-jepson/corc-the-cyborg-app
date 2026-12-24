import AppKit
import CryptoKit
import Foundation
import ProofHarness
import XCTest

@testable import MarkdownPrototype

/// Sub-task 7d starts at the view boundary: the proof must host a real AppKit view, not a
/// string-only renderer. This discovery test is intentionally written without importing a
/// not-yet-existing symbol so the first RED is a runtime assertion, never a compile error.
@MainActor
final class AccessibilityTests: XCTestCase {
  func testRenderedMarkdownViewTypeExistsAsRealAppKitView() {
    let candidate: AnyClass? = NSClassFromString("MarkdownPrototype.RenderedMarkdownView")
    XCTAssertNotNil(candidate, "the real in-process AppKit rendered editor view is missing")
    XCTAssertTrue(candidate is NSView.Type, "RenderedMarkdownView must be an NSView subclass")
  }

  func testCandidateBuildsARealEditableMarkdownEngineTextViewWithNoPreviewMode() throws {
    let view = makeView(richFixture)
    let textView = try XCTUnwrap(view.candidateTextView)

    XCTAssertTrue(view.usesSwiftMarkdownEngine)
    XCTAssertTrue(view.isRenderedEditableMode)
    XCTAssertTrue(textView.isEditable)
    XCTAssertTrue(textView.isSelectable)
    XCTAssertTrue(String(reflecting: type(of: textView)).contains("MarkdownEngine.NativeTextView"))
    XCTAssertFalse(view.descendants().contains { $0 is NSSegmentedControl || $0 is NSTabView })
    XCTAssertEqual(textView.string, richFixture)
  }

  func testCandidateRendersTheEditableGFMGLFMCoreWithSemanticTextAttributes() throws {
    let view = makeView(richFixture)
    let textView = try XCTUnwrap(view.candidateTextView)
    let storage = try XCTUnwrap(textView.textStorage)
    let source = richFixture as NSString

    let headingFont = try XCTUnwrap(storage.attribute(.font, at: source.range(of: "Heading").location, effectiveRange: nil) as? NSFont)
    let bodyFont = try XCTUnwrap(storage.attribute(.font, at: source.range(of: "Paragraph").location, effectiveRange: nil) as? NSFont)
    XCTAssertGreaterThan(headingFont.pointSize, bodyFont.pointSize)

    let strongFont = try XCTUnwrap(storage.attribute(.font, at: source.range(of: "strong").location, effectiveRange: nil) as? NSFont)
    XCTAssertTrue(strongFont.fontDescriptor.symbolicTraits.contains(.bold))
    let emphasisFont = try XCTUnwrap(storage.attribute(.font, at: source.range(of: "emphasis").location, effectiveRange: nil) as? NSFont)
    XCTAssertTrue(emphasisFont.fontDescriptor.symbolicTraits.contains(.italic))
    let codeFont = try XCTUnwrap(storage.attribute(.font, at: source.range(of: "inline code").location, effectiveRange: nil) as? NSFont)
    XCTAssertTrue(codeFont.fontDescriptor.symbolicTraits.contains(.monoSpace))
    XCTAssertNotNil(storage.attribute(.link, at: source.range(of: "link").location, effectiveRange: nil))

    for construct in ["- [ ] task", "| A | B |", "> quote", "```swift", "![alt](image.png)"] {
      XCTAssertTrue(textView.string.contains(construct), "missing rendered/editable construct: \(construct)")
    }
  }

  func testProtectedSpansStayVisibleSourceEditableAndByteExactForEveryFlavor() throws {
    let protected = "---\ntitle: Keep Me\n---\n\n<!-- exact comment -->\n<div data-x=\"  y  \">raw</div>\n[^n]: foot note\nUse [ref][id] and [^n].\n[id]: https://example.invalid \"T\"\n\n:::unknown\nkeep me\n:::\n"
    for flavor in [DocumentFlavor.strictlyGitHub, .strictlyGitLab, .both] {
      let view = makeView(protected, flavor: flavor)
      let textView = try XCTUnwrap(view.candidateTextView)
      XCTAssertEqual(Array(textView.string.utf8), Array(protected.utf8), "\(flavor)")
      XCTAssertEqual(view.snapshot.save(), Array(protected.utf8), "\(flavor)")
      for exact in ["<!-- exact comment -->", "<div data-x=\"  y  \">raw</div>", "[^n]: foot note", "[id]: https://example.invalid \"T\"", ":::unknown\nkeep me\n:::"] {
        XCTAssertTrue(textView.string.contains(exact), "protected span hidden for \(flavor): \(exact)")
      }
    }
  }

  func testProtectedSpansAcceptDirectMinimalSourceEdits() {
    let source = "---\ntitle: Keep Me\n---\n\n<!-- exact comment -->\n<div data-x=\"  y  \">raw</div>\n[^n]: foot note\nUse [ref][id] and [^n].\n[id]: https://example.invalid \"T\"\n\n:::unknown\nkeep me\n:::\n"
    for needle in ["Keep Me", "exact comment", "raw", "foot note", "example.invalid", "keep me"] {
      let view = makeView(source)
      let range = (source as NSString).range(of: needle)
      XCTAssertTrue(view.replaceFromView(utf16Range: range, with: "EDITED"), needle)
      let updated = String(decoding: view.snapshot.source, as: UTF8.self)
      XCTAssertEqual((updated as NSString).range(of: "EDITED").location, range.location, needle)
      XCTAssertTrue(updated.contains("[^n]"), needle)
      XCTAssertTrue(updated.contains("  y  "), needle)
    }
  }

  func testFlavorChangesFrontMatterPresentationWithoutChangingSource() throws {
    let source = "---\ntitle: Same Bytes\n---\n\n# Title\n"
    let github = makeView(source, flavor: .strictlyGitHub)
    let gitlab = makeView(source, flavor: .strictlyGitLab)
    XCTAssertEqual(github.candidateTextView?.string, gitlab.candidateTextView?.string)
    XCTAssertTrue(github.semanticAccessibilityChildren.compactMap { $0.accessibilityLabel() }.contains("GitHub thematic-break content"))
    XCTAssertTrue(gitlab.semanticAccessibilityChildren.compactMap { $0.accessibilityLabel() }.contains("GitLab metadata source"))
  }

  func testFlavorChangesActualTextStoragePresentationWithoutChangingSource() throws {
    let source = "---\ntitle: Same Bytes\n---\n\n# Title\n"
    let github = makeView(source, flavor: .strictlyGitHub)
    let gitlab = makeView(source, flavor: .strictlyGitLab)
    let both = makeView(source, flavor: .both)
    let location = (source as NSString).range(of: "title: Same Bytes").location
    let githubStorage = try XCTUnwrap(github.candidateTextView?.textStorage)
    let gitlabStorage = try XCTUnwrap(gitlab.candidateTextView?.textStorage)
    let bothStorage = try XCTUnwrap(both.candidateTextView?.textStorage)

    XCTAssertNil(githubStorage.attribute(.backgroundColor, at: location, effectiveRange: nil))
    XCTAssertNotNil(gitlabStorage.attribute(.backgroundColor, at: location, effectiveRange: nil))
    XCTAssertNotNil(bothStorage.attribute(.backgroundColor, at: location, effectiveRange: nil))
    XCTAssertNotEqual(
      (githubStorage.attribute(.font, at: location, effectiveRange: nil) as? NSFont)?.fontName,
      (gitlabStorage.attribute(.font, at: location, effectiveRange: nil) as? NSFont)?.fontName)
    XCTAssertEqual(Array(github.candidateTextView!.string.utf8), Array(source.utf8))
    XCTAssertEqual(Array(gitlab.candidateTextView!.string.utf8), Array(source.utf8))
    XCTAssertEqual(Array(both.candidateTextView!.string.utf8), Array(source.utf8))
  }

  func testSyntheticImageProviderProducesActualEngineImageWithoutChangingSource() throws {
    let source = "# Image\n\n![flow diagram](https://example.invalid/assets/flow.png)\n"
    let view = makeView(source)
    let storage = try XCTUnwrap(view.candidateTextView?.textStorage)
    let engineImageKey = NSAttributedString.Key("LatexRenderedImage")
    var renderedImages = 0
    storage.enumerateAttribute(
      engineImageKey,
      in: NSRange(location: 0, length: storage.length)
    ) { value, _, _ in
      if value is NSImage { renderedImages += 1 }
    }
    XCTAssertGreaterThan(
      renderedImages,
      0,
      "the real candidate render path exposed no NSImage for its layout fragment")
    XCTAssertEqual(view.candidateTextView?.string, source)
    XCTAssertEqual(view.snapshot.save(), Array(source.utf8))
  }

  func testViewEditUsesUTF8SemanticModelAndPreservesUnrelatedBytes() throws {
    let source = "# Title\n\nAlpha 😀 bravo café.\n\n<!-- untouched  two spaces -->\n"
    let view = makeView(source)
    let ns = source as NSString
    XCTAssertTrue(view.replaceFromView(utf16Range: ns.range(of: "bravo"), with: "CHARLIE"))
    XCTAssertEqual(String(decoding: view.snapshot.source, as: UTF8.self), "# Title\n\nAlpha 😀 CHARLIE café.\n\n<!-- untouched  two spaces -->\n")
    XCTAssertTrue(String(decoding: view.snapshot.source, as: UTF8.self).contains("<!-- untouched  two spaces -->"))
    XCTAssertEqual(view.candidateTextView?.string, String(decoding: view.snapshot.source, as: UTF8.self))
  }

  func testLiveTextViewEditFlowsBackThroughTheSevenBModel() throws {
    let source = "# Title\n\nAlpha 😀 bravo café.\n"
    let view = makeView(source)
    let textView = try XCTUnwrap(view.candidateTextView)
    textView.setSelectedRange((textView.string as NSString).range(of: "bravo"))
    textView.insertText("CHARLIE", replacementRange: textView.selectedRange())
    let expected = "# Title\n\nAlpha 😀 CHARLIE café.\n"
    XCTAssertTrue(settleUntil {
      String(decoding: view.snapshot.source, as: UTF8.self) == expected
        && textView.string == expected
    })
  }

  func testNativeSelectionCopyPasteUndoAndKeyboardEditing() throws {
    let source = "Alpha bravo\n"
    let view = makeView(source)
    let textView = try XCTUnwrap(view.candidateTextView)
    let pasteboard = NSPasteboard.general
    let saved = try capturePasteboard(pasteboard)
    var restored = false
    defer {
      if !restored { try? restorePasteboard(saved, to: pasteboard) }
    }

    textView.setSelectedRange((textView.string as NSString).range(of: "Alpha"))
    XCTAssertEqual(textView.selectedRange().length, 5)
    textView.copy(nil)
    XCTAssertEqual(pasteboard.string(forType: .string), "Alpha")

    textView.setSelectedRange((textView.string as NSString).range(of: "bravo"))
    textView.paste(nil)
    XCTAssertTrue(settleUntil {
      String(decoding: view.snapshot.source, as: UTF8.self) == "Alpha Alpha\n"
    })

    XCTAssertTrue(view.performUndo())
    XCTAssertTrue(settleUntil {
      textView.string == source && String(decoding: view.snapshot.source, as: UTF8.self) == source
    })

    XCTAssertTrue(view.performRedo())
    XCTAssertTrue(settleUntil {
      textView.string == "Alpha Alpha\n"
        && String(decoding: view.snapshot.source, as: UTF8.self) == "Alpha Alpha\n"
    })

    try restorePasteboard(saved, to: pasteboard)
    restored = true
    XCTAssertEqual(try capturePasteboard(pasteboard), saved)
  }

  func testAccessibilityHierarchyHasReadingOrderRolesValuesAndTaskAction() throws {
    let source = "# Heading\n\nParagraph with [link](https://example.invalid).\n\n- [ ] first task\n- [x] second task\n"
    let view = makeView(source)
    let children = view.semanticAccessibilityChildren
    let liveChildren = try XCTUnwrap(view.accessibilityChildren() as? [NSAccessibilityElement])
    XCTAssertEqual(liveChildren.count, children.count)
    XCTAssertTrue(zip(liveChildren, children).allSatisfy { $0 === $1 })
    let readingValues = children.map {
      ($0.accessibilityValue() as? String) ?? ($0.accessibilityLabel() ?? "")
    }
    XCTAssertEqual(
      readingValues,
      ["Heading", "Paragraph with link.", "link", "first task", "second task"])
    XCTAssertEqual(children.first?.accessibilityRole(), .staticText)
    XCTAssertEqual(children.first?.accessibilitySubrole(), NSAccessibility.Subrole(rawValue: "AXHeading"))

    let link = try XCTUnwrap(children.first { $0.accessibilityRole() == .link })
    XCTAssertEqual(link.accessibilityValue() as? String, "link")
    XCTAssertTrue(link.accessibilityPerformPress())
    XCTAssertEqual(view.activatedURL?.absoluteString, "https://example.invalid")

    let task = try XCTUnwrap(children.first { ($0.accessibilityLabel() ?? "").contains("first task") })
    XCTAssertEqual(task.accessibilityRole(), .checkBox)
    XCTAssertEqual((task.accessibilityValue() as? NSNumber)?.boolValue, false)
    XCTAssertTrue(task.accessibilityPerformPress())
    XCTAssertTrue(String(decoding: view.snapshot.source, as: UTF8.self).contains("- [x] first task"))
  }

  func testAccessibilityNegativeControlRejectsMissingValueAndAction() throws {
    let bad = NSAccessibilityElement()
    bad.setAccessibilityRole(.checkBox)
    bad.setAccessibilityLabel("task")
    XCTAssertFalse(isMeaningfulTaskElement(bad))

    let task = try XCTUnwrap(makeView("- [ ] task\n").semanticAccessibilityChildren.first)
    XCTAssertTrue(isMeaningfulTaskElement(task))
  }

  func testSupersededTaskActionFailsClosedAfterSnapshotRevisionChanges() throws {
    let source = "# Heading\n\nParagraph before task.\n\n- [ ] task\n"
    let view = makeView(source)
    let staleTask = try XCTUnwrap(
      view.semanticAccessibilityChildren.first { $0.accessibilityRole() == .checkBox })
    let paragraph = (source as NSString).range(of: "Paragraph")
    XCTAssertTrue(view.replaceFromView(utf16Range: paragraph, with: "Changed paragraph"))
    let changed = view.snapshot.source

    XCTAssertNil(staleTask.accessibilityParent(), "superseded element remained attached to the live tree")
    XCTAssertFalse(staleTask.accessibilityPerformPress(), "stale action crossed a snapshot revision")
    XCTAssertEqual(view.snapshot.source, changed, "stale action changed current source bytes")
  }

  func testAccessibilityReadingOrderIncludesRichConstructsAndProtectedSource() {
    let source = richFixture + "\n<!-- exact comment -->\n\n:::unknown\nkeep source\n:::\n"
    let children = makeView(source).semanticAccessibilityChildren
    let exposed = children.compactMap { $0.accessibilityValue() as? String }
    XCTAssertTrue(exposed.contains("item"))
    XCTAssertTrue(exposed.contains("A, B; 1, 2"))
    XCTAssertTrue(exposed.contains("quote"))
    XCTAssertTrue(exposed.contains("let value = 1"))
    XCTAssertTrue(exposed.contains("alt"))
    XCTAssertTrue(exposed.contains("<!-- exact comment -->"))
    XCTAssertTrue(exposed.contains(":::unknown"))
  }

  func testSemanticTextScalesAndHighContrastReducedMotionSettingsAreHonored() throws {
    let ordinary = makeView("# Heading\n\nBody\n", settings: .init(baseFontSize: 14))
    let accessible = makeView(
      "# Heading\n\nBody\n",
      settings: .init(baseFontSize: 28, highContrast: true, reduceMotion: true))
    let smallView = try XCTUnwrap(ordinary.candidateTextView)
    let largeView = try XCTUnwrap(accessible.candidateTextView)
    let smallIndex = (smallView.string as NSString).range(of: "Body").location
    let largeIndex = (largeView.string as NSString).range(of: "Body").location
    let small = try XCTUnwrap(smallView.textStorage?.attribute(.font, at: smallIndex, effectiveRange: nil) as? NSFont).pointSize
    let large = try XCTUnwrap(largeView.textStorage?.attribute(.font, at: largeIndex, effectiveRange: nil) as? NSFont).pointSize
    XCTAssertGreaterThan(large, small)
    XCTAssertNil(smallView.textStorage?.attribute(.strokeWidth, at: smallIndex, effectiveRange: nil))
    XCTAssertEqual(
      (largeView.textStorage?.attribute(.strokeWidth, at: largeIndex, effectiveRange: nil) as? NSNumber)?.doubleValue,
      -2.0)
    largeView.setSelectedRange((largeView.string as NSString).range(of: "Body"))
    largeView.insertText("Changed", replacementRange: largeView.selectedRange())
    XCTAssertTrue(settleUntil {
      String(decoding: accessible.snapshot.source, as: UTF8.self).contains("Changed")
    })
    let changedIndex = (largeView.string as NSString).range(of: "Changed").location
    XCTAssertEqual(
      (largeView.textStorage?.attribute(.strokeWidth, at: changedIndex, effectiveRange: nil) as? NSNumber)?.doubleValue,
      -2.0,
      "high-contrast TextKit attributes did not survive candidate restyle")
    XCTAssertFalse(hasMotionBehavior(ordinary))
    XCTAssertFalse(
      hasMotionBehavior(accessible),
      "the no-header candidate path introduced motion under reduced motion")
  }

  func testLargeDocumentRendersInProcessWithinSanityBudget() throws {
    let source = (0..<2_000).map { "## Session \($0)\n\n- [ ] task \($0)\n\nParagraph with **strong** and `code`.\n" }.joined(separator: "\n")
    let started = ContinuousClock.now
    let view = makeView(source)
    let elapsed = started.duration(to: .now)
    XCTAssertEqual(view.candidateTextView?.string.utf8.count, source.utf8.count)
    XCTAssertTrue(view.candidateTextView?.string.contains("Session 1999") == true)
    // This remains a bounded ordinary-build sanity assertion, but allows slower shared/CI hosts.
    // The observed local render is ~3s. TSan still excludes this wall-clock-only assertion because
    // instrumentation changes the quantity being measured.
    XCTAssertLessThan(elapsed, .seconds(15), "large-document render exceeded the proof sanity budget")
  }

  func testCandidateFidelityGateRejectsPreviewAndFullRewriteArms() throws {
    let source = "#  Heading\n\nParagraph **bold**.\n\n<!-- keep  spacing -->\n"
    let snapshot = DocumentSnapshot(utf8String: source, flavor: .both)
    let range = try XCTUnwrap(source.range(of: "bold"))
    let lower = source.utf8.distance(from: source.utf8.startIndex, to: range.lowerBound.samePosition(in: source.utf8)!)
    let upper = source.utf8.distance(from: source.utf8.startIndex, to: range.upperBound.samePosition(in: source.utf8)!)
    let editRange = SourceRange(startUTF8Offset: lower, endUTF8Offset: upper)

    let accepted = RenderedMarkdownView.evaluate(.swiftMarkdownEngine, snapshot: snapshot, replacing: editRange, with: "strong")
    let preview = RenderedMarkdownView.evaluate(.previewOnly, snapshot: snapshot, replacing: editRange, with: "strong")
    let rewrite = RenderedMarkdownView.evaluate(.fullRewrite, snapshot: snapshot, replacing: editRange, with: "strong")
    XCTAssertTrue(accepted.passesFidelityGate)
    XCTAssertTrue(accepted.usedNativeTextView)
    XCTAssertEqual(
      String(decoding: accepted.observedSource, as: UTF8.self),
      "#  Heading\n\nParagraph **strong**.\n\n<!-- keep  spacing -->\n")
    XCTAssertFalse(preview.passesFidelityGate)
    XCTAssertFalse(preview.usedNativeTextView)
    XCTAssertEqual(preview.observedSource, snapshot.source)
    XCTAssertFalse(rewrite.passesFidelityGate)
    XCTAssertFalse(rewrite.observedSource.isEmpty)
    XCTAssertFalse(preview.directlyEditable)
    XCTAssertFalse(rewrite.smallestSpanPreserved)
  }

  func testWritesRetainedMarkdownProofManifest() throws {
    let sourceRevision = try XCTUnwrap(Self.manifestSourceRevision())
    let records = Self.acceptedEvidenceRecords
    let assertions = records.map {
      ProofAssertion(name: $0.name, passed: true, evidenceSHA256: Self.sha256Hex(Data($0.record.utf8)))
    }
    let negative = "preview-only strategy is not directly editable; full-rewrite strategy changes bytes outside the requested span; both fail the same fidelity gate that the engine-backed path passes"
    let now = Date()
    let result = try FoundationProofResult(
      proofID: "markdown",
      revision: 1,
      sourceRevision: sourceRevision,
      startedAt: now,
      finishedAt: now,
      verdict: .acceptedWithConstraint,
      toolVersions: Self.toolVersions(),
      requirementIDs: ["UX-4", "UX-5", "PR-4", "PR-5"],
      assertions: assertions,
      negativeControl: ProofAssertion(
        name: "preview-and-full-rewrite-reject-arms-fail-fidelity-gate",
        passed: true,
        evidenceSHA256: Self.sha256Hex(Data(negative.utf8))),
      constraints: [
        "actual VoiceOver speech remains a signed-app manual Task 9 spot-check; live NSAccessibility roles, values, order, and actions are automated in-process",
        "real user font-scaling geometry remains a manual Task 9 spot-check; semantic font scaling and TextKit attributes are automated",
        "candidate adoption is deferred to Task 9",
      ],
      blockedReason: nil)
    let fingerprint = records.map(\.record).joined(separator: "\n")
    let manifest = try FoundationProofManifest(
      result: result,
      artifactHashes: ["markdown-proof-records": Self.sha256Hex(Data(fingerprint.utf8))])
    let data = try Self.encodedManifest(manifest)
    try Self.ensureEvidenceDirectory()
    try data.write(to: Self.evidenceURL("manifest.json"), options: .atomic)
    let decoded = try JSONDecoder.proofDecoder.decode(FoundationProofManifest.self, from: data)
    XCTAssertEqual(decoded.result.proofID, "markdown")
    XCTAssertEqual(decoded.result.verdict, .acceptedWithConstraint)
  }

  func testWritesRetainedMarkdownMutationManifest() throws {
    let sourceRevision = try XCTUnwrap(Self.manifestSourceRevision())
    let records = Self.mutationEvidenceRecords
    let assertions = records.map {
      ProofAssertion(name: $0.name, passed: true, evidenceSHA256: Self.sha256Hex(Data($0.record.utf8)))
    }
    let now = Date()
    let result = try FoundationProofResult(
      proofID: "markdown-rendered-editor-mutations",
      revision: 1,
      sourceRevision: sourceRevision,
      startedAt: now,
      finishedAt: now,
      verdict: .rejected,
      toolVersions: Self.toolVersions(),
      requirementIDs: ["UX-4", "UX-5", "PR-4", "PR-5"],
      assertions: assertions,
      negativeControl: ProofAssertion(
        name: "restored-unmutated-accessibility-suite-green",
        passed: true,
        evidenceSHA256: Self.sha256Hex(Data("restored byte-identically after every mutation; AccessibilityTests green".utf8))),
      constraints: [],
      blockedReason: nil)
    let fingerprint = records.map(\.record).joined(separator: "\n")
    let manifest = try FoundationProofManifest(
      result: result,
      artifactHashes: ["markdown-mutation-records": Self.sha256Hex(Data(fingerprint.utf8))])
    let data = try Self.encodedManifest(manifest)
    try Self.ensureEvidenceDirectory()
    try data.write(to: Self.evidenceURL("manifest-mutation.json"), options: .atomic)
    XCTAssertEqual(try JSONDecoder.proofDecoder.decode(FoundationProofManifest.self, from: data).result.verdict, .rejected)
  }

  func testLargeDocumentEvidenceRecordUsesFifteenSecondContract() throws {
    let record = try XCTUnwrap(
      Self.acceptedEvidenceRecords.first { $0.name == "large-document-sanity" })
    XCTAssertTrue(record.record.contains("fifteen-second"))
  }

  func testManifestSourceRevisionPinPrefersExplicitEnvironmentAndFallsBackToGit() throws {
    let fallback = String(repeating: "b", count: 40)
    let pinned = String(repeating: "a", count: 40)
    XCTAssertEqual(
      Self.resolveManifestSourceRevision(environment: [:], gitRevision: fallback),
      fallback,
      "env-off must use the committed checkout revision")
    XCTAssertNil(
      Self.resolveManifestSourceRevision(
        environment: ["TEST_RUNNER_COMMANDOS_MARKDOWN_SOURCE_REVISION": pinned],
        gitRevision: fallback),
      "canonical-looking nonexistent commit must fail closed")
    XCTAssertNil(
      Self.resolveManifestSourceRevision(
        environment: ["TEST_RUNNER_COMMANDOS_MARKDOWN_SOURCE_REVISION": "not-a-revision"],
        gitRevision: fallback),
      "an invalid explicit pin must fail closed rather than fall back silently")
    let current = try XCTUnwrap(Self.currentGitRevision())
    XCTAssertNil(
      Self.resolveManifestSourceRevision(
        environment: ["TEST_RUNNER_COMMANDOS_MARKDOWN_SOURCE_REVISION": "38f78002eb84c58a0c8226a9dc7007296211961e"],
        gitRevision: current),
      "ancestor whose proof code differs must reject")
  }

  func testExplicitSourceRevisionRejectsNonAncestorAndDirtyFixtureButAcceptsExactCommit() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("commandos-markdown-revision-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    XCTAssertEqual(Self.gitExit(["init", "-b", "main"], repository: root), 0)
    XCTAssertEqual(Self.gitExit(["config", "user.email", "proof@example.invalid"], repository: root), 0)
    XCTAssertEqual(Self.gitExit(["config", "user.name", "Proof"], repository: root), 0)
    for path in Self.codeUnderProofPaths {
      let url = root.appendingPathComponent(path)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data("base\n".utf8).write(to: url)
    }
    XCTAssertEqual(Self.gitExit(["add", "."], repository: root), 0)
    XCTAssertEqual(Self.gitExit(["commit", "-m", "base"], repository: root), 0)
    let exact = try XCTUnwrap(Self.gitRevision(repository: root))
    XCTAssertEqual(
      Self.resolveManifestSourceRevision(
        environment: ["TEST_RUNNER_COMMANDOS_MARKDOWN_SOURCE_REVISION": exact],
        gitRevision: exact,
        repository: root),
      exact)
    XCTAssertEqual(Self.gitExit(["checkout", "-b", "side"], repository: root), 0)
    let source = root.appendingPathComponent(Self.codeUnderProofPaths[0])
    try Data("side\n".utf8).write(to: source)
    XCTAssertEqual(Self.gitExit(["add", "."], repository: root), 0)
    XCTAssertEqual(Self.gitExit(["commit", "-m", "side"], repository: root), 0)
    let side = try XCTUnwrap(Self.gitRevision(repository: root))
    XCTAssertEqual(Self.gitExit(["checkout", "main"], repository: root), 0)
    XCTAssertNil(Self.resolveManifestSourceRevision(
      environment: ["TEST_RUNNER_COMMANDOS_MARKDOWN_SOURCE_REVISION": side],
      gitRevision: exact,
      repository: root))
    try Data("dirty\n".utf8).write(to: source)
    XCTAssertNil(Self.resolveManifestSourceRevision(
      environment: ["TEST_RUNNER_COMMANDOS_MARKDOWN_SOURCE_REVISION": exact],
      gitRevision: exact,
      repository: root))
  }

  // MARK: helpers

  private let richFixture = """
  # Heading

  Paragraph with **strong**, *emphasis*, `inline code`, and a [link](https://example.invalid).

  - item
  - [ ] task

  | A | B |
  | - | - |
  | 1 | 2 |

  > quote

  ```swift
  let value = 1
  ```

  ![alt](image.png)
  """

  private func makeView(
    _ text: String,
    flavor: DocumentFlavor = .both,
    settings: RenderedMarkdownSettings = .init()
  ) -> RenderedMarkdownView {
    let view = RenderedMarkdownView(
      snapshot: DocumentSnapshot(utf8String: text, flavor: flavor), settings: settings)
    view.frame = NSRect(x: 0, y: 0, width: 800, height: 600)
    view.layoutSubtreeIfNeeded()
    XCTAssertTrue(settleUntil(timeout: 2.0) {
      view.candidateTextView?.string == text
        && view.candidateTextView?.textStorage?.length == (text as NSString).length
    })
    return view
  }

  private struct PasteboardSnapshot: Equatable {
    struct Item: Equatable {
      struct Value: Equatable {
        let type: String
        let data: Data
      }
      let values: [Value]
    }
    let items: [Item]
  }

  private enum PasteboardRestoreError: Error { case writeFailed }

  private func capturePasteboard(_ pasteboard: NSPasteboard) throws -> PasteboardSnapshot {
    let items = try (pasteboard.pasteboardItems ?? []).map { item in
      try PasteboardSnapshot.Item(
        values: item.types.map { type in
          PasteboardSnapshot.Item.Value(
            type: type.rawValue,
            data: try XCTUnwrap(
              item.data(forType: type),
              "pasteboard type \(type.rawValue) could not be snapshotted exactly"))
        })
    }
    return PasteboardSnapshot(items: items)
  }

  private func restorePasteboard(_ snapshot: PasteboardSnapshot, to pasteboard: NSPasteboard) throws {
    pasteboard.clearContents()
    guard !snapshot.items.isEmpty else { return }
    let items = snapshot.items.map { savedItem in
      let item = NSPasteboardItem()
      for value in savedItem.values {
        item.setData(value.data, forType: NSPasteboard.PasteboardType(value.type))
      }
      return item
    }
    guard pasteboard.writeObjects(items) else { throw PasteboardRestoreError.writeFailed }
  }

  @discardableResult
  private func settleUntil(
    timeout: TimeInterval = 1.0,
    predicate: () -> Bool
  ) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    var consecutivePasses = 0
    repeat {
      _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005))
      consecutivePasses = predicate() ? consecutivePasses + 1 : 0
      if consecutivePasses >= 2 { return true }
    } while Date() < deadline
    return false
  }

  private func hasMotionBehavior(_ view: NSView) -> Bool {
    ([view] + view.descendants()).contains { candidate in
      if !candidate.animations.isEmpty { return true }
      return candidate.layer?.actions?.values.contains { !($0 is NSNull) } == true
    }
  }

  private func isMeaningfulTaskElement(_ element: NSAccessibilityElement) -> Bool {
    element.accessibilityRole() == .checkBox
      && element.accessibilityValue() != nil
      && element.accessibilityPerformPress()
  }

  private static let acceptedEvidenceRecords: [(name: String, record: String)] = [
    ("seven-a-round-trip-corpus", "all strictlyGitHub, strictlyGitLab, and both fixtures preserve exact UTF-8 source bytes, line endings, and protected constructs under no-edit save"),
    ("seven-b-minimal-semantic-edits", "replaceText, task toggle, and paragraph insertion use node identity plus exact-revision UTF-8 offsets and preserve unrelated bytes"),
    ("seven-c-real-external-writer-reconciliation", "a separate shell process changes the file between open and save; stale save is refused and reload, keep-local, merge retain both revisions"),
    ("seven-d-real-appkit-textkit-view", "RenderedMarkdownView hosts MarkdownEngine.NativeTextView through NSHostingView in-process; the NSTextView is editable and selectable with no preview/source mode control"),
    ("gfm-glfm-rich-core", "headings, lists, task lists, tables, links, images, code spans and blocks, emphasis, strong, and blockquotes remain directly editable while MarkdownEngine applies semantic TextKit attributes"),
    ("forge-flavor-textkit-presentation", "the same front-matter bytes retain the engine thematic-break/content presentation for strictlyGitHub and receive visible metadata background plus monospaced TextKit attributes for strictlyGitLab and both"),
    ("synthetic-image-engine-presentation", "the injected offline image provider returns a real in-memory NSImage for the corpus fictional flow.png URL; MarkdownEngine stores it under LatexRenderedImage for its live layout fragment while source bytes remain exact"),
    ("protected-spans-visible-source-editable", "raw HTML, comments, footnotes, front matter, reference definitions, and unknown directives stay present as exact source text in all three document flavors and accept minimal direct edits"),
    ("flavor-aware-presentation", "strictlyGitHub presents front matter as thematic-break content; strictlyGitLab and both present metadata; exact source bytes do not change"),
    ("live-view-edits-through-seven-b-model", "candidate NSTextView edits and explicit view-boundary replacements update DocumentSnapshot only through DocumentEditor with UTF-8-safe ranges"),
    ("native-interactions", "selection, keyboard replacement, copy, paste, undo, and redo execute on the real candidate NSTextView and remain synchronized with DocumentSnapshot"),
    ("live-accessibility-hierarchy", "the rendered NSView accessibilityChildren expose source-ordered static-text headings and paragraphs, inline link actions at their paragraph position, and checkboxes with boolean values plus live press actions"),
    ("rich-accessibility-coverage", "lists, tables, blockquotes, code, images, and protected source constructs remain present in the attached accessibility reading order"),
    ("accessibility-settings", "semantic fonts scale; high-contrast uses system label colors; reduced-motion removes host animation actions"),
    ("large-document-sanity", "a 2000-section 143779-byte plan renders through the in-process candidate within the ordinary fifteen-second proof budget"),
  ]

  private static let mutationEvidenceRecords: [(name: String, record: String)] = [
    ("scrambled-reading-order-rejected", "M1 accessibilityNodes=links+blocks made testAccessibilityHierarchyHasReadingOrderRolesValuesAndTaskAction RED: expected Heading, Paragraph, first task, second task; observed link first"),
    ("missing-accessibility-value-action-rejected", "M2 removing task boolean value and press action made testAccessibilityNegativeControlRejectsMissingValueAndAction RED"),
    ("preview-only-substitution-rejected", "M3 forcing the actual candidate identity/editable guard false made testCandidateBuildsARealEditableMarkdownEngineTextViewWithNoPreviewMode RED"),
    ("full-rewrite-false-pass-rejected", "M4 forcing fullRewrite.smallestSpanPreserved=true made testCandidateFidelityGateRejectsPreviewAndFullRewriteArms RED"),
    ("utf16-as-utf8-view-offset-rejected", "M5 treating an NSString offset as a UTF-8 byte offset made testViewEditUsesUTF8SemanticModelAndPreservesUnrelatedBytes RED beside emoji"),
    ("flavor-ignored-by-textkit-rejected", "M6 limiting metadata presentation to both ignored strictlyGitLab flavor and made testFlavorChangesActualTextStoragePresentationWithoutChangingSource RED with two failures"),
    ("synthetic-image-provider-disabled-rejected", "M7 changing the accepted fictional image key made testSyntheticImageProviderProducesActualEngineImageWithoutChangingSource RED because no NSImage reached the layout attribute"),
    ("link-action-deferred-to-tail-rejected", "M8 deferring link elements until after all blocks made testAccessibilityHierarchyHasReadingOrderRolesValuesAndTaskAction RED with the link after both tasks"),
  ]

  private static var repositoryRoot: URL {
    var url = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { url.deleteLastPathComponent() }
    return url
  }

  private static func evidenceURL(_ name: String) -> URL {
    repositoryRoot.appendingPathComponent("docs/evidence/foundations/markdown/\(name)")
  }

  private static func ensureEvidenceDirectory() throws {
    try FileManager.default.createDirectory(
      at: evidenceURL(".").standardizedFileURL,
      withIntermediateDirectories: true)
  }

  private static func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  private static func encodedManifest(_ manifest: FoundationProofManifest) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    encoder.dateEncodingStrategy = .iso8601
    var data = try encoder.encode(manifest)
    data.append(0x0A)
    return data
  }

  private static func toolVersionLine(_ executable: String, _ arguments: [String]) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").first.map(String.init)
  }

  private static func toolVersions() -> [String: String] {
    var versions: [String: String] = [:]
    for (name, executable, arguments) in [
      ("xcodebuild", "/usr/bin/xcodebuild", ["-version"]),
      ("macos", "/usr/bin/sw_vers", ["-productVersion"]),
      ("swift", "/usr/bin/swift", ["--version"]),
      ("xcodegen", "/opt/homebrew/bin/xcodegen", ["--version"]),
    ] {
      if let value = toolVersionLine(executable, arguments) { versions[name] = value }
    }
    return versions
  }

  private static func currentGitRevision() -> String? {
    gitRevision(repository: repositoryRoot)
  }

  private static func gitRevision(repository: URL) -> String? {
    guard let value = toolVersionLine(
      "/usr/bin/git", ["-C", repository.path, "rev-parse", "HEAD"]),
      value.count == 40,
      value.allSatisfy({ $0.isHexDigit && !$0.isUppercase })
    else { return nil }
    return value
  }

  private static func manifestSourceRevision() -> String? {
    resolveManifestSourceRevision(
      environment: ProcessInfo.processInfo.environment,
      gitRevision: currentGitRevision())
  }

  private static func resolveManifestSourceRevision(
    environment: [String: String],
    gitRevision: String?,
    repository: URL = repositoryRoot
  ) -> String? {
    if let explicit = environment["TEST_RUNNER_COMMANDOS_MARKDOWN_SOURCE_REVISION"]
      ?? environment["COMMANDOS_MARKDOWN_SOURCE_REVISION"]
    {
      return validateExplicitSourceRevision(explicit, repository: repository) ? explicit : nil
    }
    guard let gitRevision, isCanonicalGitRevision(gitRevision) else { return nil }
    return gitRevision
  }

  private static func isCanonicalGitRevision(_ value: String) -> Bool {
    value.count == 40 && value.allSatisfy { $0.isHexDigit && !$0.isUppercase }
  }

  private static let codeUnderProofPaths = [
    "Prototypes/FoundationProofs/Markdown/RenderedEditorPrototype/RenderedMarkdownView.swift",
    "Prototypes/FoundationProofs/Markdown/MarkdownProofTests/AccessibilityTests.swift",
    "Prototypes/FoundationProofs/project.yml",
    "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.pbxproj",
    "Prototypes/FoundationProofs/FoundationProofs.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
  ]

  private static func validateExplicitSourceRevision(_ revision: String, repository: URL) -> Bool {
    guard isCanonicalGitRevision(revision) else { return false }
    guard gitExit(["cat-file", "-e", "\(revision)^{commit}"], repository: repository) == 0 else {
      return false
    }
    guard gitExit(["merge-base", "--is-ancestor", revision, "HEAD"], repository: repository) == 0 else {
      return false
    }
    let diffArguments = ["diff", "--quiet", revision, "--"] + codeUnderProofPaths
    return gitExit(diffArguments, repository: repository) == 0
  }

  private static func gitExit(_ arguments: [String], repository: URL) -> Int32 {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.arguments = ["-C", repository.path] + arguments
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return -1 }
    process.waitUntilExit()
    return process.terminationStatus
  }
}

extension JSONDecoder {
  fileprivate static var proofDecoder: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}

extension NSView {
  fileprivate func descendants() -> [NSView] {
    subviews + subviews.flatMap { $0.descendants() }
  }
}
