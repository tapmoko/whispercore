import Foundation
#if os(macOS)
import CoreGraphics
#endif

/// How long since the person last typed, clicked or moved the pointer, in
/// any app.
public enum SystemIdleTime {

  // MARK: - Public Static Properties

  /// Reads the idle time on macOS. `nil` elsewhere, where apps can't tell.
  public static var provider: (@Sendable () -> TimeInterval)? {
    #if os(macOS)
    { current }
    #else
    nil
    #endif
  }

  #if os(macOS)
  /// Seconds since the last keyboard, mouse or trackpad event in this
  /// login session.
  public static var current: TimeInterval {
    // kCGAnyInputEventType: the most recent input of any kind.
    if let anyInput = CGEventType(rawValue: ~0) {
      return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
    let types: [CGEventType] = [.keyDown, .flagsChanged, .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
    return types
      .map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }
      .min() ?? 0
  }
  #endif

}
