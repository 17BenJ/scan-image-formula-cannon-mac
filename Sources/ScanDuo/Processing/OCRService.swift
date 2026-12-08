import Foundation
import CoreGraphics
import Vision

/// Ligne de texte reconnue sur une page.
struct RecognizedLine {
    let text: String
    /// Cadre normalisé (0 à 1), origine en bas à gauche, comme le fournit Vision.
    let boundingBox: CGRect
}

struct OCRResult {
    var lines: [RecognizedLine] = []

    var text: String {
        lines.map(\.text).joined(separator: "\n")
    }
}

/// Reconnaissance de texte avec le framework Vision d'Apple (traitement local, hors ligne).
enum OCRService {
    /// Reconnaît le texte d'une image. `languages` contient des codes Vision (« fr-FR », « en-US »…).
    static func recognize(_ image: CGImage, languages: [String]) throws -> OCRResult {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true

        // On ne demande que les langues réellement prises en charge par cette version de macOS.
        let supported = (try? request.supportedRecognitionLanguages()) ?? []
        let usable = languages.filter { supported.contains($0) }
        if !usable.isEmpty {
            request.recognitionLanguages = usable
        }

        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        try handler.perform([request])

        var result = OCRResult()
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            result.lines.append(RecognizedLine(text: text, boundingBox: observation.boundingBox))
        }
        return result
    }
}
