import Foundation
#if canImport(UIKit)
import UIKit
import UniformTypeIdentifiers
#elseif canImport(AppKit)
import AppKit
#endif

/// Copies secrets, such as a recovery phrase, so they don't stay on the
/// clipboard.
@MainActor
public enum SensitiveClipboard {

  // MARK: - Public static properties

  /// How long a copied secret stays on the clipboard.
  public static let lifetime: Duration = .seconds(60)

  // MARK: - Public static methods

  /// Copies a secret for `lifetime`.
  ///
  /// On iOS it stays off Universal Clipboard and expires. On macOS it
  /// stays off Universal Clipboard, is marked so clipboard managers leave
  /// it out of their history, and the clipboard is cleared afterwards or
  /// when the app quits, unless something else was copied since.
  public static func copy(_ string: String) {
    #if canImport(UIKit)
    UIPasteboard.general.setItems(
      [[UTType.utf8PlainText.identifier: string]],
      options: [
        .localOnly: true,
        .expirationDate: Date.now.addingTimeInterval(TimeInterval(lifetime.components.seconds)),
      ]
    )
    #elseif canImport(AppKit)
    let pasteboard = NSPasteboard.general
    pasteboard.prepareForNewContents(with: .currentHostOnly)
    pasteboard.setString(string, forType: .string)
    // The convention clipboard managers follow: nspasteboard.org.
    pasteboard.setString("", forType: concealedType)
    let changeCount = pasteboard.changeCount
    pendingChangeCount = changeCount
    if quitObserver == nil {
      quitObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.willTerminateNotification,
        object: nil,
        queue: .main
      ) { _ in
        MainActor.assumeIsolated { clear() }
      }
    }
    Task {
      try? await Task.sleep(for: lifetime)
      if pendingChangeCount == changeCount { clear() }
    }
    #endif
  }

  // MARK: - Private static properties

  #if canImport(AppKit) && !canImport(UIKit)
  private static let concealedType = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
  /// The clipboard's change count right after the last secret was copied.
  private static var pendingChangeCount: Int?
  private static var quitObserver: (any NSObjectProtocol)?

  // MARK: - Private static methods

  /// Clears the clipboard if the secret is still what's on it.
  private static func clear() {
    guard let changeCount = pendingChangeCount else { return }
    pendingChangeCount = nil
    if NSPasteboard.general.changeCount == changeCount {
      NSPasteboard.general.clearContents()
    }
  }
  #endif

}
