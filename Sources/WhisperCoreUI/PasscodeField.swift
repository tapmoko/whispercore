import SwiftUI
import WhisperCore

/// A secure field for a PIN or password. A PIN field takes digits only,
/// with a number pad on iOS.
public struct PasscodeField: View {

  // MARK: - Public properties

  public var body: some View {
    SecureField(title, text: $text)
      .autocorrectionDisabled()
      .textContentType(nil)
      #if os(iOS)
      .textInputAutocapitalization(.never)
      .keyboardType(kind == .pin ? .numberPad : .default)
      #endif
      .onChange(of: text) { _, newValue in
        guard kind == .pin else { return }
        let digits = newValue.filter { ("0"..."9").contains($0) }
        if digits != newValue { text = digits }
      }
  }

  // MARK: - Private properties

  private let title: LocalizedStringKey
  private let kind: PasscodeKind

  @Binding private var text: String

  // MARK: - Initializers

  public init(_ title: LocalizedStringKey, kind: PasscodeKind, text: Binding<String>) {
    self.title = title
    self.kind = kind
    _text = text
  }

}

/// Digits entered on round keys, shown as dots, the way a device asks for
/// its passcode. A PIN has six digits or more, so it has an OK key.
struct PINPad: View {

  // MARK: - Public properties

  var body: some View {
    VStack(spacing: 28) {
      HStack(spacing: 14) {
        ForEach(0..<max(minimumLength, text.count), id: \.self) { index in
          Circle()
            .strokeBorder(.primary, lineWidth: 1.5)
            .background(Circle().fill(index < text.count ? AnyShapeStyle(.primary) : AnyShapeStyle(.clear)))
            .frame(width: 13, height: 13)
        }
      }
      .accessibilityElement()
      .accessibilityLabel(Text("\(text.count) digits entered"))

      Grid(horizontalSpacing: 24, verticalSpacing: 16) {
        ForEach([["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]], id: \.self) { row in
          GridRow {
            ForEach(row, id: \.self) { digit in
              digitKey(digit)
            }
          }
        }
        GridRow {
          key {
            text.removeLast()
          } label: {
            Image(systemName: "delete.backward")
              .accessibilityLabel("Delete")
          }
          .disabled(text.isEmpty)
          digitKey("0")
          key(action: onSubmit) {
            Image(systemName: "checkmark")
              .accessibilityLabel("OK")
          }
          .disabled(text.isEmpty)
        }
      }
    }
  }

  // MARK: - Private properties

  @Binding private var text: String

  private let minimumLength: Int
  private let onSubmit: () -> Void

  // MARK: - Initializers

  init(text: Binding<String>, minimumLength: Int, onSubmit: @escaping () -> Void) {
    _text = text
    self.minimumLength = minimumLength
    self.onSubmit = onSubmit
  }

  // MARK: - Private methods

  private func digitKey(_ digit: String) -> some View {
    key {
      text.append(digit)
    } label: {
      Text(digit)
        .interfaceFont(.title, weight: .regular)
        .monospacedDigit()
    }
  }

  private func key(action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
    Button(action: action) {
      label()
        .frame(width: 74, height: 74)
        .background(.fill.secondary, in: .circle)
        .contentShape(.circle)
    }
    .buttonStyle(.plain)
    .buttonPointer()
  }

}
