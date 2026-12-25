import SwiftUI

/// How `NewKeyView`, `EnterKeyView` and `PasscodeSetupView` look on iOS
/// as pages of an app's setup flow: the app's own header at the top of the
/// form, and the button that goes on as a full-width capsule in the app's
/// color, like the app's other setup buttons. Set it with
/// `setupForm(buttonTint:header:)`.
public struct SetupForm: Sendable {

  // MARK: - Public properties

  /// The fill of the button that goes on, under white text.
  public var buttonTint: Color

  /// Shown above everything else in the form, on the page's background.
  /// `EnterKeyView`, a run of sections in the app's form, leaves it out:
  /// the app puts its header in its own form.
  public var header: (@MainActor @Sendable () -> AnyView)?

  // MARK: - Initializers

  public init(buttonTint: Color, header: (@MainActor @Sendable () -> AnyView)? = nil) {
    self.buttonTint = buttonTint
    self.header = header
  }

}

extension EnvironmentValues {

  /// The setup flow these views are a page of on iOS, or nil when they
  /// stand alone, in a sheet or in Settings.
  @Entry public var setupForm: SetupForm?

}

extension View {

  // MARK: - Public methods

  /// On iOS, makes `NewKeyView`, `EnterKeyView` or `PasscodeSetupView` a
  /// page of the app's setup flow: `header` at the top of the form, and
  /// the button that goes on a full-width capsule filled with
  /// `buttonTint`. Does nothing on the Mac, where
  /// `setupAssistantPage(back:cancel:callout:tint:)` lays out the pages.
  public func setupForm<Header: View>(
    buttonTint: Color,
    @ViewBuilder header: @escaping @MainActor @Sendable () -> Header
  ) -> some View {
    environment(\.setupForm, SetupForm(buttonTint: buttonTint, header: { AnyView(header()) }))
  }

  /// `setupForm(buttonTint:header:)` with no header.
  public func setupForm(buttonTint: Color) -> some View {
    environment(\.setupForm, SetupForm(buttonTint: buttonTint))
  }

}

/// The setup flow's header, as the form's first row, or nothing.
struct SetupFormHeader: View {

  // MARK: - Public properties

  var body: some View {
    #if os(iOS)
    if let header = setupForm?.header {
      Section {
        header()
      }
      .listRowBackground(Color.clear)
      .listRowInsets(EdgeInsets())
    }
    #endif
  }

  // MARK: - Private properties

  @Environment(\.setupForm) private var setupForm

}

/// The button that goes on, in a section of its own: a bold row, or in a
/// setup flow on iOS a full-width capsule in the flow's color, with a
/// spinner while it works.
struct GoOnButton: View {

  // MARK: - Public properties

  var body: some View {
    #if os(iOS)
    if let setupForm {
      Button(action: action) {
        label
          .interfaceFont(.headline)
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 6)
          .overlay(alignment: .trailing) {
            if isWorking {
              ProgressView()
                .tint(.white)
            }
          }
      }
      .buttonStyle(.borderedProminent)
      .buttonBorderShape(.capsule)
      .controlSize(.large)
      .tint(setupForm.buttonTint)
      .buttonPointer(hoverEffect: false)
      .listRowBackground(Color.clear)
      .listRowInsets(EdgeInsets())
    } else {
      row
    }
    #else
    row
    #endif
  }

  // MARK: - Private properties

  private let title: LocalizedStringKey
  private let systemImage: String?
  private let isWorking: Bool
  private let action: () -> Void

  @Environment(\.setupForm) private var setupForm

  @ViewBuilder
  private var label: some View {
    if let systemImage {
      Label(title, systemImage: systemImage)
    } else {
      Text(title)
    }
  }

  private var row: some View {
    Button(action: action) {
      HStack {
        label
        if isWorking {
          Spacer()
          ProgressView()
        }
      }
    }
    .bold()
  }

  // MARK: - Initializers

  init(_ title: LocalizedStringKey, systemImage: String? = nil, isWorking: Bool = false, action: @escaping () -> Void) {
    self.title = title
    self.systemImage = systemImage
    self.isWorking = isWorking
    self.action = action
  }

}
