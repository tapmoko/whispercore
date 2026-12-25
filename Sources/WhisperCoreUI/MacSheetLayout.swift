#if os(macOS)
import SwiftUI

/// A Mac sheet laid out the native way: a bold title with a short
/// explanation under it, a column of right-aligned labels ending in colons
/// beside the fields, and the buttons along the bottom on the right. Put
/// `MacSheetRow`s in it.
///
/// In a setup assistant page, it fills the page instead, with the buttons
/// along the page's bottom.
struct MacSheetLayout<Rows: View, Buttons: View>: View {

  // MARK: - Public static properties

  /// How wide the sheet is. Its height fits what's in it.
  static var width: CGFloat { 440 }

  // MARK: - Public properties

  var body: some View {
    if assistantPage != nil {
      SetupAssistantLayout {
        heading
        grid
      } buttons: {
        buttons
      }
    } else {
      VStack(alignment: .leading, spacing: 18) {
        heading
        grid

        HStack(spacing: 8) {
          buttons
        }
        .controlSize(.regular)
      }
      .padding(20)
      .frame(width: Self.width, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
    }
  }

  // MARK: - Private properties

  private let title: LocalizedStringKey?
  private let message: LocalizedStringKey?
  private let rows: Rows
  private let buttons: Buttons

  /// In a setup assistant page, the sheet becomes the page.
  @Environment(\.setupAssistantPage) private var assistantPage

  @ViewBuilder
  private var heading: some View {
    if title != nil || message != nil {
      VStack(alignment: .leading, spacing: 6) {
        if let title {
          Text(title)
            .interfaceFont(.headline)
        }
        if let message {
          Text(message)
            .interfaceFont(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  private var grid: some View {
    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 14) {
      rows
    }
  }

  // MARK: - Initializers

  /// - Parameters:
  ///   - title: The bold title at the top, or `nil` when whatever shows the
  ///     sheet already titles it.
  ///   - message: The explanation under the title.
  ///   - rows: `MacSheetRow`s.
  ///   - buttons: The buttons along the bottom, trailing ones last. Start
  ///     with a `Spacer` to push them to the right.
  init(
    title: LocalizedStringKey?,
    message: LocalizedStringKey?,
    @ViewBuilder rows: () -> Rows,
    @ViewBuilder buttons: () -> Buttons
  ) {
    self.title = title
    self.message = message
    self.rows = rows()
    self.buttons = buttons()
  }

}

/// A row of a `MacSheetLayout`: a label such as "Password:" and its field,
/// with a note or an error under it.
struct MacSheetRow<Content: View>: View {

  // MARK: - Public properties

  var body: some View {
    GridRow {
      Text(label)
        .gridColumnAlignment(.trailing)

      VStack(alignment: .leading, spacing: 6) {
        content
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .gridColumnAlignment(.leading)
    }
  }

  // MARK: - Private properties

  private let label: LocalizedStringKey
  private let content: Content

  // MARK: - Initializers

  init(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) {
    self.label = label
    self.content = content()
  }

}

/// Small text under a field in a `MacSheetLayout`: help in secondary text,
/// or an error in orange.
struct MacSheetNote: View {

  // MARK: - Public properties

  var body: some View {
    Group {
      if isError {
        Label {
          text
        } icon: {
          Image(systemName: "exclamationmark.triangle.fill")
        }
        .foregroundStyle(.orange)
      } else {
        text
          .foregroundStyle(.secondary)
      }
    }
    .interfaceFont(.callout)
    .fixedSize(horizontal: false, vertical: true)
  }

  // MARK: - Private properties

  private let text: Text
  private let isError: Bool

  // MARK: - Initializers

  init(_ text: Text) {
    self.text = text
    isError = false
  }

  init(error: String) {
    text = Text(error)
    isError = true
  }

}
#endif
