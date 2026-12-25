#if os(macOS)
@preconcurrency import AVFoundation
import Vision

/// Runs the Mac's camera and reports the first QR code it sees, found with
/// Vision in the video frames.
///
/// The session is configured, started and stopped on its own queue, and
/// frames are read on another, so `stopRunning()` never waits on the
/// queue it's called from.
final class QRCameraSession: NSObject, @unchecked Sendable {

  // MARK: - Public properties

  /// What the preview layer shows.
  let session = AVCaptureSession()

  // MARK: - Private properties

  private let sessionQueue = DispatchQueue(label: "WhisperCoreUI.QRCameraSession.session")
  private let videoQueue = DispatchQueue(label: "WhisperCoreUI.QRCameraSession.video")
  private let onScan: @MainActor @Sendable (String) -> Void

  /// Only touched on `sessionQueue`.
  private var isConfigured = false

  /// Only touched on `videoQueue`.
  private var hasScanned = false

  // MARK: - Initializers

  /// - Parameter onScan: Called once, on the main actor, with the first QR
  ///   code's text.
  init(onScan: @escaping @MainActor @Sendable (String) -> Void) {
    self.onScan = onScan
  }

  // MARK: - Public methods

  /// The system's preferred camera, or any built-in, external or
  /// Continuity Camera if there's no preference. `nil` if there's none.
  static func defaultCamera() -> AVCaptureDevice? {
    if let camera = AVCaptureDevice.default(for: .video) {
      return camera
    }
    return AVCaptureDevice.DiscoverySession(
      deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
      mediaType: .video,
      position: .unspecified
    ).devices.first
  }

  func start() {
    sessionQueue.async { [self] in
      configureIfNeeded()
      if !session.isRunning {
        session.startRunning()
      }
    }
  }

  func stop() {
    sessionQueue.async { [self] in
      if session.isRunning {
        session.stopRunning()
      }
    }
  }

  // MARK: - Private methods

  private func configureIfNeeded() {
    guard !isConfigured else { return }
    isConfigured = true

    session.beginConfiguration()
    defer { session.commitConfiguration() }

    if session.canSetSessionPreset(.hd1280x720) {
      session.sessionPreset = .hd1280x720
    }
    guard
      let camera = Self.defaultCamera(),
      let input = try? AVCaptureDeviceInput(device: camera),
      session.canAddInput(input)
    else { return }
    session.addInput(input)

    let output = AVCaptureVideoDataOutput()
    output.alwaysDiscardsLateVideoFrames = true
    output.setSampleBufferDelegate(self, queue: videoQueue)
    if session.canAddOutput(output) {
      session.addOutput(output)
    }
  }

}

extension QRCameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {

  // MARK: - Public methods

  func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
    guard !hasScanned, let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try? VNImageRequestHandler(cvPixelBuffer: pixelBuffer).perform([request])
    guard let payload = request.results?.lazy.compactMap(\.payloadStringValue).first else { return }

    hasScanned = true
    stop()
    let onScan = onScan
    Task { @MainActor in
      onScan(payload)
    }
  }

}
#endif
