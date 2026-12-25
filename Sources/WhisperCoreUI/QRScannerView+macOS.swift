#if os(macOS)
import AVFoundation
import SwiftUI

/// Scans a QR code with the Mac's camera and returns its text.
///
/// Asks for camera access the first time, and offers System Settings if
/// it was turned off.
public struct QRScannerView: View {

  // MARK: - Public properties

  public var body: some View {
    NavigationStack {
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Scan QR Code")
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") { dismiss() }
          }
        }
    }
    .frame(minWidth: 480, minHeight: 420)
    .task { await checkAccess() }
  }

  // MARK: - Private properties

  private enum Access {
    case checking
    case granted
    case denied
    case noCamera
  }

  /// Opens System Settings › Privacy & Security › Camera.
  private static let cameraSettingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!

  private let instructions: LocalizedStringKey?
  private let onScan: @MainActor (String) -> Void

  @Environment(\.dismiss) private var dismiss
  @Environment(\.openURL) private var openURL

  @State private var access = Access.checking

  @ViewBuilder
  private var content: some View {
    switch access {
    case .checking:
      ProgressView()
    case .granted:
      CameraPreview(onScan: onScan)
        .overlay(alignment: .bottom) {
          ScanInstructions(instructions: instructions)
            .padding()
        }
    case .denied:
      ContentUnavailableView {
        Label("Camera Access Off", systemImage: "camera")
      } description: {
        Text("Allow camera access in System Settings › Privacy & Security › Camera, or type the recovery phrase instead.")
      } actions: {
        Button("Open System Settings") { openURL(Self.cameraSettingsURL) }
      }
    case .noCamera:
      ContentUnavailableView(
        "No Camera",
        systemImage: "video.slash",
        description: Text("Connect a camera, or type the recovery phrase instead.")
      )
    }
  }

  // MARK: - Initializers

  /// - Parameters:
  ///   - instructions: Over the camera: where to find the QR code, such as
  ///     the screen of another device that shows it.
  ///   - onScan: Called once, with the first QR code's text. The app needs
  ///     `NSCameraUsageDescription` in its Info.plist and the camera
  ///     entitlement (`com.apple.security.device.camera`).
  public init(instructions: LocalizedStringKey? = nil, onScan: @escaping @MainActor (String) -> Void) {
    self.instructions = instructions
    self.onScan = onScan
  }

  // MARK: - Private methods

  private func checkAccess() async {
    guard QRCameraSession.defaultCamera() != nil else {
      access = .noCamera
      return
    }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized:
      access = .granted
    case .notDetermined:
      access = await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
    default:
      access = .denied
    }
  }

}

/// The live camera image, scanning for QR codes while it's shown.
private struct CameraPreview: NSViewRepresentable {

  // MARK: - Public properties

  let onScan: @MainActor (String) -> Void

  // MARK: - Public methods

  static func dismantleNSView(_ view: PreviewView, coordinator: QRCameraSession) {
    coordinator.stop()
  }

  func makeCoordinator() -> QRCameraSession {
    QRCameraSession(onScan: onScan)
  }

  func makeNSView(context: Context) -> PreviewView {
    let view = PreviewView(session: context.coordinator.session)
    context.coordinator.start()
    return view
  }

  func updateNSView(_ view: PreviewView, context: Context) {}

}

/// Hosts the preview layer, filling the view.
private final class PreviewView: NSView {

  // MARK: - Initializers

  init(session: AVCaptureSession) {
    super.init(frame: .zero)
    let previewLayer = AVCaptureVideoPreviewLayer(session: session)
    previewLayer.videoGravity = .resizeAspectFill
    layer = previewLayer
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

}
#endif
