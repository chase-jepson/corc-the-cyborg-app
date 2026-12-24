import XCTest
@testable import SessionAllocation

/// S4.1 — routing advice at launch (plan §4, A9, Q5). Advice reads only `.exact` facts, judges an
/// account on the windows it has, never suggests across the personal/work line, and says nothing
/// while usage is off.
final class LaunchAdvisorTests: XCTestCase {
  private let allFour: [Subscription] = [.claudePersonal, .claudeWork, .codexPersonal, .codexWork]
  private let thisMac: [Subscription] = [.claudePersonal, .codexPersonal]

  /// `modelWindows` nil = every model bucket is weekly, as Claude's are; Codex tests name their own.
  private func quota(
    _ sub: Subscription, fiveHour: Double? = 0, weekly: Double? = 0, perModel: [String: Double] = [:],
    modelWindows: [String: String]? = nil, freshness: QuotaFreshness = .exact
  ) -> (Subscription, LaunchQuota) {
    let facts = QuotaFacts(
      subscription: sub, fiveHourFraction: fiveHour ?? 0, weeklyFraction: weekly ?? 0,
      perModelFraction: perModel, freshness: freshness)
    return (
      sub,
      LaunchQuota(
        facts: facts, hasFiveHourWindow: fiveHour != nil, hasWeeklyWindow: weekly != nil,
        modelBucketWindows: modelWindows ?? perModel.mapValues { _ in "weekly" })
    )
  }

  private func advise(
    provider: Provider = .claude, accounts: [Subscription]? = nil, pick: Workspace? = .personal,
    model: String = "haiku", _ quotas: [(Subscription, LaunchQuota)], isUsageOn: Bool = true
  ) -> LaunchAdvice {
    LaunchAdvisor().advise(
      provider: provider, accounts: accounts ?? thisMac, currentPick: pick, model: model,
      quotas: Dictionary(uniqueKeysWithValues: quotas), isUsageOn: isUsageOn)
  }

  // MARK: Usage off

  func testUsageOffGivesNoBadgesNoSuggestionAndNoHints() {
    let advice = advise(
      model: "fable",
      [quota(.claudePersonal, fiveHour: 1.0, weekly: 0.9, perModel: ["fable": 0.95]),
       quota(.codexPersonal, fiveHour: nil, weekly: 0.1)],
      isUsageOn: false)
    XCTAssertEqual(advice, .off)
    XCTAssertTrue(advice.badges.isEmpty)
    XCTAssertNil(advice.suggestion)
    XCTAssertNil(advice.adviceLine(suggested: .personal))
    XCTAssertNil(advice.limitWarning)
  }

  // MARK: Headroom badges

  func testHeadroomIsTheTightestWindowThatExists() {
    let advice = advise([quota(.claudePersonal, fiveHour: 0.42, weekly: 0.61)])
    XCTAssertEqual(advice.badge(for: .personal), AccountBadge(workspace: .personal, headroom: .left(percent: 39)))
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · 39% left")
  }

  func testPercentsFloorLikeTheUsageSidebar() {
    // The sidebar shows used 42.6 % as "42%", so the badge says 58 % left. 29 % used is 0.29, whose
    // ×100 is 28.999…; it must still read as 29 % used.
    XCTAssertEqual(
      advise([quota(.claudePersonal, fiveHour: 0.426, weekly: 0.1)]).badge(for: .personal)?.text, "Personal · 58% left")
    XCTAssertEqual(
      advise([quota(.claudePersonal, fiveHour: 0.29, weekly: 0.1)]).badge(for: .personal)?.text, "Personal · 71% left")
    XCTAssertEqual(
      advise(model: "fable", [quota(.claudePersonal, perModel: ["fable": 0.926])]).modelHint, "Fable weekly at 92%")
  }

  func testMissingFiveHourWindowIsJudgedOnWeeklyAlone() {
    // Codex Pro: no 5-hour window. Whatever its 5-hour number says, it is not a window.
    let advice = advise(provider: .codex, [quota(.codexPersonal, fiveHour: nil, weekly: 0.30)])
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · 70% left")
    let noisy = LaunchQuota(
      facts: QuotaFacts(subscription: .codexPersonal, fiveHourFraction: 0.95, weeklyFraction: 0.30, freshness: .exact),
      hasFiveHourWindow: false, hasWeeklyWindow: true)
    let advised = LaunchAdvisor().advise(
      provider: .codex, accounts: thisMac, currentPick: .personal, model: "gpt-6-sol",
      quotas: [.codexPersonal: noisy], isUsageOn: true)
    XCTAssertEqual(advised.badge(for: .personal)?.headroom, .left(percent: 70))
  }

  func testMissingWeeklyWindowIsUnknownNeverZeroUsed() {
    // Even stamped exact: a 0 weekly fraction with no weekly window is no number.
    let advice = advise([quota(.claudePersonal, fiveHour: 0.10, weekly: nil)])
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · usage unknown")
    XCTAssertNil(advice.suggestion)
  }

  func testStaleFactsShowStaleAndNeverSuggest() {
    let advice = advise([quota(.claudePersonal, fiveHour: 0.10, weekly: 0.10, freshness: .stale)])
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · usage stale")
    XCTAssertNil(advice.suggestion)
  }

  func testUnknownFactsShowUnknownAndNeverSuggest() {
    let advice = advise([quota(.claudePersonal, fiveHour: 0.10, weekly: 0.10, freshness: .unknown)])
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · usage unknown")
    XCTAssertNil(advice.suggestion)
  }

  func testAccountWithNoFactsIsUnknown() {
    let advice = advise([])
    XCTAssertEqual(advice.badges, [AccountBadge(workspace: .personal, headroom: .unknown)])
  }

  func testPickerTitleIsThePlainNameWhileUsageIsOff() {
    let quotas = [quota(.claudePersonal, fiveHour: 0.42, weekly: 0.10)]
    XCTAssertEqual(advise(quotas, isUsageOn: false).pickerTitle(for: .personal), "Personal")
    XCTAssertEqual(advise(quotas).pickerTitle(for: .personal), "Personal · 58% left")
  }

  func testBadgesCoverOnlyTheChosenProviderInAccountOrder() {
    let advice = advise(
      accounts: allFour,
      [quota(.claudePersonal, weekly: 0.2), quota(.claudeWork, weekly: 0.5), quota(.codexPersonal, weekly: 0.1)])
    XCTAssertEqual(advice.badges.map(\.text), ["Personal · 80% left", "Work · 50% left"])
  }

  // MARK: Suggestion (pre-select input)

  func testExactFactsSuggestTheCurrentClassAccount() {
    let advice = advise([quota(.claudePersonal, fiveHour: 0.42, weekly: 0.10)])
    XCTAssertEqual(advice.suggestion, .personal)
    XCTAssertEqual(advice.adviceLine(suggested: .personal), "Suggested: Personal (58% left)")
  }

  func testSuggestionNeverCrossesThePersonalWorkLine() {
    // Work has far more room, but the pick is Personal: advice stays on Personal's side.
    let quotas = [quota(.claudePersonal, weekly: 0.95), quota(.claudeWork, weekly: 0.05)]
    XCTAssertEqual(advise(accounts: allFour, pick: .personal, quotas).suggestion, .personal)
    XCTAssertEqual(advise(accounts: allFour, pick: .work, quotas).suggestion, .work)
  }

  func testNoSuggestionWhenTheClassHasNoAccountForThisProvider() {
    // Claude Personal → Codex, but this Mac has only Codex Work: never suggest across the line.
    let advice = advise(
      provider: .codex, accounts: [.claudePersonal, .codexWork], pick: .personal,
      [quota(.codexWork, fiveHour: nil, weekly: 0.05)])
    XCTAssertNil(advice.suggestion)
  }

  func testAccountAtLimitIsNeverSuggested() {
    XCTAssertNil(advise([quota(.claudePersonal, fiveHour: 1.0, weekly: 0.2)]).suggestion)
  }

  func testNoPickMeansNoSuggestion() {
    XCTAssertNil(advise(pick: nil, [quota(.claudePersonal, weekly: 0.2)]).suggestion)
  }

  // MARK: Cross-provider hint (Q5)

  func testEveryChosenAccountBusyHintsTheOtherProvider() {
    let advice = advise([quota(.claudePersonal, fiveHour: 0.80, weekly: 0.30), quota(.codexPersonal, fiveHour: nil, weekly: 0.20)])
    XCTAssertEqual(advice.providerHint, "Codex has more room")
    XCTAssertEqual(advice.suggestion, .personal, "the hint never flips the provider")
  }

  func testBusyThresholdIsInclusive() {
    let advice = advise([quota(.claudePersonal, fiveHour: 0.10, weekly: 0.75), quota(.codexPersonal, fiveHour: nil, weekly: 0.20)])
    XCTAssertEqual(advice.providerHint, "Codex has more room")
  }

  func testNoHintWhileAnyChosenAccountHasRoom() {
    let advice = advise(
      accounts: allFour,
      [quota(.claudePersonal, weekly: 0.80), quota(.claudeWork, weekly: 0.50), quota(.codexPersonal, weekly: 0.10)])
    XCTAssertNil(advice.providerHint)
  }

  func testNoHintWhenAChosenAccountIsNotExact() {
    // A stale account cannot be said to be busy.
    let advice = advise(
      accounts: allFour,
      [quota(.claudePersonal, weekly: 0.80), quota(.claudeWork, weekly: 0.90, freshness: .stale),
       quota(.codexPersonal, weekly: 0.10)])
    XCTAssertNil(advice.providerHint)
  }

  func testNoHintWhenTheOtherProviderHasNoKnownRoom() {
    XCTAssertNil(advise([quota(.claudePersonal, weekly: 0.80), quota(.codexPersonal, weekly: 0.90)]).providerHint)
    XCTAssertNil(
      advise([quota(.claudePersonal, weekly: 0.80), quota(.codexPersonal, weekly: 0.10, freshness: .stale)]).providerHint)
  }

  func testNoHintTowardAnAccountAcrossThePersonalWorkLine() {
    let advice = advise(
      accounts: [.claudePersonal, .codexWork], pick: .personal,
      [quota(.claudePersonal, weekly: 0.80), quota(.codexWork, weekly: 0.10)])
    XCTAssertNil(advice.providerHint)
  }

  // MARK: Model hint

  func testChosenModelBucketAtNinetyPercentHints() {
    let advice = advise(model: "fable", [quota(.claudePersonal, weekly: 0.30, perModel: ["fable": 0.92])])
    XCTAssertEqual(advice.modelHint, "Fable weekly at 92%")
  }

  func testModelHintMatchesAFullModelSlug() {
    let advice = advise(model: "claude-fable-5-1", [quota(.claudePersonal, weekly: 0.30, perModel: ["fable": 0.90])])
    XCTAssertEqual(advice.modelHint, "Fable weekly at 90%")
  }

  func testNoModelHintBelowNinetyPercent() {
    XCTAssertNil(advise(model: "fable", [quota(.claudePersonal, perModel: ["fable": 0.89])]).modelHint)
  }

  func testNoModelHintWhenTheModelHasNoBucketOfItsOwn() {
    // Another model's full bucket says nothing about the chosen model.
    XCTAssertNil(advise(model: "haiku", [quota(.claudePersonal, perModel: ["fable": 0.99])]).modelHint)
    XCTAssertNil(advise(model: "fablesque", [quota(.claudePersonal, perModel: ["fable": 0.99])]).modelHint)
  }

  func testNoModelHintFromStaleFacts() {
    XCTAssertNil(advise(model: "fable", [quota(.claudePersonal, perModel: ["fable": 0.95], freshness: .stale)]).modelHint)
  }

  func testModelHintNamesTheBucketByTheWindowItReported() {
    // A Codex model bucket can be a short window: the hint says the window the provider reported.
    let advice = advise(
      provider: .codex, model: "gpt-5-codex-spark",
      [quota(.codexPersonal, fiveHour: nil, weekly: 0.1, perModel: ["spark": 0.95], modelWindows: ["spark": "5h"])])
    XCTAssertEqual(advice.modelHint, "Spark 5h at 95%")
  }

  func testModelHintNeverGuessesAWindowItWasNotTold() {
    let advice = advise(
      provider: .codex, model: "gpt-5-codex-spark",
      [quota(.codexPersonal, fiveHour: nil, weekly: 0.1, perModel: ["spark": 1.0], modelWindows: [:])])
    XCTAssertEqual(advice.modelHint, "Spark at 100%")
    XCTAssertEqual(advice.limitWarning, "Personal is at its Spark limit")
  }

  func testBucketNamesAreCapitalizedLikeTheUsageSidebar() {
    XCTAssertEqual(
      advise(model: "claude-sonnet-4-5", [quota(.claudePersonal, perModel: ["sonnet 4.5": 0.92])]).modelHint,
      "Sonnet 4.5 weekly at 92%")
    XCTAssertEqual(
      advise(
        provider: .codex, model: "gpt-5-codex-spark",
        [quota(
          .codexPersonal, fiveHour: nil, perModel: ["gpt-5-codex-spark": 0.93],
          modelWindows: ["gpt-5-codex-spark": "5h"])]
      ).modelHint,
      "Gpt-5-codex-spark 5h at 93%")
  }

  // MARK: The chosen model's own bucket

  func testAnAliasModelMatchesItsVersionedOrQualifiedBucket() {
    // The model field says "haiku"; the provider names the bucket "haiku 4.5". A false match only
    // errs toward less room, so both directions count.
    for (model, bucket) in [("haiku", "haiku 4.5"), ("sonnet", "sonnet 4.5"), ("fable", "claude fable")] {
      let advice = advise(model: model, [quota(.claudePersonal, fiveHour: 0.10, weekly: 0.20, perModel: [bucket: 1.0])])
      XCTAssertEqual(advice.badge(for: .personal)?.headroom, .atLimit, "\(model) / \(bucket)")
      XCTAssertNil(advice.suggestion, "\(model) / \(bucket)")
    }
  }

  func testAReverseMatchAddsOnlyVersionNumbersOrTheVendorWord() {
    // "gpt" is no alias of the Spark model: a bucket that adds a name word is another model, and a
    // false match here would steer Chase to Claude and flash red while he types.
    for model in ["gpt-5.3-codex", "gpt-5", "gpt"] {
      let advice = advise(
        provider: .codex, model: model,
        [quota(
          .codexPersonal, fiveHour: 0.05, weekly: 0.10, perModel: ["gpt-5.3-codex-spark": 1.0],
          modelWindows: ["gpt-5.3-codex-spark": "5h"]),
         quota(.claudePersonal, weekly: 0.10)])
      XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · 90% left", model)
      XCTAssertEqual(advice.suggestion, .personal, model)
      XCTAssertNil(advice.providerHint, model)
      XCTAssertNil(advice.limitWarning, model)
    }
    let vendorOnly = advise(model: "claude", [quota(.claudePersonal, weekly: 0.20, perModel: ["claude fable": 1.0])])
    XCTAssertEqual(vendorOnly.badge(for: .personal)?.text, "Personal · 80% left", "\"claude\" is no model")
  }

  func testAQualifiedModelStillMatchesItsShorterBucket() {
    let advice = advise(
      provider: .codex, model: "gpt-6-sol",
      [quota(.codexPersonal, fiveHour: nil, weekly: 0.20, perModel: ["gpt-6": 1.0], modelWindows: ["gpt-6": "5h"])])
    XCTAssertEqual(advice.badge(for: .personal)?.headroom, .atLimit)
  }

  func testAnUnrelatedOrEmptyModelMatchesNoBucket() {
    for model in ["opus", ""] {
      let advice = advise(model: model, [quota(.claudePersonal, weekly: 0.20, perModel: ["haiku 4.5": 1.0])])
      XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · 80% left", "model \"\(model)\"")
    }
  }

  func testChosenModelBucketCountsTowardHeadroom() {
    // 5-hour 10 %, weekly 20 %, but Fable's own bucket is at 50 %: a Fable agent has 50 % left.
    let advice = advise(
      model: "fable", [quota(.claudePersonal, fiveHour: 0.10, weekly: 0.20, perModel: ["fable": 0.50])])
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · 50% left")
    XCTAssertEqual(advice.adviceLine(suggested: .personal), "Suggested: Personal (50% left)")
  }

  func testChosenModelBucketAtLimitPutsTheAccountAtLimit() {
    let advice = advise(
      model: "claude-fable-5-1", [quota(.claudePersonal, fiveHour: 0.10, weekly: 0.20, perModel: ["fable": 1.0])])
    XCTAssertEqual(advice.badge(for: .personal)?.headroom, .atLimit)
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · at limit")
    XCTAssertEqual(advice.badge(for: .personal)?.isAtLimit, true)
    XCTAssertNil(advice.suggestion, "an account at its limit for this model is never suggested")
    XCTAssertEqual(advice.limitWarning, "Personal is at its Fable weekly limit")
  }

  func testAnotherModelsBucketNeverCountsTowardHeadroom() {
    let advice = advise(
      model: "haiku", [quota(.claudePersonal, fiveHour: 0.10, weekly: 0.20, perModel: ["fable": 1.0])])
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · 80% left")
    XCTAssertEqual(advice.badge(for: .personal)?.isAtLimit, false)
    XCTAssertEqual(advice.suggestion, .personal)
    XCTAssertNil(advice.limitWarning)
  }

  func testChosenModelBucketCountsTowardTheProviderHint() {
    // The plan windows have room, but a Fable agent does not: the badge and the hint agree.
    let advice = advise(
      model: "fable",
      [quota(.claudePersonal, fiveHour: 0.10, weekly: 0.20, perModel: ["fable": 0.80]),
       quota(.codexPersonal, fiveHour: nil, weekly: 0.20)])
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · 20% left")
    XCTAssertEqual(advice.providerHint, "Codex has more room")
  }

  // MARK: Numbers that are not numbers

  func testNonFiniteFractionsReadAsUnknownNeverAPercent() {
    for bad in [Double.nan, .infinity, -.infinity] {
      let readings = [
        quota(.claudePersonal, fiveHour: bad, weekly: 0.2),
        quota(.claudePersonal, fiveHour: 0.2, weekly: bad),
        quota(.claudePersonal, fiveHour: 0.2, weekly: 0.2, perModel: ["fable": bad]),
      ]
      for reading in readings {
        let advice = advise(model: "fable", [reading, quota(.codexPersonal, fiveHour: nil, weekly: 0.1)])
        XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · usage unknown", "\(bad)")
        XCTAssertNil(advice.suggestion, "\(bad)")
        XCTAssertNil(advice.providerHint, "\(bad)")
        XCTAssertNil(advice.modelHint, "\(bad)")
        XCTAssertNil(advice.limitWarning, "\(bad)")
      }
    }
  }

  func testNonFiniteBucketAmongSeveralMatchesIsNeverPassedOver() {
    // Both buckets name the chosen model; the broken one must not lose to the readable one.
    let advice = advise(
      model: "claude-fable-5-1", [quota(.claudePersonal, weekly: 0.2, perModel: ["claude fable": 0.3, "fable": .nan])])
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · usage unknown")
  }

  func testNonFiniteBucketOfAnotherModelIsIgnored() {
    let advice = advise(model: "haiku", [quota(.claudePersonal, weekly: 0.2, perModel: ["fable": .nan])])
    XCTAssertEqual(advice.badge(for: .personal)?.text, "Personal · 80% left")
  }

  func testAdviceLineJoinsSuggestionAndHints() {
    let advice = advise(
      model: "fable",
      [quota(.claudePersonal, fiveHour: 0.80, perModel: ["fable": 0.92]), quota(.codexPersonal, fiveHour: nil, weekly: 0.2)])
    XCTAssertEqual(
      advice.adviceLine(suggested: .personal),
      "Suggested: Personal (8% left) · Codex has more room · Fable weekly at 92%")
    XCTAssertEqual(advice.adviceLine(suggested: nil), "Codex has more room · Fable weekly at 92%")
  }

  // MARK: Compact caption

  func testCompactBadgeStepsAsideWhileTheAdviceLineNamesTheSameAccount() {
    let advice = advise([quota(.claudePersonal, fiveHour: 0.42, weekly: 0.10)])
    XCTAssertEqual(advice.adviceLine(suggested: .personal), "Suggested: Personal (58% left)")
    XCTAssertNil(advice.compactBadge(selected: .personal, suggested: .personal))
  }

  func testCompactBadgeShowsWhenTheAdviceLineDoesNotNameTheAccount() {
    let advice = advise([quota(.claudePersonal, fiveHour: 0.42, weekly: 0.10)])
    XCTAssertEqual(advice.compactBadge(selected: .personal, suggested: nil)?.text, "Personal · 58% left", "hand pick")
    let atLimit = advise([quota(.claudePersonal, fiveHour: 1.0, weekly: 0.10)])
    XCTAssertEqual(atLimit.compactBadge(selected: .personal, suggested: .personal)?.text, "Personal · at limit")
    let stale = advise([quota(.claudePersonal, freshness: .stale)])
    XCTAssertEqual(stale.compactBadge(selected: .personal, suggested: nil)?.text, "Personal · usage stale")
    XCTAssertNil(advice.compactBadge(selected: nil, suggested: nil))
    XCTAssertNil(advise([quota(.claudePersonal)], isUsageOn: false).compactBadge(selected: .personal, suggested: nil))
  }

  // MARK: At limit

  func testSelectedAccountAtLimitWarnsInline() {
    XCTAssertEqual(
      advise([quota(.claudePersonal, fiveHour: 1.0, weekly: 0.4)]).limitWarning, "Personal is at its 5h limit")
    XCTAssertEqual(
      advise([quota(.claudePersonal, fiveHour: 0.4, weekly: 1.0)]).limitWarning, "Personal is at its weekly limit")
    XCTAssertEqual(
      advise([quota(.claudePersonal, fiveHour: 1.0, weekly: 1.0)]).limitWarning,
      "Personal is at its 5h and weekly limits")
  }

  func testAccountAtItsLimitSaysAtLimitNotZeroLeft() {
    let badge = advise([quota(.claudePersonal, fiveHour: 1.0, weekly: 0.4)]).badge(for: .personal)
    XCTAssertEqual(badge?.text, "Personal · at limit")
    XCTAssertEqual(badge?.isAtLimit, true)
  }

  func testLimitWarningListsEveryFullWindow() {
    XCTAssertEqual(
      advise(model: "fable", [quota(.claudePersonal, fiveHour: 1.0, weekly: 1.0, perModel: ["fable": 1.0])]).limitWarning,
      "Personal is at its 5h, weekly and Fable weekly limits")
  }

  func testNoLimitWarningBelowOneHundredPercent() {
    XCTAssertNil(advise([quota(.claudePersonal, fiveHour: 0.99, weekly: 0.99)]).limitWarning)
  }

  func testLimitWarningIgnoresAWindowThatDoesNotExist() {
    let noisy = LaunchQuota(
      facts: QuotaFacts(subscription: .codexPersonal, fiveHourFraction: 1.0, weeklyFraction: 0.30, freshness: .exact),
      hasFiveHourWindow: false, hasWeeklyWindow: true)
    let advice = LaunchAdvisor().advise(
      provider: .codex, accounts: thisMac, currentPick: .personal, model: "gpt-6-sol",
      quotas: [.codexPersonal: noisy], isUsageOn: true)
    XCTAssertNil(advice.limitWarning)
  }

  func testLimitWarningIsOnlyForTheSelectedAccount() {
    let advice = advise(
      accounts: allFour, pick: .personal, [quota(.claudePersonal, weekly: 0.4), quota(.claudeWork, weekly: 1.0)])
    XCTAssertNil(advice.limitWarning)
  }
}
