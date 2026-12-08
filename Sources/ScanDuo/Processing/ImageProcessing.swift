import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Traitements d'image : chargement, vignettes, rotation, luminosité/contraste,
/// détection des pages blanches, rééchantillonnage et encodage JPEG/TIFF.
enum ImageProcessing {

    // MARK: - Chargement

    static func loadImage(at url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCacheImmediately: true]
        return CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary)
    }

    /// Dimensions en pixels et résolution d'un fichier image, sans le décoder entièrement.
    static func imageInfo(at url: URL) -> (width: Int, height: Int, dpi: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let dpi = (properties[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue ?? 0
        guard width > 0, height > 0 else { return nil }
        return (width, height, Int(dpi.rounded()))
    }

    /// Vignette (ou aperçu) d'une image, avec rotation en quarts de tour horaires.
    static func thumbnail(at url: URL, maxPixelSize: Int, quarterTurns: Int) -> NSImage? {
        guard let image = thumbnailImage(at: url, maxPixelSize: maxPixelSize, quarterTurns: quarterTurns) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// Même vignette, sous forme d'image Core Graphics (utilisable depuis une tâche d'arrière-plan).
    static func thumbnailImage(at url: URL, maxPixelSize: Int, quarterTurns: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return rotated(image, quarterTurns: quarterTurns) ?? image
    }

    // MARK: - Contextes

    static func isGrayscale(_ image: CGImage) -> Bool {
        image.colorSpace?.model == .monochrome
    }

    /// Contexte 8 bits, gris ou RVB, aux dimensions indiquées.
    private static func makeContext(width: Int, height: Int, grayscale: Bool) -> CGContext? {
        guard width > 0, height > 0 else { return nil }
        if grayscale {
            return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    // MARK: - Rotation

    /// Tourne l'image de `quarterTurns` quarts de tour dans le sens horaire.
    static func rotated(_ image: CGImage, quarterTurns: Int) -> CGImage? {
        let turns = ((quarterTurns % 4) + 4) % 4
        guard turns != 0 else { return image }
        let width = image.width
        let height = image.height
        let newWidth = turns % 2 == 0 ? width : height
        let newHeight = turns % 2 == 0 ? height : width
        guard let context = makeContext(width: newWidth, height: newHeight, grayscale: isGrayscale(image)) else { return nil }
        context.interpolationQuality = .none
        // Repère Quartz : origine en bas à gauche, angles positifs dans le sens antihoraire.
        switch turns {
        case 1: // 90° horaire
            context.translateBy(x: 0, y: CGFloat(newHeight))
            context.rotate(by: -.pi / 2)
        case 2: // 180°
            context.translateBy(x: CGFloat(newWidth), y: CGFloat(newHeight))
            context.rotate(by: .pi)
        default: // 90° antihoraire
            context.translateBy(x: CGFloat(newWidth), y: 0)
            context.rotate(by: .pi / 2)
        }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    // MARK: - Rééchantillonnage et conversion

    /// Redimensionne l'image selon le facteur indiqué (0,5 = moitié de la résolution).
    static func resampled(_ image: CGImage, scale: Double) -> CGImage? {
        guard scale > 0, abs(scale - 1) > 0.001 else { return image }
        let newWidth = max(1, Int((Double(image.width) * scale).rounded()))
        let newHeight = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = makeContext(width: newWidth, height: newHeight, grayscale: isGrayscale(image)) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        return context.makeImage()
    }

    static func grayscale(_ image: CGImage) -> CGImage? {
        guard !isGrayscale(image) else { return image }
        guard let context = makeContext(width: image.width, height: image.height, grayscale: true) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    // MARK: - Luminosité et contraste

    /// Applique luminosité et contraste (de -100 à +100 chacun) par table de correspondance.
    static func adjusted(_ image: CGImage, brightness: Double, contrast: Double) -> CGImage? {
        guard abs(brightness) > 0.01 || abs(contrast) > 0.01 else { return image }
        let width = image.width
        let height = image.height
        guard let context = makeContext(width: width, height: height, grayscale: isGrayscale(image)),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        let table = adjustmentTable(brightness: brightness, contrast: contrast)
        let count = context.bytesPerRow * height
        let bytes = data.bindMemory(to: UInt8.self, capacity: count)
        table.withUnsafeBufferPointer { lookup in
            for index in 0..<count {
                bytes[index] = lookup[Int(bytes[index])]
            }
        }
        return context.makeImage()
    }

    /// Table de 256 valeurs : contraste autour du gris moyen, puis décalage de luminosité.
    static func adjustmentTable(brightness: Double, contrast: Double) -> [UInt8] {
        let offset = max(-100, min(100, brightness)) / 100 * 0.5
        let clampedContrast = max(-100, min(100, contrast)) / 100
        // -100 → ×0,25 ; 0 → ×1 ; +100 → ×3
        let factor = clampedContrast >= 0 ? 1 + clampedContrast * 2 : 1 + clampedContrast * 0.75
        return (0..<256).map { value in
            let normalized = Double(value) / 255
            let result = (normalized - 0.5) * factor + 0.5 + offset
            return UInt8(max(0, min(255, (result * 255).rounded())))
        }
    }

    // MARK: - Détection des pages blanches

    /// Proportion de pixels « encrés » (nettement plus sombres que le papier), marges exclues.
    static func inkFraction(of image: CGImage) -> Double {
        let longSide = max(image.width, image.height)
        guard longSide > 0 else { return 0 }
        let scale = min(1, 600.0 / Double(longSide))
        let width = max(8, Int(Double(image.width) * scale))
        let height = max(8, Int(Double(image.height) * scale))
        guard let context = makeContext(width: width, height: height, grayscale: true),
              let data = context.data else { return 1 }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let bytesPerRow = context.bytesPerRow
        let bytes = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)

        // On ignore 4 % de marge : ombres de bord, perforations, traces du chargeur.
        let marginX = max(1, width * 4 / 100)
        let marginY = max(1, height * 4 / 100)
        var histogram = [Int](repeating: 0, count: 256)
        var total = 0
        for y in marginY..<(height - marginY) {
            let row = y * bytesPerRow
            for x in marginX..<(width - marginX) {
                histogram[Int(bytes[row + x])] += 1
                total += 1
            }
        }
        guard total > 0 else { return 0 }

        // Niveau du papier : valeur médiane de l'image (le fond domine toujours une page de texte).
        var cumulative = 0
        var paperLevel = 255
        for level in 0..<256 {
            cumulative += histogram[level]
            if cumulative * 2 >= total {
                paperLevel = level
                break
            }
        }
        // Est « encré » tout pixel nettement plus sombre que le papier.
        // La marge de 40 niveaux ignore la transparence du verso et le grain du papier.
        let inkThreshold = max(0, paperLevel - 40)
        var ink = 0
        if inkThreshold > 0 {
            for level in 0..<inkThreshold { ink += histogram[level] }
        }
        return Double(ink) / Double(total)
    }

    /// Seuil de proportion d'encre sous lequel une page est considérée blanche.
    /// Sensibilité 0 → 0,05 % ; 50 → 0,22 % ; 100 → 1 %.
    static func blankThreshold(sensitivity: Double) -> Double {
        let clamped = max(0, min(100, sensitivity))
        return 0.0005 * pow(20, clamped / 100)
    }

    static func isBlank(_ image: CGImage, sensitivity: Double) -> Bool {
        inkFraction(of: image) < blankThreshold(sensitivity: sensitivity)
    }

    // MARK: - Encodage

    /// Encode l'image en JPEG (qualité de 1 à 100) avec la résolution indiquée dans les métadonnées.
    static func jpegData(_ image: CGImage, quality: Double, dpi: Int, progressive: Bool = false) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: max(0.01, min(1, quality / 100)),
        ]
        var jfif: [CFString: Any] = [:]
        if dpi > 0 {
            properties[kCGImagePropertyDPIWidth] = dpi
            properties[kCGImagePropertyDPIHeight] = dpi
            jfif[kCGImagePropertyJFIFXDensity] = dpi
            jfif[kCGImagePropertyJFIFYDensity] = dpi
            jfif[kCGImagePropertyJFIFDensityUnit] = 1
        }
        if progressive {
            jfif[kCGImagePropertyJFIFIsProgressive] = true
        }
        if !jfif.isEmpty {
            properties[kCGImagePropertyJFIFDictionary] = jfif
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Écrit l'image en TIFF compressé sans perte (LZW).
    @discardableResult
    static func writeTIFF(_ image: CGImage, to url: URL, dpi: Int) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil) else { return false }
        var properties: [CFString: Any] = [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFCompression: 5],
        ]
        if dpi > 0 {
            properties[kCGImagePropertyDPIWidth] = dpi
            properties[kCGImagePropertyDPIHeight] = dpi
        }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}
