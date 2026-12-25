import SwiftUI
import CoreImage.CIFilterBuiltins
import WhisperCore

/// A key as a QR code of its key code, for another device to scan.
///
/// By default the code is black on a white card. Given a color, it's drawn
/// in that color with nothing behind it, so the page shows through, around
/// a clear margin of four modules (the quiet zone scanners look for). On a
/// dark page a light color makes an inverted code, which scanners read too.
public struct KeyQRCodeView: View {

  // MARK: - Public properties

  public var body: some View {
    if let color {
      if let image = Self.mask(for: code.string(for: key), pixelsPerModule: Self.tintedPixelsPerModule) {
        Image(decorative: image, scale: 1)
          .renderingMode(.template)
          .interpolation(.none)
          .resizable()
          .scaledToFit()
          .foregroundStyle(color)
          .frame(maxWidth: 272)
          .frame(maxWidth: .infinity)
          .privacySensitive()
          .accessibilityLabel("QR code of your encryption key")
      }
    } else if let image = Self.image(for: code.string(for: key)) {
      Image(decorative: image, scale: 1)
        .interpolation(.none)
        .resizable()
        .scaledToFit()
        .frame(maxWidth: 240)
        .padding()
        .background(.white, in: .rect(cornerRadius: 12))
        .frame(maxWidth: .infinity)
        .privacySensitive()
        .accessibilityLabel("QR code of your encryption key")
    }
  }

  // MARK: - Public static properties

  /// The clear margin around a code drawn by `mask(for:)`, in modules: the
  /// quiet zone the QR code standard asks for.
  nonisolated public static let quietZone = 4

  // MARK: - Private static properties

  /// How large the tinted code's pixels are drawn before SwiftUI scales
  /// it. A template image is smoothed when it's scaled whatever its
  /// interpolation, which blurs one-pixel modules; at this size the
  /// smoothing only softens the outermost pixel of each edge.
  nonisolated private static let tintedPixelsPerModule: CGFloat = 16

  // MARK: - Private properties

  private let key: RootKey
  private let code: KeyCode
  private let color: Color?

  // MARK: - Initializers

  /// - Parameters:
  ///   - code: The app's key code, which sets the scheme the QR code
  ///     starts with.
  ///   - color: What to draw the modules in, on a clear background, or nil
  ///     for black on a white card. Pick one that stands out from the page
  ///     in light and dark mode.
  public init(key: RootKey, code: KeyCode, color: Color? = nil) {
    self.key = key
    self.code = code
    self.color = color
  }

  // MARK: - Public methods

  /// A QR code of `string` with medium error correction, one pixel per module.
  nonisolated public static func image(for string: String) -> CGImage? {
    guard let outputImage = qrCode(for: string) else { return nil }
    return CIContext().createCGImage(outputImage, from: outputImage.extent)
  }

  /// A QR code of `string` as a mask, `pixelsPerModule` pixels a module
  /// side: the dark modules opaque white and everything else clear, with
  /// a clear margin of `quietZone` modules all round. A template image to
  /// tint.
  nonisolated public static func mask(for string: String, pixelsPerModule: CGFloat = 1) -> CGImage? {
    guard let outputImage = qrCode(for: string) else { return nil }
    // The generator draws black modules on white with one module of white
    // around them. Turning it inside out leaves the modules white, and
    // `maskToAlpha` makes white opaque and black clear.
    let inverted = CIFilter.colorInvert()
    inverted.inputImage = outputImage
    let alpha = CIFilter.maskToAlpha()
    alpha.inputImage = inverted.outputImage
    guard let modules = alpha.outputImage else { return nil }
    let margin = CGFloat(quietZone - 1)
    let extent = outputImage.extent.insetBy(dx: -margin, dy: -margin)
    let padded = modules
      .composited(over: CIImage(color: .clear).cropped(to: extent))
      .samplingNearest()
      .transformed(by: CGAffineTransform(scaleX: pixelsPerModule, y: pixelsPerModule))
    let scaledExtent = extent.applying(CGAffineTransform(scaleX: pixelsPerModule, y: pixelsPerModule))
    return CIContext().createCGImage(padded, from: scaledExtent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
  }

  // MARK: - Private methods

  nonisolated private static func qrCode(for string: String) -> CIImage? {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(string.utf8)
    filter.correctionLevel = "M"
    return filter.outputImage
  }

}
