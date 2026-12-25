#if os(iOS)
import SwiftUI
import Vision
import VisionKit

/// Scans a QR code with the camera and returns its text.
public struct QRScannerView: View {

  // MARK: - Public properties

  public var body: some View {
    NavigationStack {
      Group {
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
          Scanner(onScan: onScan)
            .ignoresSafeArea()
            .overlay(alignment: .bottom) {
              ScanInstructions(instructions: instructions)
                .padding()
            }
        } else {
          ContentUnavailableView(
            "Scanning Unavailable",
            systemImage: "camera",
            description: Text("Allow camera access in Settings, or type the recovery phrase instead.")
          )
        }
      }
      .navigationTitle("Scan QR Code")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel", systemImage: "xmark") { dismiss() }
        }
      }
    }
  }

  // MARK: - Private properties

  private let instructions: LocalizedStringKey?
  private let onScan: @MainActor (String) -> Void

  @Environment(\.dismiss) private var dismiss

  // MARK: - Initializers

  /// - Parameters:
  ///   - instructions: Over the camera: where to find the QR code, such as
  ///     the screen of another device that shows it.
  ///   - onScan: Called once, with the first QR code's text. The app needs
  ///     `NSCameraUsageDescription` in its Info.plist.
  public init(instructions: LocalizedStringKey? = nil, onScan: @escaping @MainActor (String) -> Void) {
    self.instructions = instructions
    self.onScan = onScan
  }

}

private struct Scanner: UIViewControllerRepresentable {

  @MainActor
  final class Coordinator: NSObject, DataScannerViewControllerDelegate {

    // MARK: - Public properties

    var onScan: @MainActor (String) -> Void
    var hasScanned = false

    // MARK: - Initializers

    init(onScan: @escaping @MainActor (String) -> Void) {
      self.onScan = onScan
    }

    // MARK: - Public methods

    func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
      guard !hasScanned else { return }
      for item in addedItems {
        if case .barcode(let barcode) = item, let payload = barcode.payloadStringValue {
          hasScanned = true
          dataScanner.stopScanning()
          onScan(payload)
          return
        }
      }
    }

  }

  // MARK: - Public properties

  let onScan: @MainActor (String) -> Void

  // MARK: - Public methods

  func makeCoordinator() -> Coordinator {
    Coordinator(onScan: onScan)
  }

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])],
      qualityLevel: .balanced,
      isHighlightingEnabled: true
    )
    scanner.delegate = context.coordinator
    try? scanner.startScanning()
    return scanner
  }

  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
    context.coordinator.onScan = onScan
    if !scanner.isScanning, !context.coordinator.hasScanned {
      try? scanner.startScanning()
    }
  }

}
#endif
