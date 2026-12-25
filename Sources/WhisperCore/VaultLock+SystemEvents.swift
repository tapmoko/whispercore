import Foundation
#if os(macOS)
import AppKit
#endif

/// Where a `VaultLock` hears that the Mac slept, locked its screen, hid the
/// app or switched to another user, so it locks whether or not the app
/// has a window open.
///
/// The lock watches these itself, rather than leaving it to a view: a Mac
/// app keeps running with every window closed, and a view that isn't on
/// screen hears nothing. Elsewhere there is nothing to watch: iOS apps
/// lock as their scene leaves, through `vaultLock(_:unlockScreen:)`.
public struct SystemLockEvents: Sendable {

  // MARK: - Public static properties

  /// The system's own notification centers.
  public static var system: SystemLockEvents {
    #if os(macOS)
    SystemLockEvents(
      app: .default,
      workspace: NSWorkspace.shared.notificationCenter,
      distributed: DistributedNotificationCenter.default()
    )
    #else
    SystemLockEvents(app: .default, workspace: nil, distributed: nil)
    #endif
  }

  // MARK: - Internal static properties

  /// Posted by the system when the screen locks and unlocks.
  static let screenIsLocked = Notification.Name("com.apple.screenIsLocked")
  static let screenIsUnlocked = Notification.Name("com.apple.screenIsUnlocked")

  // MARK: - Internal properties

  /// Where the app's own notifications arrive, such as being hidden.
  nonisolated(unsafe) let app: NotificationCenter
  /// Where sleep, wake and user switching arrive. Nil where there are none.
  nonisolated(unsafe) let workspace: NotificationCenter?
  /// Where screen lock and unlock arrive. Nil where there are none.
  nonisolated(unsafe) let distributed: NotificationCenter?

  // MARK: - Initializers

  /// - Parameters:
  ///   - app: `NotificationCenter.default` in an app. Tests give their own.
  ///   - workspace: `NSWorkspace.shared.notificationCenter` on the Mac.
  ///   - distributed: `DistributedNotificationCenter.default()` on the Mac.
  public init(app: NotificationCenter, workspace: NotificationCenter?, distributed: NotificationCenter?) {
    self.app = app
    self.workspace = workspace
    self.distributed = distributed
  }

}

/// Keeps a `VaultLock` told of the system's events for as long as it lives.
@MainActor
final class SystemLockObserver {

  // MARK: - Private properties

  private var tokens: [(center: NotificationCenter, token: any NSObjectProtocol)] = []

  // MARK: - Initializers

  init(lock: VaultLock, events: SystemLockEvents) {
    #if os(macOS)
    observe(NSApplication.didHideNotification, in: events.app, lock) { $0.appDidLeave() }
    observe(NSApplication.didUnhideNotification, in: events.app, lock) { $0.appDidReturn() }
    if let workspace = events.workspace {
      observe(NSWorkspace.willSleepNotification, in: workspace, lock) { $0.appDidLeave() }
      observe(NSWorkspace.didWakeNotification, in: workspace, lock) { $0.appDidReturn() }
      observe(NSWorkspace.screensDidSleepNotification, in: workspace, lock) { $0.appDidLeave() }
      observe(NSWorkspace.screensDidWakeNotification, in: workspace, lock) { $0.appDidReturn() }
      // Fast user switching: another person is at the Mac.
      observe(NSWorkspace.sessionDidResignActiveNotification, in: workspace, lock) { $0.lock() }
    }
    if let distributed = events.distributed {
      observe(SystemLockEvents.screenIsLocked, in: distributed, lock) { $0.appDidLeave() }
      observe(SystemLockEvents.screenIsUnlocked, in: distributed, lock) { $0.appDidReturn() }
    }
    #endif
  }

  isolated deinit {
    for (center, token) in tokens {
      center.removeObserver(token)
    }
  }

  // MARK: - Private methods

  private func observe(
    _ name: Notification.Name,
    in center: NotificationCenter,
    _ lock: VaultLock,
    action: @escaping @MainActor (VaultLock) -> Void
  ) {
    // No queue: the system posts these on the main thread, and running
    // the action there before returning locks before the Mac sleeps.
    let token = center.addObserver(forName: name, object: nil, queue: nil) { [weak lock] _ in
      guard let lock else { return }
      if Thread.isMainThread {
        MainActor.assumeIsolated { action(lock) }
      } else {
        Task { @MainActor in action(lock) }
      }
    }
    tokens.append((center, token))
  }

}
