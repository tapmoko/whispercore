import SwiftUI

/// Keeps third-party keyboards away while a secret, such as a recovery
/// phrase, is being typed: a keyboard extension with full access can send
/// what is typed on it anywhere.
///
/// iOS only lets an app refuse custom keyboards as a whole, through its
/// app delegate, so the app has to pass the question on:
///
///     func application(
///       _ application: UIApplication,
///       shouldAllowExtensionPointIdentifier identifier: UIApplication.ExtensionPointIdentifier
///     ) -> Bool {
///       identifier != .keyboard || !SensitiveKeyboard.isRequired
///     }
///
/// Views that take a secret mark themselves with `requiresSystemKeyboard()`.
/// Elsewhere the user's keyboards work as usual.
@MainActor
public enum SensitiveKeyboard {

  // MARK: - Public static properties

  /// Whether a view that takes a secret is on screen.
  public static var isRequired: Bool { count > 0 }

  // MARK: - Private static properties

  private static var count = 0

  // MARK: - Internal static methods

  static func begin() { count += 1 }

  static func end() { count = max(0, count - 1) }

}

extension View {

  /// Has iOS use its own keyboard while this view is on screen, if the
  /// app's delegate asks `SensitiveKeyboard`.
  public func requiresSystemKeyboard() -> some View {
    onAppear { SensitiveKeyboard.begin() }
      .onDisappear { SensitiveKeyboard.end() }
  }

}
