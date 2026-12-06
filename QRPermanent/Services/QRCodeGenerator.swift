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

        let scale = max(size / output.extent.width, size / output.extent.height)
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let colorFilter = CIFilter.falseColor()
        colorFilter.inputImage = transformed
        colorFilter.color0 = CIColor(color: foregroundColor)
        colorFilter.color1 = CIColor(color: backgroundColor)

        guard let coloredOutput = colorFilter.outputImage,
              let cgImage = Self.context.createCGImage(coloredOutput, from: coloredOutput.extent) else {
            throw QRCodeGeneratorError.generationFailed
        }
        let image = UIImage(cgImage: cgImage)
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
