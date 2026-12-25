import SwiftUI

/// The typeface an app gives these views, so a lock screen or passcode
/// sheet matches the rest of the app. Set it with
/// `environment(\.interfaceFont, ...)`; without one, views use the system
/// font.
public struct InterfaceFont: Sendable {

  // MARK: - Public static properties

  /// The system font.
  public static let system = InterfaceFont { style, weight in
    let font = Font.system(style)
    return weight.map { font.weight($0) } ?? font
  }

  // MARK: - Public properties

  /// Makes the font for a text style, optionally at a weight.
  public let font: @Sendable (Font.TextStyle, Font.Weight?) -> Font

  // MARK: - Public methods

  public init(font: @escaping @Sendable (Font.TextStyle, Font.Weight?) -> Font) {
    self.font = font
  }

}

extension EnvironmentValues {

  /// The typeface for text in these views.
  @Entry public var interfaceFont: InterfaceFont = .system

}

extension View {

  // MARK: - Internal methods

  /// The app's typeface in a text style's size, in place of `.interfaceFont(.callout)`
  /// and the like.
  func interfaceFont(_ style: Font.TextStyle, weight: Font.Weight? = nil) -> some View {
    modifier(InterfaceFontModifier(style: style, weight: weight))
  }

}

/// What `interfaceFont(_:weight:)` does.
private struct InterfaceFontModifier: ViewModifier {

  // MARK: - Internal properties

  let style: Font.TextStyle
  let weight: Font.Weight?

  // MARK: - Internal methods

  func body(content: Content) -> some View {
    content.font(interfaceFont.font(style, weight))
  }

  // MARK: - Private properties

  @Environment(\.interfaceFont) private var interfaceFont

}
