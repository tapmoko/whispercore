import Foundation
import LocalAuthentication

/// Asks for Face ID, Touch ID or the device passcode before an app shows
/// or changes a key.
public enum DeviceOwnerAuthentication {

  // MARK: - Public methods

  /// - Returns: Whether the user authenticated. Also `true` on a device
  ///   with no passcode, which has no owner to check.
  public static func authenticate(reason: String) async -> Bool {
    let context = LAContext()
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
      return (error as? LAError)?.code == .passcodeNotSet
    }
    do {
      return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    } catch {
      return false
    }
  }

}
