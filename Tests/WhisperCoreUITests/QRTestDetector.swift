import CoreGraphics
import Vision

/// Reads QR codes in an image with Vision's barcode detector, which the
/// Mac's scanner uses on its camera frames.
enum QRTestDetector {

  static func payloads(in image: CGImage) throws -> [String] {
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image).perform([request])
    return request.results?.compactMap(\.payloadStringValue) ?? []
  }

}
