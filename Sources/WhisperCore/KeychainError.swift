import Foundation
import Security

/// A failure reported by the system Keychain.
public struct KeychainError: Error, Equatable, Sendable, CustomStringConvertible {

  // MARK: - Public properties

  public let status: OSStatus

  public var description: String {
    let message = SecCopyErrorMessageString(status, nil) as String? ?? "Unknown error"
    return "Keychain error \(status): \(message)"
  }

  // MARK: - Initializers

  public init(status: OSStatus) {
    self.status = status
  }

}
