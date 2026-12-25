import SwiftUI
import WhisperCore

extension View {

  // MARK: - Public methods

  /// Covers the view with `unlockScreen` while `lock` is locked, and drives
  /// the lock as the app comes and goes.
  ///
  /// On iOS it locks when the app goes to the background (after the
  /// lock's delay), and covers the content whenever the app isn't active,
  /// so the app switcher shows nothing. On macOS the lock itself locks
  /// when the app is hidden, the screen locks or the Mac sleeps, window or
  /// no window (see `SystemLockEvents`). Anything the view presents
  /// itself, such as a sheet, is above the cover: take it away while
  /// locked.
  public func vaultLock<UnlockScreen: View>(
    _ lock: VaultLock,
    @ViewBuilder unlockScreen: @escaping () -> UnlockScreen
  ) -> some View {
    modifier(VaultLockModifier(lock: lock, unlockScreen: unlockScreen))
  }

}

/// A plain cover with a lock, for while the app isn't in front.
public struct LockedCover: View {

  // MARK: - Public properties

  public var body: some View {
    ZStack {
      Rectangle()
        .fill(.background)
      Image(systemName: "lock.fill")
        .interfaceFont(.largeTitle)
        .foregroundStyle(.secondary)
    }
    .ignoresSafeArea()
    .accessibilityLabel("Locked")
  }

  // MARK: - Initializers

  public init() {}

}

private struct VaultLockModifier<UnlockScreen: View>: ViewModifier {

  // MARK: - Public properties

  let lock: VaultLock
  let unlockScreen: () -> UnlockScreen

  // MARK: - Private properties

  @Environment(\.scenePhase) private var scenePhase

  private var showsUnlockScreen: Bool {
    lock.isLocked || lock.needsNewPasscode
  }

  private var showsCover: Bool {
    #if os(iOS)
    lock.isEnabled && scenePhase != .active
    #else
    false
    #endif
  }

  // MARK: - Public methods

  func body(content: Content) -> some View {
    content
      .accessibilityHidden(showsUnlockScreen || showsCover)
      .overlay {
        if showsUnlockScreen {
          unlockScreen()
        } else if showsCover {
          LockedCover()
        }
      }
      .onChange(of: scenePhase) { _, phase in
        switch phase {
        #if os(iOS)
        case .background: lock.appDidLeave()
        #endif
        case .active: lock.appDidReturn()
        default: break
        }
      }
  }

}
