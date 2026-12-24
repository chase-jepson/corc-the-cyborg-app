import AppKit

/// Corc's question field is no login, code or address field, so AutoFill never offers its completion list there (Q1
/// saw that list's window, SPRoundedWindow, flash over the bubble and take key). AppKit's AutoFill heuristic offers
/// credentials to a field typed as a user name or password, or guessed to be one when it has no type, and delivered
/// one-time codes to an untyped field; a field typed as anything else gets neither.
public enum CorcQuestionField {
  public static let contentType = NSTextContentType(rawValue: "dev.commandos.corc-question")
  /// Identifies only the editable question field for its window's field-editor substitution.
  public static let editorIdentifier = NSUserInterfaceItemIdentifier("dev.commandos.corc-question-editor")
}
