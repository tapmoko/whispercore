import SwiftUI

extension View {

  // MARK: - Internal Methods

  /// Marks the view as something to click: the pointing hand over it on the
  /// Mac, and the system's automatic hover effect on iPad unless
  /// `hoverEffect` is false. Use it on buttons with a plain, borderless or
  /// custom style; system-styled buttons get these from the platform.
  func buttonPointer(hoverEffect: Bool = true) -> some View {
    #if os(macOS)
    pointerStyle(.link)
    #else
    self.hoverEffect(.automatic, isEnabled: hoverEffect)
    #endif
  }

}
