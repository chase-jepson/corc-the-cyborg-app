/// One thing the fence check after a run found (plan §3.3 step 10). Either kind is a fence breach:
/// the playbook pauses and the copy is kept. They differ in what the run may say happened.
enum FenceProblem: Equatable, Sendable {
  /// Something the audit may only read changed.
  case changed(String)
  /// Something could not be checked, so the check fails closed; no change was seen. `subject` is what
  /// the run's reason calls it, like "the run's copy".
  case unchecked(String, subject: String)

  /// What the run record keeps.
  var text: String {
    switch self {
    case .changed(let text), .unchecked(let text, _): text
    }
  }

  /// The run's reason when the CLI sent a report but the check did not pass. Only a change that was
  /// seen says the agent changed something (review PP8: a store that could not be read did not).
  /// `problems` is never empty.
  static func unrecordedReason(_ problems: [FenceProblem]) -> String {
    var subjects: [String] = []
    for problem in problems {
      switch problem {
      case .changed:
        return "The agent changed things it may only read, so its findings were not recorded."
      case .unchecked(_, let subject):
        if !subjects.contains(subject) { subjects.append(subject) }
      }
    }
    let unchecked = subjects.joined(separator: " or ")
    return "Corc could not check \(unchecked), so it treated the run as unsafe and did not record its findings."
  }
}
