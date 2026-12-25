import SwiftUI

/// Over the camera while it scans: what to point it at, and where to find
/// the QR code.
struct ScanInstructions: View {

  // MARK: - Public properties

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Label("Point the camera at the QR code.", systemImage: "qrcode.viewfinder")
        .interfaceFont(.headline)
      if let instructions {
        Text(instructions)
          .interfaceFont(.subheadline)
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
    .frame(maxWidth: 460, alignment: .leading)
    .padding(16)
    .background(.regularMaterial, in: .rect(cornerRadius: 20, style: .continuous))
  }

  // MARK: - Internal properties

  let instructions: LocalizedStringKey?

}
