import Foundation
import LocalAuthentication

/// The kind of biometric unlock a device offers, if any.
public enum Biometry: Equatable, Sendable {

  /// None, or none enrolled, or locked after too many failed attempts.
  case none
  case touchID
  case faceID
  case opticID

  // MARK: - Public methods

  /// What this device offers right now.
  public static func current() -> Biometry {
    let context = LAContext()
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
      return .none
    }
    switch context.biometryType {
    case .touchID: return .touchID
    case .faceID: return .faceID
    case .opticID: return .opticID
    default: return .none
    }
  }

  /// What this device's hardware offers, even when it can't be used right
  /// now, such as while a MacBook's lid is closed or before a fingerprint
  /// or face is added. A Mac always counts as Touch ID, because any Mac can
  /// use a keyboard with Touch ID.
  public static func supported() -> Biometry {
    let context = LAContext()
    var error: NSError?
    // Sets biometryType whatever it returns.
    _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    switch context.biometryType {
    case .touchID: return .touchID
    case .faceID: return .faceID
    case .opticID: return .opticID
    default:
      #if os(macOS)
      return .touchID
      #else
      return .none
      #endif
    }
  }

}
