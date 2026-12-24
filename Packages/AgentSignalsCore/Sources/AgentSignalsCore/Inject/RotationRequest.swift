/// The rotation's handoff request. It lives here so the tests that read its echo drive the real words;
/// SessionRotation's `RotationTemplates` sends it.
///
/// Its Enter goes on the output (`EchoCheck`): the nonce must show in the bytes since the paste. Claude's box
/// has a capped height, so in a short pane it draws only the last rows (5 at 58x20). So the last nonce ends the text,
/// with no stop after it: a reply's marker line must equal the words asked for (`HandoffCapture`).
public enum RotationRequest {
  public static func text(nonce: String) -> String {
    "\(CorcWords.rotation.current)\(nonce): this session is nearly full, and a fresh session will take over your work. "
      + "Do not start new work and write no files. Reply with one final message that holds the whole handoff: "
      + "the goal, work done, work in progress, next steps, key files and decisions, open questions. "
      + "End the handoff with one line STATUS: working (you can carry on alone), STATUS: waiting (you were told to wait or "
      + "need the user's OK or answer), STATUS: blocked (something outside stops you) or STATUS: done (nothing is left). "
      + "Put the handoff between a line \(ReplyCapture.handoffBeginWord) \(nonce) and a line \(ReplyCapture.handoffEndWord) \(nonce)"
  }
}
