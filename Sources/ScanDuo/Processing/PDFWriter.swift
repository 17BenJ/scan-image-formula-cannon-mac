import Foundation
import AppKit
import CoreGraphics
import CoreText

enum PDFWriterError: LocalizedError {
    case cannotCreate(String)
    case cannotEncodePage(Int)

    var errorDescription: String? {
        switch self {
        case .cannotCreate(let path): return "Impossible de créer le fichier PDF « \(path) »."
        case .cannotEncodePage(let page): return "Impossible d'encoder la page \(page) du PDF."
        }
    }
}

/// Écrit un PDF page par page (faible consommation de mémoire), avec une couche de texte
/// invisible issue de l'OCR : le PDF obtenu est consultable (recherche, sélection, copie).
final class PDFWriter {
    private let context: CGContext
    private(set) var pageCount = 0
    private var closed = false
    let url: URL

    init(url: URL, title: String, keywords: [String] = []) throws {
        self.url = url
        var info: [CFString: Any] = [
            kCGPDFContextTitle: title,
            kCGPDFContextCreator: "ScanDuo",
        ]
        if !keywords.isEmpty {
            info[kCGPDFContextKeywords] = keywords.joined(separator: ", ")
        }
        guard let context = CGContext(url as CFURL, mediaBox: nil, info as CFDictionary) else {
            throw PDFWriterError.cannotCreate(url.path)
        }
        self.context = context
    }

    deinit {
        close()
    }

    /// Ajoute une page. `dpi` est la résolution de `image` : elle fixe la taille physique de la page.
    func addPage(image: CGImage, dpi: Int, ocr: OCRResult?, compression: PDFCompression, quality: Double) throws {
        let resolution = Double(dpi > 0 ? dpi : 300)
        let pageWidth = CGFloat(Double(image.width) / resolution * 72)
        let pageHeight = CGFloat(Double(image.height) / resolution * 72)
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)

        // En mode JPEG, l'image est encodée une fois puis intégrée telle quelle au PDF (flux DCT).
        var imageToDraw = image
        if compression == .jpeg {
            guard let data = ImageProcessing.jpegData(image, quality: quality, dpi: dpi),
                  let provider = CGDataProvider(data: data as CFData),
                  let jpegImage = CGImage(jpegDataProviderSource: provider, decode: nil,
                                          shouldInterpolate: true, intent: .defaultIntent) else {
                throw PDFWriterError.cannotEncodePage(pageCount + 1)
            }
            imageToDraw = jpegImage
        }

        let boxData = NSData(bytes: &mediaBox, length: MemoryLayout<CGRect>.size)
        context.beginPDFPage([kCGPDFContextMediaBox as String: boxData] as CFDictionary)
        context.draw(imageToDraw, in: mediaBox)
        if let ocr, !ocr.lines.isEmpty {
            drawInvisibleText(ocr, pageSize: mediaBox.size)
        }
        context.endPDFPage()
        pageCount += 1
    }

    /// Dessine chaque ligne reconnue à son emplacement, en texte invisible.
    private func drawInvisibleText(_ ocr: OCRResult, pageSize: CGSize) {
        context.saveGState()
        context.setTextDrawingMode(.invisible)
        let clear = CGColor(gray: 0, alpha: 0)
        for line in ocr.lines {
            let box = line.boundingBox
            let rect = CGRect(x: box.minX * pageSize.width, y: box.minY * pageSize.height,
                              width: box.width * pageSize.width, height: box.height * pageSize.height)
            guard rect.width > 1, rect.height > 1 else { continue }

            let font = CTFontCreateWithName("Helvetica" as CFString, max(rect.height, 1), nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): clear,
            ]
            let attributed = NSAttributedString(string: line.text, attributes: attributes)
            let ctLine = CTLineCreateWithAttributedString(attributed)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineWidth = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
            let lineHeight = ascent + descent
            guard lineWidth > 0, lineHeight > 0 else { continue }

            // Le texte est étiré pour occuper exactement le cadre de la ligne reconnue.
            let scaleX = rect.width / lineWidth
            let scaleY = rect.height / lineHeight
            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY + descent * scaleY)
            context.scaleBy(x: scaleX, y: scaleY)
            context.textPosition = .zero
            CTLineDraw(ctLine, context)
            context.restoreGState()
        }
        context.restoreGState()
    }

    func close() {
        guard !closed else { return }
        closed = true
        context.closePDF()
    }
}
