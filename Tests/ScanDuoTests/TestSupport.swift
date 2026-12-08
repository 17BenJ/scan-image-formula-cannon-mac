import XCTest
import AppKit
import CoreGraphics
@testable import ScanDuo

/// Outils communs aux tests : dossier temporaire et pages d'essai dessinées en mémoire.
/// Ces images ne servent qu'aux tests automatiques ; l'application ne fabrique jamais de page.
enum TestSupport {
    static func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScanDuoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Page blanche avec, éventuellement, un texte noir en gros caractères.
    static func makePageImage(width: Int = 1240, height: Int = 1754, text: String? = nil) -> CGImage {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        if let text {
            let graphics = NSGraphicsContext(cgContext: context, flipped: false)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: CGFloat(width) / 14),
                .foregroundColor: NSColor.black,
            ]
            let lines = text.components(separatedBy: "\n")
            for (index, line) in lines.enumerated() {
                let y = CGFloat(height) * 0.75 - CGFloat(index) * CGFloat(width) / 9
                (line as NSString).draw(at: CGPoint(x: CGFloat(width) * 0.08, y: y), withAttributes: attributes)
            }
            NSGraphicsContext.restoreGraphicsState()
        }
        return context.makeImage()!
    }

    /// Écrit une page d'essai en TIFF et renvoie la description attendue par l'export.
    static func writePage(in directory: URL, name: String, width: Int = 1240, height: Int = 1754,
                          text: String? = nil, rotation: Int = 0, dpi: Int = 150) throws -> ExportPageInput {
        let url = directory.appendingPathComponent(name)
        let image = makePageImage(width: width, height: height, text: text)
        XCTAssertTrue(ImageProcessing.writeTIFF(image, to: url, dpi: dpi))
        return ExportPageInput(url: url, rotation: rotation, dpi: dpi)
    }

    /// Texte sans majuscules ni accents, pour des comparaisons tolérantes.
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
    }

    static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        guard let info = ImageProcessing.imageInfo(at: url) else { return nil }
        return (info.width, info.height)
    }
}
