import Foundation

/// Holds a button's action until a text field gives up focus, so the field
/// hands over text it's still holding before the action reads its binding.
///
/// A focused field can keep the end of what was typed to itself, out of
/// its binding: an inline prediction or a word being composed on iOS, a
/// letter with an accent being picked on the Mac. A button tapped while the
/// field is focused doesn't take focus from it, so without this the action
/// sees the text minus its last word.
///
/// ```swift
/// func submit() {
///   if let value = gate.request(value, fieldIsFocused: isFocused) {
///     act(value)
///   } else {
///     isFocused = false
///   }
/// }
/// // .onChange(of: isFocused) { _, isFocused in
/// //   if let value = gate.focusChanged(isFocused: isFocused) { act(value) }
/// // }
/// ```
struct FieldCommitGate<Value> {

  // MARK: - Public properties

  /// The action's value while it waits for the field to give up focus.
  private(set) var pending: Value?

  // MARK: - Public methods

  /// The value to act on now, or `nil` if the field is focused: then end
  /// editing, and act on what `focusChanged(isFocused:)` returns.
  mutating func request(_ value: Value, fieldIsFocused: Bool) -> Value? {
    guard fieldIsFocused else {
      pending = nil
      return value
    }
    pending = value
    return nil
  }

  /// The waiting value, once the field has given up focus.
  mutating func focusChanged(isFocused: Bool) -> Value? {
    isFocused ? nil : takePending()
  }

  /// The waiting value, for when focus never changes, so the action isn't
  /// lost.
  mutating func takePending() -> Value? {
    defer { pending = nil }
    return pending
  }

}
