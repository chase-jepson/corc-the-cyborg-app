import Foundation

enum ManifestBaseline: String, CaseIterable {
  case accepted
  case acceptedWithConstraint
  case rejected
  case blocked
}

struct ManifestMutationCase {
  let name: String
  let baseline: ManifestBaseline
  let expectedAccepted: Bool
  let rawRevisionJSON: String?
  let mutate: (inout [String: Any]) -> Void
}

struct ManifestTimestampOrderingCase {
  let name: String
  let startedAt: String
  let finishedAt: String
  let expectedAccepted: Bool
}

enum ManifestMutationCorpus {
  static func data(for baseline: ManifestBaseline) throws -> Data {
    var manifest = try completeManifest()
    apply(baseline, to: &manifest)
    return try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
  }

  static func data(for testCase: ManifestMutationCase) throws -> Data {
    var manifest = try completeManifest()
    apply(testCase.baseline, to: &manifest)
    testCase.mutate(&manifest)
    let data = try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
    guard let rawRevisionJSON = testCase.rawRevisionJSON else { return data }
    let text = String(decoding: data, as: UTF8.self)
    let expression = try NSRegularExpression(
      pattern: #"\"revision\":(?:\"[^\"]*\"|[-+0-9.eE]+)"#
    )
    let range = NSRange(text.startIndex..., in: text)
    guard let match = expression.firstMatch(in: text, range: range),
      let replacementRange = Range(match.range, in: text)
    else {
      throw ManifestMutationCorpusError.missingRevision
    }
    return Data(
      text.replacingCharacters(
        in: replacementRange,
        with: "\"revision\":\(rawRevisionJSON)"
      ).utf8
    )
  }

  static func data(for orderingCase: ManifestTimestampOrderingCase) throws -> Data {
    try data(for: mutationCase(for: orderingCase))
  }

  static func cases() -> [ManifestMutationCase] {
    var cases: [ManifestMutationCase] = []

    for field in ["result", "artifactHashes"] {
      cases.append(reject("missing manifest.\(field)") { $0.removeValue(forKey: field) })
    }
    for field in [
      "proofID", "revision", "sourceRevision", "startedAt", "finishedAt", "verdict",
      "toolVersions", "requirementIDs", "assertions", "negativeControl", "constraints",
    ] {
      cases.append(
        reject("missing result.\(field)") { manifest in
          mutateResult(&manifest) { $0.removeValue(forKey: field) }
        })
    }
    for field in ["name", "passed", "evidenceSHA256"] {
      cases.append(
        reject("missing assertion.\(field)") { manifest in
          mutateAssertion(&manifest) { $0.removeValue(forKey: field) }
        })
      cases.append(
        reject("missing negativeControl.\(field)") { manifest in
          mutateNegativeControl(&manifest) { $0.removeValue(forKey: field) }
        })
    }

    cases += [
      reject("blank proof ID") { mutateResult(&$0) { $0["proofID"] = " " } },
      reject("untrimmed proof ID") { mutateResult(&$0) { $0["proofID"] = " proof" } },
      revision("canonical minimum revision", rawJSON: "\"1\"", accepted: true),
      revision(
        "canonical maximum revision", rawJSON: "\"999999999999999\"", accepted: true
      ),
      revision("empty revision string", rawJSON: "\"\"", accepted: false),
      revision("zero revision string", rawJSON: "\"0\"", accepted: false),
      revision("leading-zero revision string", rawJSON: "\"01\"", accepted: false),
      revision("plus-signed revision string", rawJSON: "\"+1\"", accepted: false),
      revision("minus-signed revision string", rawJSON: "\"-1\"", accepted: false),
      revision(
        "revision string above maximum", rawJSON: "\"1000000000000000\"", accepted: false
      ),
      revision("decimal revision string", rawJSON: "\"1.0\"", accepted: false),
      revision("exponent revision string", rawJSON: "\"1e0\"", accepted: false),
      revision("numeric minimum revision", rawJSON: "1", accepted: false),
      revision("numeric zero revision", rawJSON: "0", accepted: false),
      revision("numeric negative revision", rawJSON: "-1", accepted: false),
      revision(
        "numeric maximum revision", rawJSON: "999999999999999", accepted: false
      ),
      revision(
        "numeric revision above Swift precision", rawJSON: "9007199254740991.0000000000000000001",
        accepted: false
      ),
      revision(
        "fractional numeric revision", rawJSON: "9007199254740990.5", accepted: false
      ),
      revision("numeric exponent revision", rawJSON: "1e0", accepted: false),
      revision(
        "oversized numeric revision", rawJSON: "9999999999999999999999999999999999999999",
        accepted: false
      ),
      reject("source revision below minimum length") {
        mutateResult(&$0) { $0["sourceRevision"] = String(repeating: "a", count: 39) }
      },
      accept("source revision at maximum length") {
        mutateResult(&$0) { $0["sourceRevision"] = String(repeating: "a", count: 64) }
      },
      reject("source revision above maximum length") {
        mutateResult(&$0) { $0["sourceRevision"] = String(repeating: "a", count: 65) }
      },
      reject("source revision requires lowercase hexadecimal") {
        mutateResult(&$0) { $0["sourceRevision"] = String(repeating: "A", count: 40) }
      },
      reject("source revision rejects non-hexadecimal characters") {
        mutateResult(&$0) { $0["sourceRevision"] = String(repeating: "g", count: 40) }
      },
      reject("empty tool-version collection") { mutateResult(&$0) { $0["toolVersions"] = [:] } },
      reject("blank tool-version key") {
        mutateResult(&$0) { $0["toolVersions"] = [" ": "fixture-version"] }
      },
      reject("untrimmed tool-version key") {
        mutateResult(&$0) { $0["toolVersions"] = [" swift": "fixture-version"] }
      },
      reject("blank tool-version value") {
        mutateResult(&$0) { $0["toolVersions"] = ["swift": " "] }
      },
      reject("untrimmed tool-version value") {
        mutateResult(&$0) { $0["toolVersions"] = ["swift": " fixture-version"] }
      },
      reject("empty requirement collection") { mutateResult(&$0) { $0["requirementIDs"] = [] } },
      reject("blank requirement ID") { mutateResult(&$0) { $0["requirementIDs"] = [" "] } },
      reject("untrimmed requirement ID") {
        mutateResult(&$0) { $0["requirementIDs"] = [" PB-1"] }
      },
      reject("duplicate requirement ID") {
        mutateResult(&$0) { $0["requirementIDs"] = ["PB-1", "PB-1"] }
      },
      reject("empty assertion collection") { mutateResult(&$0) { $0["assertions"] = [] } },
      reject("blank assertion name") { mutateAssertion(&$0) { $0["name"] = " " } },
      reject("untrimmed assertion name") { mutateAssertion(&$0) { $0["name"] = " assertion" } },
      reject("assertion hash has wrong length") {
        mutateAssertion(&$0) { $0["evidenceSHA256"] = String(repeating: "a", count: 63) }
      },
      reject("uppercase assertion hash") {
        mutateAssertion(&$0) { $0["evidenceSHA256"] = String(repeating: "A", count: 64) }
      },
      reject("non-hexadecimal assertion hash") {
        mutateAssertion(&$0) { $0["evidenceSHA256"] = String(repeating: "g", count: 64) }
      },
      reject("accepted assertion failure") { mutateAssertion(&$0) { $0["passed"] = false } },
      reject("accepted-with-constraint assertion failure", baseline: .acceptedWithConstraint) {
        mutateAssertion(&$0) { $0["passed"] = false }
      },
      reject("blank negative-control name") {
        mutateNegativeControl(&$0) { $0["name"] = " " }
      },
      reject("untrimmed negative-control name") {
        mutateNegativeControl(&$0) { $0["name"] = "negative " }
      },
      reject("negative-control hash has wrong length") {
        mutateNegativeControl(&$0) {
          $0["evidenceSHA256"] = String(repeating: "b", count: 63)
        }
      },
      reject("uppercase negative-control hash") {
        mutateNegativeControl(&$0) {
          $0["evidenceSHA256"] = String(repeating: "B", count: 64)
        }
      },
      reject("non-hexadecimal negative-control hash") {
        mutateNegativeControl(&$0) {
          $0["evidenceSHA256"] = String(repeating: "g", count: 64)
        }
      },
      reject("accepted negative-control failure") {
        mutateNegativeControl(&$0) { $0["passed"] = false }
      },
      reject("accepted-with-constraint negative-control failure", baseline: .acceptedWithConstraint)
      {
        mutateNegativeControl(&$0) { $0["passed"] = false }
      },
      accept("accepted proof may retain a constraint") {
        mutateResult(&$0) { $0["constraints"] = ["fixture constraint"] }
      },
      reject("blank constraint") { mutateResult(&$0) { $0["constraints"] = [" "] } },
      reject("untrimmed constraint") {
        mutateResult(&$0) { $0["constraints"] = [" constraint"] }
      },
      reject("duplicate constraint") {
        mutateResult(&$0) { $0["constraints"] = ["fixture", "fixture"] }
      },
      reject("accepted-with-constraint requires a constraint", baseline: .acceptedWithConstraint) {
        mutateResult(&$0) { $0["constraints"] = [] }
      },
      reject("empty artifact collection") { $0["artifactHashes"] = [:] },
      reject("blank artifact name") {
        $0["artifactHashes"] = [" ": String(repeating: "c", count: 64)]
      },
      reject("untrimmed artifact name") {
        $0["artifactHashes"] = [" artifact": String(repeating: "c", count: 64)]
      },
      reject("artifact hash has wrong length") {
        $0["artifactHashes"] = ["artifact": String(repeating: "c", count: 63)]
      },
      reject("uppercase artifact hash") {
        $0["artifactHashes"] = ["artifact": String(repeating: "C", count: 64)]
      },
      reject("non-hexadecimal artifact hash") {
        $0["artifactHashes"] = ["artifact": String(repeating: "g", count: 64)]
      },
      accept("rejected proof may contain a failed assertion", baseline: .rejected) {
        mutateAssertion(&$0) { $0["passed"] = false }
      },
      accept("rejected proof may contain a failed negative control", baseline: .rejected) {
        mutateNegativeControl(&$0) { $0["passed"] = false }
      },
      reject("blocked proof requires blocked reason", baseline: .blocked) {
        mutateResult(&$0) { $0.removeValue(forKey: "blockedReason") }
      },
      reject("blocked proof rejects null reason", baseline: .blocked) {
        mutateResult(&$0) { $0["blockedReason"] = NSNull() }
      },
      reject("blocked proof rejects blank reason", baseline: .blocked) {
        mutateResult(&$0) { $0["blockedReason"] = " " }
      },
      reject("blocked proof rejects untrimmed reason", baseline: .blocked) {
        mutateResult(&$0) { $0["blockedReason"] = " unavailable" }
      },
      reject("accepted proof rejects blocked reason") {
        mutateResult(&$0) { $0["blockedReason"] = "unavailable" }
      },
      reject(
        "accepted-with-constraint proof rejects blocked reason", baseline: .acceptedWithConstraint
      ) {
        mutateResult(&$0) { $0["blockedReason"] = "unavailable" }
      },
      reject("rejected proof rejects blocked reason", baseline: .rejected) {
        mutateResult(&$0) { $0["blockedReason"] = "unavailable" }
      },
      accept("accepted proof accepts null blocked reason") {
        mutateResult(&$0) { $0["blockedReason"] = NSNull() }
      },
      accept(
        "accepted-with-constraint proof accepts null blocked reason",
        baseline: .acceptedWithConstraint
      ) {
        mutateResult(&$0) { $0["blockedReason"] = NSNull() }
      },
      accept("rejected proof accepts null blocked reason", baseline: .rejected) {
        mutateResult(&$0) { $0["blockedReason"] = NSNull() }
      },
      reject("unknown manifest key") { $0["unexpected"] = true },
      reject("unknown result key") { mutateResult(&$0) { $0["unexpected"] = true } },
      reject("unknown assertion key") { mutateAssertion(&$0) { $0["unexpected"] = true } },
      reject("unknown negative-control key") {
        mutateNegativeControl(&$0) { $0["unexpected"] = true }
      },
      reject("unknown verdict") { mutateResult(&$0) { $0["verdict"] = "inconclusive" } },
      accept("valid leap day and maximum offset") {
        mutateResult(&$0) { $0["startedAt"] = "2024-02-29T23:59:59+23:59" }
      },
      accept("valid fractional date-time") {
        mutateResult(&$0) { $0["startedAt"] = "2026-01-01T00:00:00.5Z" }
      },
      accept("equal timestamps") {
        mutateResult(&$0) { $0["finishedAt"] = "2026-01-01T00:00:00Z" }
      },
      reject("date-time requires full grammar") {
        mutateResult(&$0) { $0["finishedAt"] = "2026-01-01 00:00:01Z" }
      },
      reject("date-time rejects leap second") {
        mutateResult(&$0) { $0["finishedAt"] = "2026-01-01T00:00:60Z" }
      },
      reject("date-time rejects impossible day") {
        mutateResult(&$0) { $0["finishedAt"] = "2026-02-30T00:00:01Z" }
      },
      reject("date-time rejects non-leap-year February 29") {
        mutateResult(&$0) { $0["finishedAt"] = "2026-02-29T00:00:01Z" }
      },
      reject("date-time rejects hour 24") {
        mutateResult(&$0) { $0["finishedAt"] = "2026-01-01T24:00:01Z" }
      },
      reject("date-time rejects minute 60") {
        mutateResult(&$0) { $0["finishedAt"] = "2026-01-01T00:60:01Z" }
      },
      reject("date-time rejects offset hour 24") {
        mutateResult(&$0) { $0["finishedAt"] = "2026-01-01T00:00:01+24:00" }
      },
      reject("date-time rejects offset minute 60") {
        mutateResult(&$0) { $0["finishedAt"] = "2026-01-01T00:00:01+00:60" }
      },
      reject("finished timestamp cannot precede started timestamp") {
        mutateResult(&$0) { $0["finishedAt"] = "2025-12-31T23:59:59Z" }
      },
    ]

    let genericTextSurfaces: [ManifestStringSurface] = [
      ManifestStringSurface(name: "proof ID") { manifest, value in
        mutateResult(&manifest) { $0["proofID"] = value }
      },
      ManifestStringSurface(name: "tool-version key") { manifest, value in
        mutateResult(&manifest) { $0["toolVersions"] = [value: "fixture-version"] }
      },
      ManifestStringSurface(name: "tool-version value") { manifest, value in
        mutateResult(&manifest) { $0["toolVersions"] = ["swift": value] }
      },
      ManifestStringSurface(name: "requirement ID") { manifest, value in
        mutateResult(&manifest) { $0["requirementIDs"] = [value] }
      },
      ManifestStringSurface(name: "assertion name") { manifest, value in
        mutateAssertion(&manifest) { $0["name"] = value }
      },
      ManifestStringSurface(name: "negative-control name") { manifest, value in
        mutateNegativeControl(&manifest) { $0["name"] = value }
      },
      ManifestStringSurface(name: "constraint") { manifest, value in
        mutateResult(&manifest) { $0["constraints"] = [value] }
      },
      ManifestStringSurface(name: "blocked reason", baseline: .blocked) { manifest, value in
        mutateResult(&manifest) { $0["blockedReason"] = value }
      },
      ManifestStringSurface(name: "artifact name") { manifest, value in
        manifest["artifactHashes"] = [value: String(repeating: "c", count: 64)]
      },
    ]
    let lineFeedPositions = [
      ("leading LF", "\nfixture"),
      ("internal LF", "fixture\nvalue"),
      ("trailing LF", "fixture\n"),
    ]
    for surface in genericTextSurfaces {
      for (position, value) in lineFeedPositions {
        cases.append(
          reject("\(surface.name) rejects \(position)", baseline: surface.baseline) {
            surface.set(&$0, value)
          })
      }
    }

    let whiteSpaceScalars: [(String, UnicodeScalar)] = [
      ("TAB", "\u{0009}"),
      ("LF", "\u{000A}"),
      ("VT", "\u{000B}"),
      ("FF", "\u{000C}"),
      ("CR", "\u{000D}"),
      ("SPACE", "\u{0020}"),
      ("NEL", "\u{0085}"),
      ("NBSP", "\u{00A0}"),
      ("OGHAM SPACE MARK", "\u{1680}"),
      ("EN QUAD", "\u{2000}"),
      ("EM QUAD", "\u{2001}"),
      ("EN SPACE", "\u{2002}"),
      ("EM SPACE", "\u{2003}"),
      ("THREE-PER-EM SPACE", "\u{2004}"),
      ("FOUR-PER-EM SPACE", "\u{2005}"),
      ("SIX-PER-EM SPACE", "\u{2006}"),
      ("FIGURE SPACE", "\u{2007}"),
      ("PUNCTUATION SPACE", "\u{2008}"),
      ("THIN SPACE", "\u{2009}"),
      ("HAIR SPACE", "\u{200A}"),
      ("LINE SEPARATOR", "\u{2028}"),
      ("PARAGRAPH SEPARATOR", "\u{2029}"),
      ("NARROW NO-BREAK SPACE", "\u{202F}"),
      ("MEDIUM MATHEMATICAL SPACE", "\u{205F}"),
      ("IDEOGRAPHIC SPACE", "\u{3000}"),
    ]
    for (name, scalar) in whiteSpaceScalars {
      cases.append(
        reject("proof ID rejects leading \(name)") {
          mutateResult(&$0) { $0["proofID"] = String(scalar) + "fixture" }
        })
      cases.append(
        reject("proof ID rejects trailing \(name)") {
          mutateResult(&$0) { $0["proofID"] = "fixture" + String(scalar) }
        })
    }
    for (name, scalar) in [("ZERO WIDTH SPACE", "\u{200B}"), ("BYTE ORDER MARK", "\u{FEFF}")] {
      cases.append(
        accept("proof ID accepts leading \(name)") {
          mutateResult(&$0) { $0["proofID"] = String(scalar) + "fixture" }
        })
      cases.append(
        accept("proof ID accepts trailing \(name)") {
          mutateResult(&$0) { $0["proofID"] = "fixture" + String(scalar) }
        })
    }
    for (name, scalar) in [
      ("CR", "\u{000D}"),
      ("VT", "\u{000B}"),
      ("FF", "\u{000C}"),
      ("NEL", "\u{0085}"),
      ("LINE SEPARATOR", "\u{2028}"),
      ("PARAGRAPH SEPARATOR", "\u{2029}"),
    ] {
      let embedded = "fixture" + String(scalar) + "value"
      cases.append(
        reject("tool-version key rejects internal \(name)") {
          mutateResult(&$0) { $0["toolVersions"] = [embedded: "fixture-version"] }
        })
      cases.append(
        reject("requirement ID rejects internal \(name)") {
          mutateResult(&$0) { $0["requirementIDs"] = [embedded] }
        })
      cases.append(
        reject("proof ID rejects internal \(name)") {
          mutateResult(&$0) { $0["proofID"] = embedded }
        })
    }
    for (name, scalar) in [
      ("SPACE", "\u{0020}"),
      ("TAB", "\u{0009}"),
      ("NBSP", "\u{00A0}"),
      ("EM SPACE", "\u{2003}"),
    ] {
      cases.append(
        accept("proof ID accepts internal \(name)") {
          mutateResult(&$0) { $0["proofID"] = "fixture" + String(scalar) + "value" }
        })
    }

    let exactPatternSurfaces: [ManifestStringSurface] = [
      ManifestStringSurface(name: "source revision") { manifest, value in
        mutateResult(&manifest) { $0["sourceRevision"] = value }
      },
      ManifestStringSurface(name: "assertion evidence hash") { manifest, value in
        mutateAssertion(&manifest) { $0["evidenceSHA256"] = value }
      },
      ManifestStringSurface(name: "negative-control evidence hash") { manifest, value in
        mutateNegativeControl(&manifest) { $0["evidenceSHA256"] = value }
      },
      ManifestStringSurface(name: "artifact hash") { manifest, value in
        manifest["artifactHashes"] = ["artifact": value]
      },
    ]
    for surface in exactPatternSurfaces {
      let valid =
        surface.name == "source revision"
        ? String(repeating: "a", count: 40)
        : String(repeating: "a", count: 64)
      for (position, value) in [
        ("leading LF", "\n" + valid),
        (
          "internal LF",
          String(valid.prefix(valid.count / 2)) + "\n" + String(valid.dropFirst(valid.count / 2))
        ),
        ("trailing LF", valid + "\n"),
      ] {
        cases.append(
          reject("\(surface.name) rejects \(position)") { surface.set(&$0, value) })
      }
    }

    for (surfaceName, key) in [
      ("started timestamp", "startedAt"), ("finished timestamp", "finishedAt"),
    ] {
      let valid = "2026-01-01T00:00:00Z"
      for (position, value) in [
        ("leading LF", "\n" + valid),
        ("internal LF", "2026-01-01T\n00:00:00Z"),
        ("trailing LF", valid + "\n"),
      ] {
        cases.append(
          reject("\(surfaceName) rejects \(position)") {
            mutateResult(&$0) {
              $0[key] = value
              if key == "startedAt" { $0["finishedAt"] = value }
            }
          })
      }
    }

    cases += timestampOrderingCases().map(mutationCase)

    return cases
  }

  static func timestampOrderingCases() -> [ManifestTimestampOrderingCase] {
    let extremeFraction = String(repeating: "1234567890", count: 1_000)
    return [
      ManifestTimestampOrderingCase(
        name: "decreasing sub-millisecond fraction",
        startedAt: "2026-01-01T00:00:00.0002Z",
        finishedAt: "2026-01-01T00:00:00.0001Z",
        expectedAccepted: false
      ),
      ManifestTimestampOrderingCase(
        name: "increasing sub-millisecond fraction",
        startedAt: "2026-01-01T00:00:00.0001Z",
        finishedAt: "2026-01-01T00:00:00.0002Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "equal sub-millisecond fraction",
        startedAt: "2026-01-01T00:00:00.0002Z",
        finishedAt: "2026-01-01T00:00:00.0002Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "decreasing arbitrary precision fraction",
        startedAt: "2026-01-01T00:00:00.1234567890123456789012Z",
        finishedAt: "2026-01-01T00:00:00.1234567890123456789011Z",
        expectedAccepted: false
      ),
      ManifestTimestampOrderingCase(
        name: "increasing arbitrary precision fraction",
        startedAt: "2026-01-01T00:00:00.1234567890123456789011Z",
        finishedAt: "2026-01-01T00:00:00.1234567890123456789012Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "missing fraction equals trailing zeros",
        startedAt: "2026-01-01T00:00:00Z",
        finishedAt: "2026-01-01T00:00:00.0000000000000000000000Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "trailing zeros equal missing fraction",
        startedAt: "2026-01-01T00:00:00.0000000000000000000000Z",
        finishedAt: "2026-01-01T00:00:00Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "nine tenths precedes one tenth false",
        startedAt: "2026-01-01T00:00:00.9Z",
        finishedAt: "2026-01-01T00:00:00.10Z",
        expectedAccepted: false
      ),
      ManifestTimestampOrderingCase(
        name: "one tenth precedes nine tenths",
        startedAt: "2026-01-01T00:00:00.10Z",
        finishedAt: "2026-01-01T00:00:00.9Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "decreasing across UTC day boundary",
        startedAt: "2026-01-02T00:00:00Z",
        finishedAt: "2026-01-01T23:59:59.9999999999999999999999Z",
        expectedAccepted: false
      ),
      ManifestTimestampOrderingCase(
        name: "increasing across UTC day boundary",
        startedAt: "2026-01-01T23:59:59.9999999999999999999999Z",
        finishedAt: "2026-01-02T00:00:00Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "equivalent instants across numeric offsets",
        startedAt: "2026-01-01T00:00:00+01:00",
        finishedAt: "2025-12-31T18:00:00-05:00",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "decreasing instants across numeric offsets",
        startedAt: "2026-01-01T00:00:00-05:00",
        finishedAt: "2026-01-01T06:00:00+02:00",
        expectedAccepted: false
      ),
      ManifestTimestampOrderingCase(
        name: "increasing instants across numeric offsets",
        startedAt: "2026-01-01T06:00:00+02:00",
        finishedAt: "2026-01-01T00:00:00-05:00",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "year one equality",
        startedAt: "0001-01-01T00:00:00Z",
        finishedAt: "0001-01-01T00:00:00Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "year one increasing second",
        startedAt: "0001-01-01T00:00:00Z",
        finishedAt: "0001-01-01T00:00:01Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "year one decreasing second",
        startedAt: "0001-01-01T00:00:01Z",
        finishedAt: "0001-01-01T00:00:00Z",
        expectedAccepted: false
      ),
      ManifestTimestampOrderingCase(
        name: "year one equivalent numeric offsets",
        startedAt: "0001-01-01T12:00:00+12:00",
        finishedAt: "0001-01-01T00:00:00Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "year one increasing numeric offsets",
        startedAt: "0001-01-01T12:00:00+12:00",
        finishedAt: "0001-01-01T00:00:00-01:00",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "year one decreasing numeric offsets",
        startedAt: "0001-01-01T00:00:00-01:00",
        finishedAt: "0001-01-01T12:00:00+12:00",
        expectedAccepted: false
      ),
      ManifestTimestampOrderingCase(
        name: "increasing seconds immediately before Unix epoch",
        startedAt: "1969-12-31T23:59:58Z",
        finishedAt: "1969-12-31T23:59:59Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "decreasing seconds immediately before Unix epoch",
        startedAt: "1969-12-31T23:59:59Z",
        finishedAt: "1969-12-31T23:59:58Z",
        expectedAccepted: false
      ),
      ManifestTimestampOrderingCase(
        name: "pre-epoch second equivalent across numeric offset",
        startedAt: "1970-01-01T00:59:59+01:00",
        finishedAt: "1969-12-31T23:59:59Z",
        expectedAccepted: true
      ),
      ManifestTimestampOrderingCase(
        name: "ten-thousand-digit fraction equality",
        startedAt: "2026-01-01T00:00:00." + extremeFraction + "Z",
        finishedAt: "2026-01-01T00:00:00." + extremeFraction + "Z",
        expectedAccepted: true
      ),
    ]
  }

  private static func mutationCase(
    for orderingCase: ManifestTimestampOrderingCase
  ) -> ManifestMutationCase {
    let mutation: (inout [String: Any]) -> Void = { manifest in
      mutateResult(&manifest) {
        $0["startedAt"] = orderingCase.startedAt
        $0["finishedAt"] = orderingCase.finishedAt
      }
    }
    return orderingCase.expectedAccepted
      ? accept(orderingCase.name, mutation)
      : reject(orderingCase.name, mutation)
  }

  private static func completeManifest() throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: TestSupport.fixture(named: "complete.json"))
      as! [String: Any]
  }

  private static func apply(_ baseline: ManifestBaseline, to manifest: inout [String: Any]) {
    switch baseline {
    case .accepted:
      break
    case .acceptedWithConstraint:
      mutateResult(&manifest) {
        $0["verdict"] = "accepted-with-constraint"
        $0["constraints"] = ["fixture constraint"]
      }
    case .rejected:
      mutateResult(&manifest) { $0["verdict"] = "rejected" }
    case .blocked:
      mutateResult(&manifest) {
        $0["verdict"] = "blocked"
        $0["blockedReason"] = "fixture unavailable"
      }
    }
  }

  private static func accept(
    _ name: String,
    baseline: ManifestBaseline = .accepted,
    _ mutation: @escaping (inout [String: Any]) -> Void
  ) -> ManifestMutationCase {
    ManifestMutationCase(
      name: name, baseline: baseline, expectedAccepted: true, rawRevisionJSON: nil,
      mutate: mutation)
  }

  private static func reject(
    _ name: String,
    baseline: ManifestBaseline = .accepted,
    _ mutation: @escaping (inout [String: Any]) -> Void
  ) -> ManifestMutationCase {
    ManifestMutationCase(
      name: name, baseline: baseline, expectedAccepted: false, rawRevisionJSON: nil,
      mutate: mutation)
  }

  private static func revision(
    _ name: String,
    rawJSON: String,
    accepted: Bool
  ) -> ManifestMutationCase {
    ManifestMutationCase(
      name: name,
      baseline: .accepted,
      expectedAccepted: accepted,
      rawRevisionJSON: rawJSON,
      mutate: { _ in }
    )
  }
}

private enum ManifestMutationCorpusError: Error {
  case missingRevision
}

private struct ManifestStringSurface {
  let name: String
  let baseline: ManifestBaseline
  let set: (inout [String: Any], String) -> Void

  init(
    name: String,
    baseline: ManifestBaseline = .accepted,
    set: @escaping (inout [String: Any], String) -> Void
  ) {
    self.name = name
    self.baseline = baseline
    self.set = set
  }
}

private func mutateResult(
  _ manifest: inout [String: Any],
  _ mutation: (inout [String: Any]) -> Void
) {
  var result = manifest["result"] as! [String: Any]
  mutation(&result)
  manifest["result"] = result
}

private func mutateAssertion(
  _ manifest: inout [String: Any],
  _ mutation: (inout [String: Any]) -> Void
) {
  mutateResult(&manifest) { result in
    var assertions = result["assertions"] as! [[String: Any]]
    mutation(&assertions[0])
    result["assertions"] = assertions
  }
}

private func mutateNegativeControl(
  _ manifest: inout [String: Any],
  _ mutation: (inout [String: Any]) -> Void
) {
  mutateResult(&manifest) { result in
    var negativeControl = result["negativeControl"] as! [String: Any]
    mutation(&negativeControl)
    result["negativeControl"] = negativeControl
  }
}
