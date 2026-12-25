import SwiftUI

/// How `NewKeyView`, `EnterKeyView` and
/// `PasscodeSetupView` sit in a page of an app's setup assistant on the
/// Mac. Set it with `setupAssistantPage(back:cancel:callout:tint:)`.
public struct SetupAssistantPage: Sendable {

  // MARK: - Public properties

  /// Goes back to the page before, from a Back button beside the one that
  /// goes on. With none, there's no Back button.
  public var back: (@MainActor () -> Void)?

  /// Leaves without going on, from a Cancel button beside the one that
  /// goes on, or Escape. For a page shown in a sheet. With none, there's
  /// no Cancel button.
  public var cancel: (@MainActor () -> Void)?

  /// Behind a warning, such as what losing the recovery phrase means.
  /// With none, a faint yellow.
  public var callout: Color?

  /// The color of the button that goes on. With none, the button takes
  /// the tint around it.
  public var tint: Color?

  // MARK: - Initializers

  public init(
    back: (@MainActor () -> Void)? = nil,
    cancel: (@MainActor () -> Void)? = nil,
    callout: Color? = nil,
    tint: Color? = nil
  ) {
    self.back = back
    self.cancel = cancel
    self.callout = callout
    self.tint = tint
  }

}

extension EnvironmentValues {

  /// The setup assistant page these views are in, or nil when they stand
  /// alone, in a sheet or a form.
  @Entry public var setupAssistantPage: SetupAssistantPage?

}

extension View {

  // MARK: - Public methods

  /// On the Mac, lays out `NewKeyView`, `EnterKeyView`
  /// or `PasscodeSetupView` as a page of a setup assistant: what it shows in a
  /// column that scrolls, and its buttons along the bottom on the right,
  /// Back first. Put the page's own title above it. Does nothing on iOS,
  /// where the views stay grouped forms in a navigation stack.
  ///
  /// Put it on the view itself, not around sheets it presents, which are
  /// laid out as sheets.
  ///
  /// - Parameters:
  ///   - back: Goes back to the page before. With none, there's no Back
  ///     button.
  ///   - cancel: Leaves without going on, from a Cancel button or Escape,
  ///     as in a sheet. With none, there's no Cancel button.
  ///   - callout: Behind a warning. With none, a faint yellow.
  ///   - tint: The color of the button that goes on, and only that one, so
  ///     the other buttons stay the system's.
  public func setupAssistantPage(
    back: (@MainActor () -> Void)? = nil,
    cancel: (@MainActor () -> Void)? = nil,
    callout: Color? = nil,
    tint: Color? = nil
  ) -> some View {
    environment(\.setupAssistantPage, SetupAssistantPage(back: back, cancel: cancel, callout: callout, tint: tint))
  }

}

#if os(macOS)
/// A page of a setup assistant on the Mac: what it shows in a column that
/// scrolls, and the buttons along the bottom on the right. The key and
/// passcode views use it in a `setupAssistantPage(back:cancel:callout:tint:)`, and an
/// app can lay out its own pages with it, to match.
public struct SetupAssistantLayout<Content: View, Buttons: View>: View {

  // MARK: - Public static properties

  /// How wide the column is, at most.
  public static var columnWidth: CGFloat { 480 }

  // MARK: - Public properties

  public var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 18) {
          content
        }
        .frame(maxWidth: Self.columnWidth, alignment: .leading)
        .padding(.horizontal, 32)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
      }
      .scrollBounceBehavior(.basedOnSize)

      HStack(spacing: 8) {
        buttons
      }
      .controlSize(.regular)
      .padding(.horizontal, 20)
      .padding(.top, 12)
      .padding(.bottom, 20)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  // MARK: - Private properties

  private let content: Content
  private let buttons: Buttons

  // MARK: - Initializers

  /// - Parameters:
  ///   - content: What the page shows, in a column.
  ///   - buttons: The buttons along the bottom, trailing ones last. Start
  ///     with a `Spacer` to push them to the right.
  public init(@ViewBuilder content: () -> Content, @ViewBuilder buttons: () -> Buttons) {
    self.content = content()
    self.buttons = buttons()
  }

}

extension View {

  // MARK: - Internal methods

  /// Makes a button the one that goes on, which Return presses: prominent,
  /// in the setup assistant page's tint when there is one.
  func defaultActionButton() -> some View {
    modifier(DefaultActionButton())
  }

}

/// What `defaultActionButton()` does.
private struct DefaultActionButton: ViewModifier {

  // MARK: - Internal methods

  func body(content: Content) -> some View {
    let button = content
      .keyboardShortcut(.defaultAction)
      .buttonStyle(.borderedProminent)
      .buttonPointer(hoverEffect: false)
    // Without a tint of its own, the button keeps the one around it.
    if let tint = page?.tint {
      button.tint(tint)
    } else {
      button
    }
  }

  // MARK: - Private properties

  @Environment(\.setupAssistantPage) private var page

}

/// The page's Cancel button, which Escape presses, or nothing when the page
/// isn't in a sheet.
struct AssistantCancelButton: View {

  // MARK: - Public properties

  var body: some View {
    if let cancel = page?.cancel {
      Button("Cancel", action: cancel)
        .keyboardShortcut(.cancelAction)
    }
  }

  // MARK: - Private properties

  @Environment(\.setupAssistantPage) private var page

}

/// The setup assistant's Back button, or nothing when the page has no page
/// before it.
struct AssistantBackButton: View {

  // MARK: - Public properties

  var body: some View {
    if let back = page?.back {
      Button("Back", action: back)
    }
  }

  // MARK: - Private properties

  @Environment(\.setupAssistantPage) private var page

}
#endif

/// A warning on a pale sticky-note color, with a sign beside it.
struct AssistantCallout: View {

  // MARK: - Public properties

  var body: some View {
    Label {
      Text(text)
        .fixedSize(horizontal: false, vertical: true)
    } icon: {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(.orange)
    }
    .interfaceFont(.callout)
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background {
      RoundedRectangle(cornerRadius: 10, style: .continuous)
        .fill(page?.callout ?? Color.yellow.opacity(0.18))
    }
  }

  // MARK: - Private properties

  private let text: LocalizedStringKey

  @Environment(\.setupAssistantPage) private var page

  // MARK: - Initializers

  init(_ text: LocalizedStringKey) {
    self.text = text
  }

}
