import XCTest
import SessionAllocation

/// Playbooks plan A9: the spend guard finds a model's own bucket with `LaunchAdvisor`'s matcher,
/// made public with no behavior change. `Allocator`'s exact-key lookup fails open: a full model id
/// never equals a bucket name, so it never sees the bucket.
final class ModelBucketMatcherTests: XCTestCase {
  /// ⟲ `ClaudeUsageParser` stores the `seven_day_opus` wire limit as the bucket "opus". The alias the
  /// launch bar uses and the full model id both find it; an exact-key lookup finds neither.
  func testOpusModelFindsTheBucketTheSevenDayOpusLimitIsStoredAs() {
    let perModel = ["opus": 0.83, "sonnet": 0.1]

    for model in ["opus", "claude-opus-5-5", "Claude Opus 5.5"] {
      XCTAssertEqual(
        LaunchAdvisor.modelBucket(for: model, in: perModel), ModelBucketUsage(name: "opus", used: 0.83), model)
    }
    XCTAssertNil(perModel["claude-opus-5-5"], "the exact-key lookup this matcher replaces")
  }

  func testAModelNamedAfterABucketWithAVersionIsAnAlias() {
    XCTAssertEqual(
      LaunchAdvisor.modelBucket(for: "haiku", in: ["haiku 4.5": 0.4]), ModelBucketUsage(name: "haiku 4.5", used: 0.4))
  }

  func testPartOfAWordIsNoMatch() {
    XCTAssertNil(LaunchAdvisor.modelBucket(for: "fablesque", in: ["fable": 0.9]))
  }

  func testAnotherModelWordIsNoAlias() {
    XCTAssertNil(LaunchAdvisor.modelBucket(for: "gpt", in: ["gpt-5.3-codex-spark": 0.9]))
  }

  func testNoBucketsMeansNoMatch() {
    XCTAssertNil(LaunchAdvisor.modelBucket(for: "sonnet", in: [:]))
  }

  /// ⟲ Two buckets match: the fuller one is the model's limit.
  func testTheFullestMatchingBucketWins() {
    let perModel = ["fable": 0.2, "claude fable": 0.7]

    XCTAssertEqual(
      LaunchAdvisor.modelBucket(for: "claude-fable-5-1", in: perModel), ModelBucketUsage(name: "claude fable", used: 0.7))
  }

  /// A broken (non-finite) bucket counts as fullest, so a caller sees it and fails closed.
  func testANonFiniteBucketIsNeverPassedOver() {
    let bucket = LaunchAdvisor.modelBucket(for: "fable", in: ["fable": .nan, "claude fable": 0.9])

    XCTAssertEqual(bucket?.name, "fable")
    XCTAssertEqual(bucket?.used.isFinite, false)
  }
}
