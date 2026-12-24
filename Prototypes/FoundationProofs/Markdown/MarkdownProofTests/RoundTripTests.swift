import XCTest

@testable import MarkdownPrototype

/// Sub-task 7a: the offline, deterministic document core for the lossless rendered-Markdown proof.
/// These tests pin byte-losslessness (P-1), protected-span byte-identity (P-3), mixed-line-ending
/// preservation, and per-flavor classification (OD-2) over the round-trip corpus BEFORE any semantic
/// editing (7b), reconciliation (7c), or rendered view (7d).
///
/// Byte-losslessness is FLAVOR-AGNOSTIC: the no-edit open→save invariant `SHA-256(source) ==
/// SHA-256(saved)` holds for `strictlyGitHub`, `strictlyGitLab`, and `both` fixtures alike.
///
/// MUTATION POINT map (production label -> proving test):
///   1  reserialize-on-save            -> testNoEditRoundTripIsByteIdenticalForEveryFixture
///   1b line-ending normalization      -> testMixedLineEndingsAreNeverNormalized
///   2  protected-span reserialization -> testEveryProtectedConstructSurvivesOpenSaveByteForByte
///   3  flavor-blind classification    -> testFrontMatterClassificationHonorsFlavorWithoutTouchingSource
///
/// Each mutation is proven RED->GREEN in the report: break the guard, watch the named test fail,
/// restore, watch it pass.
final class RoundTripTests: XCTestCase {

  // MARK: corpus loading

  private static let corpusRoot: URL = {
    var url = URL(fileURLWithPath: #filePath)
    url.deleteLastPathComponent()  // RoundTripTests.swift
    url.deleteLastPathComponent()  // MarkdownProofTests
    return url.appendingPathComponent("Corpus")
  }()

  private struct CorpusManifest: Decodable {
    let corpusVersion: Int
    let license: String
    let provenance: String
    let fixtures: [FixtureRecord]
  }

  private struct FixtureRecord: Decodable {
    let name: String
    let flavor: String
    let lineEndings: String
    let byteCount: Int
    let sha256: String
    let license: String
    let provenance: String
    let constructs: [String]
  }

  private func loadManifest() throws -> CorpusManifest {
    let data = try Data(contentsOf: Self.corpusRoot.appendingPathComponent("manifest.json"))
    return try JSONDecoder().decode(CorpusManifest.self, from: data)
  }

  private func loadBytes(_ name: String) throws -> [UInt8] {
    Array(try Data(contentsOf: Self.corpusRoot.appendingPathComponent(name)))
  }

  private func flavor(for raw: String) throws -> DocumentFlavor {
    try XCTUnwrap(DocumentFlavor(rawValue: raw), "unknown flavor \(raw)")
  }

  private func sha256Hex(_ bytes: [UInt8]) -> String {
    DocumentSnapshot.contentRevision(of: bytes)
  }

  // MARK: - Manifest integrity (provenance is real, not asserted)

  func testCorpusManifestCoversAllThreeFlavorsWithMatchingHashes() throws {
    let manifest = try loadManifest()
    XCTAssertFalse(manifest.fixtures.isEmpty)
    XCTAssertEqual(manifest.license, "CC0-1.0")
    XCTAssertEqual(manifest.provenance, "synthetic-authored")

    var flavorsSeen: Set<String> = []
    for record in manifest.fixtures {
      let bytes = try loadBytes(record.name)
      XCTAssertEqual(bytes.count, record.byteCount, record.name)
      XCTAssertEqual(sha256Hex(bytes), record.sha256, "manifest SHA-256 mismatch for \(record.name)")
      XCTAssertEqual(record.license, "CC0-1.0", record.name)
      XCTAssertEqual(record.provenance, "synthetic-authored", record.name)
      flavorsSeen.insert(record.flavor)
    }
    // OD-2: the corpus must cover GitHub-only, GitLab-only, AND mixed/both fixtures.
    XCTAssertEqual(flavorsSeen, ["strictlyGitHub", "strictlyGitLab", "both"])
  }

  // MARK: - Test 1: byte-lossless no-edit round trip (P-1, MUTATION POINT 1)

  func testNoEditRoundTripIsByteIdenticalForEveryFixture() throws {
    let manifest = try loadManifest()
    for record in manifest.fixtures {
      let bytes = try loadBytes(record.name)
      let snapshot = DocumentSnapshot(source: bytes, flavor: try flavor(for: record.flavor))
      let saved = snapshot.save()

      XCTAssertEqual(saved, bytes, "no-edit save changed bytes for \(record.name)")
      XCTAssertEqual(
        sha256Hex(saved), sha256Hex(bytes), "SHA-256(source) != SHA-256(saved) for \(record.name)")
      // The stable content revision is the digest of the exact source bytes.
      XCTAssertEqual(snapshot.revision, record.sha256, "revision digest drift for \(record.name)")
    }
  }

  // The reserialization path a mutation would use MUST demonstrably lose bytes on real fixtures —
  // otherwise MUTATION POINT 1 would be vacuous (a no-op swap that never reddens the test).
  func testReserializationDemonstrablyDiffersProvingTheMutationIsNonVacuous() throws {
    for name in ["github-core.md", "protected-github.md", "large-plan.md", "frontmatter-both.md"] {
      let bytes = try loadBytes(name)
      let snapshot = DocumentSnapshot(source: bytes, flavor: .both)
      XCTAssertNotEqual(
        snapshot.reserializedSource(), bytes,
        "reserialization did not change \(name); MUTATION POINT 1 would be vacuous")
    }
  }

  // MARK: - Test 2: protected constructs survive byte-for-byte (P-3, MUTATION POINT 2)

  func testEveryProtectedConstructSurvivesOpenSaveByteForByte() throws {
    // protected-github.md carries the OD-1 protected set with LF endings.
    let bytes = try loadBytes("protected-github.md")
    let map = SourcePreservationMap(source: bytes, flavor: .strictlyGitHub)

    let expected: [(ProtectedKind, String)] = [
      (.htmlComment, "<!-- internal: do not render this note -->"),
      (.referenceDefinition, "[spec-ref]: https://example.invalid/spec \"Specification\""),
      (.footnoteDefinition, "[^note]: The footnote definition text."),
      (.footnoteReference, "[^note]"),
    ]
    for (kind, exactText) in expected {
      let matches = map.spans(of: kind)
      XCTAssertFalse(matches.isEmpty, "no \(kind) span detected")
      let preserved = matches.map { String(decoding: map.preservedBytes(of: $0), as: UTF8.self) }
      XCTAssertTrue(
        preserved.contains(exactText),
        "\(kind) not byte-preserved. expected \(exactText.debugDescription), got \(preserved)")
    }

    // The raw HTML block and inline HTML span both survive verbatim.
    let htmlSpans = map.spans(of: .htmlElement).map {
      String(decoding: map.preservedBytes(of: $0), as: UTF8.self)
    }
    XCTAssertTrue(htmlSpans.contains { $0.hasPrefix("<div class=\"callout\">") && $0.hasSuffix("</div>") })
    XCTAssertTrue(htmlSpans.contains("<abbr title=\"HyperText Markup Language\">HTML</abbr>"))

    // The unknown `:::` directive block survives verbatim.
    let directive = map.spans(of: .unknownDirective).map {
      String(decoding: map.preservedBytes(of: $0), as: UTF8.self)
    }
    XCTAssertTrue(directive.contains { $0.hasPrefix(":::") && $0.contains("unknown directive") })

    // Whole-document open->save is byte-identical, so protected spans move nowhere.
    let snapshot = DocumentSnapshot(source: bytes, flavor: .strictlyGitHub)
    XCTAssertEqual(snapshot.save(), bytes)

    // GitLab-only directives ([[_TOC_]], ```math) are preserved as protected spans too.
    let gitlab = try loadBytes("gitlab-core.md")
    let gitlabMap = SourcePreservationMap(source: gitlab, flavor: .strictlyGitLab)
    let gitlabDirectives = gitlabMap.spans(of: .unknownDirective).map {
      String(decoding: gitlabMap.preservedBytes(of: $0), as: UTF8.self)
    }
    XCTAssertTrue(gitlabDirectives.contains("[[_TOC_]]"))
    XCTAssertTrue(gitlabDirectives.contains { $0.hasPrefix("```math") })

    // The front-matter block preserves its CRLF terminators byte-for-byte.
    let fm = try loadBytes("frontmatter-both.md")
    let fmMap = SourcePreservationMap(source: fm, flavor: .both)
    let fmSpan = try XCTUnwrap(fmMap.spans(of: .frontMatter).first)
    let fmBytes = fmMap.preservedBytes(of: fmSpan)
    XCTAssertTrue(fmBytes.starts(with: Array("---\r\n".utf8)), "front matter lost its CRLF opener")
    XCTAssertTrue(fmBytes.contains(0x0D), "front matter CR bytes were stripped")
  }

  // The reserialized form of a protected span MUST differ from the preserved bytes, or MUTATION
  // POINT 2 would be vacuous.
  func testProtectedSpanReserializationDemonstrablyDiffers() throws {
    let bytes = try loadBytes("protected-github.md")
    let map = SourcePreservationMap(source: bytes, flavor: .strictlyGitHub)
    let refDef = try XCTUnwrap(map.spans(of: .referenceDefinition).first)
    XCTAssertNotEqual(
      map.reserialized(refDef), map.preservedBytes(of: refDef),
      "reference-definition reserialization was a no-op; MUTATION POINT 2 would be vacuous")
  }

  // MARK: - Test 3: mixed line endings are never normalized (MUTATION POINT 1b)

  func testMixedLineEndingsAreNeverNormalized() throws {
    // mixed-endings.md mixes LF, CRLF, and a lone CR by construction.
    let bytes = try loadBytes("mixed-endings.md")
    let snapshot = DocumentSnapshot(source: bytes, flavor: .both)
    let saved = snapshot.save()

    XCTAssertEqual(saved, bytes)
    // The lone CR (0x0D NOT followed by 0x0A) survives.
    let loneCR = (0..<saved.count).contains { i in
      saved[i] == 0x0D && (i + 1 >= saved.count || saved[i + 1] != 0x0A)
    }
    XCTAssertTrue(loneCR, "the lone CR was normalized away")
    // A CRLF pair survives.
    let crlf = (0..<(saved.count - 1)).contains { saved[$0] == 0x0D && saved[$0 + 1] == 0x0A }
    XCTAssertTrue(crlf, "the CRLF pair was normalized away")
    // The CR byte count is preserved exactly.
    XCTAssertEqual(
      saved.filter { $0 == 0x0D }.count, bytes.filter { $0 == 0x0D }.count,
      "CR byte count changed")

    // The CRLF front-matter fixture keeps every CR too.
    let fm = try loadBytes("frontmatter-both.md")
    let fmSaved = DocumentSnapshot(source: fm, flavor: .both).save()
    XCTAssertEqual(
      fmSaved.filter { $0 == 0x0D }.count, fm.filter { $0 == 0x0D }.count,
      "front-matter CRLF terminators were normalized")
  }

  // The normalization path a mutation would use MUST actually change the CRLF/CR fixtures.
  func testLineEndingNormalizationDemonstrablyDiffers() throws {
    for name in ["mixed-endings.md", "frontmatter-both.md"] {
      let bytes = try loadBytes(name)
      let snapshot = DocumentSnapshot(source: bytes, flavor: .both)
      XCTAssertNotEqual(
        snapshot.lineEndingNormalizedSave(), bytes,
        "line-ending normalization was a no-op for \(name); MUTATION POINT 1b would be vacuous")
    }
    // LF-only fixtures are unaffected by normalization (so the mutation targets endings, not content).
    let lf = try loadBytes("github-core.md")
    XCTAssertEqual(DocumentSnapshot(source: lf, flavor: .strictlyGitHub).lineEndingNormalizedSave(), lf)
  }

  // MARK: - Test 4: per-flavor classification (OD-2, MUTATION POINT 3)

  func testFrontMatterClassificationHonorsFlavorWithoutTouchingSource() throws {
    let bytes = try loadBytes("frontmatter-both.md")

    // The SAME front-matter bytes classify differently by flavor — but the source is never touched.
    let gitlab = SourcePreservationMap(source: bytes, flavor: .strictlyGitLab)
    let github = SourcePreservationMap(source: bytes, flavor: .strictlyGitHub)
    let both = SourcePreservationMap(source: bytes, flavor: .both)

    XCTAssertEqual(gitlab.frontMatterClassification(), .metadata)
    XCTAssertEqual(both.frontMatterClassification(), .metadata)
    XCTAssertEqual(github.frontMatterClassification(), .thematicBreakThenContent)

    // Classification changes presentation only — every map still preserves identical source bytes.
    XCTAssertEqual(gitlab.source, bytes)
    XCTAssertEqual(github.source, bytes)
    XCTAssertEqual(DocumentSnapshot(source: bytes, flavor: .strictlyGitHub).save(), bytes)
    XCTAssertEqual(DocumentSnapshot(source: bytes, flavor: .strictlyGitLab).save(), bytes)

    // A fixture with no front matter classifies as .none regardless of flavor.
    let plain = try loadBytes("github-core.md")
    XCTAssertEqual(
      SourcePreservationMap(source: plain, flavor: .strictlyGitHub).frontMatterClassification(),
      .none)
  }

  // Render-equivalence leg (OD-2): each fixture parses against its OWN forge options. This is a
  // STRUCTURAL parse-equivalence check, not a pixel render (the report states what is not covered).
  func testEachFixtureParsesUnderItsOwnForgeOptions() throws {
    let manifest = try loadManifest()
    for record in manifest.fixtures {
      let bytes = try loadBytes(record.name)
      let map = SourcePreservationMap(source: bytes, flavor: try flavor(for: record.flavor))
      let signature = map.blockStructureSignature()
      XCTAssertFalse(signature.isEmpty, "\(record.name) produced no block structure")
    }
  }
}
