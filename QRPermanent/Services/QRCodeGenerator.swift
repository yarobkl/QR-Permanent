import CoreImage
import CoreImage.CIFilterBuiltins
import UIKit

enum QRCodeGeneratorError: Error {
    case invalidPayload
    case generationFailed
}

struct QRCodeGenerator {
    // Reuse the renderer across keystrokes instead of creating a Core Image context per preview.
    private static let context = CIContext()

    func makeImage(
        payload: String,
        foregroundColor: UIColor = .black,
        backgroundColor: UIColor = .white,
        symbolName: String? = nil,
        size: CGFloat = 1200
    ) throws -> UIImage {
        guard let data = payload.data(using: .utf8), !data.isEmpty else {
            throw QRCodeGeneratorError.invalidPayload
        }

        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"

        guard let output = filter.outputImage else {
            throw QRCodeGeneratorError.generationFailed
        }

        let extent = output.extent
        let pixels = floor(size)
        // Each module spans a whole number of pixels with at least four
        // light modules around the code, including in the stored PNG.
        let moduleScale = floor(pixels / (max(extent.width, extent.height) + 8))
        guard moduleScale >= 1 else { throw QRCodeGeneratorError.generationFailed }
        let offsetX = floor((pixels - extent.width * moduleScale) / 2)
        let offsetY = floor((pixels - extent.height * moduleScale) / 2)
        let colorFilter = CIFilter.falseColor()
        colorFilter.inputImage = output
        colorFilter.color0 = CIColor(color: foregroundColor)
        colorFilter.color1 = CIColor(color: backgroundColor)

        guard let coloredOutput = colorFilter.outputImage,
              let matrix = Self.context.createCGImage(coloredOutput, from: extent) else {
            throw QRCodeGeneratorError.generationFailed
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = backgroundColor.cgColor.alpha == 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: pixels, height: pixels), format: format).image { rendered in
            rendered.cgContext.setFillColor(backgroundColor.cgColor)
            rendered.cgContext.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
            rendered.cgContext.interpolationQuality = .none
            UIImage(cgImage: matrix).draw(in: CGRect(x: offsetX, y: offsetY,
                                                      width: extent.width * moduleScale,
                                                      height: extent.height * moduleScale))
        }
        guard let symbolName else { return image }
        return drawSymbol(symbolName, over: image, backgroundColor: backgroundColor)
    }

    private func drawSymbol(_ symbolName: String, over image: UIImage, backgroundColor: UIColor) -> UIImage {
        let renderer = UIGraphicsImageRenderer(size: image.size)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
            let plateSize = image.size.width * 0.16
            let plateRect = CGRect(x: (image.size.width - plateSize) / 2, y: (image.size.height - plateSize) / 2, width: plateSize, height: plateSize)
            backgroundColor.setFill()
            UIBezierPath(roundedRect: plateRect, cornerRadius: plateSize * 0.24).fill()
            let configuration = UIImage.SymbolConfiguration(pointSize: plateSize * 0.55, weight: .semibold)
            let symbol = UIImage(systemName: symbolName, withConfiguration: configuration)?.withTintColor(.black, renderingMode: .alwaysOriginal)
            let symbolSize = symbol?.size ?? .zero
            symbol?.draw(at: CGPoint(x: plateRect.midX - symbolSize.width / 2, y: plateRect.midY - symbolSize.height / 2))
        }
    }
}
