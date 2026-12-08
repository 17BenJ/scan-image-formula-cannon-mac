import Foundation
import CoreGraphics

/// Page à exporter (valeurs simples, transmissibles à une tâche d'arrière-plan).
struct ExportPageInput: Sendable {
    let url: URL
    /// Rotation en quarts de tour horaires.
    let rotation: Int
    let dpi: Int
}

struct ExportRequest: Sendable {
    var pages: [ExportPageInput]
    /// Titre du document = nom du PDF sans extension.
    var title: String
    /// Nom des JPG, avant le numéro de page éventuel.
    var jpgBaseName: String
    var pdf: PDFSettings
    var jpg: JPGSettings
    var keywords: [String] = []
}

struct ExportResult: Sendable {
    var pdfURLs: [URL] = []
    var jpgURLs: [URL] = []
    var ocrText: String = ""
    var pageCount: Int = 0
}

enum ExportError: LocalizedError {
    case noPages
    case nothingEnabled
    case emptyTitle
    case cannotCreateFolder(String)
    case fileExists(String)
    case cannotReadPage(Int)
    case cannotWrite(String)

    var errorDescription: String? {
        switch self {
        case .noPages:
            return "Le document ne contient aucune page."
        case .nothingEnabled:
            return "Les sorties PDF et JPG sont toutes deux désactivées. Activez au moins l'une d'elles dans les réglages."
        case .emptyTitle:
            return "Le nom du document ne peut pas être vide."
        case .cannotCreateFolder(let path):
            return "Impossible de créer le dossier de destination « \(path) »."
        case .fileExists(let name):
            return "Un fichier nommé « \(name) » existe déjà dans le dossier de destination. Rien n'a été écrasé : choisissez un autre nom, ou activez la numérotation automatique dans les réglages."
        case .cannotReadPage(let page):
            return "Impossible de relire l'image de la page \(page)."
        case .cannotWrite(let name):
            return "Impossible d'écrire le fichier « \(name) ». Vérifiez l'espace disque et les droits du dossier."
        }
    }
}

/// Double sortie PDF + JPG : à partir d'une seule numérisation, produit simultanément
/// le PDF (multipage ou une page par fichier) et une image JPG par page, avec des noms synchronisés.
enum ExportService {

    /// Chemins des fichiers qui seront créés pour cette demande, dans l'ordre des pages.
    ///
    /// Les pages numérotées continuent après les fichiers de même nom déjà présents dans le dossier :
    /// le résultat dépend donc du contenu du dossier au moment de l'appel.
    static func plannedFiles(for request: ExportRequest) -> (pdf: [URL], jpg: [URL]) {
        var pdfURLs: [URL] = []
        var jpgURLs: [URL] = []
        let pageCount = max(1, request.pages.count)
        let numbering = request.jpg.pageNumbering

        if request.pdf.enabled {
            let folder = request.pdf.folderURL
            if request.pdf.multipage {
                pdfURLs.append(folder.appendingPathComponent(FileNaming.pdfFileName(title: request.title)))
            } else {
                pdfURLs = FileNaming.pageFileNames(base: request.title, count: pageCount, numbering: numbering,
                                                   fileExtension: "pdf", existingIn: folder)
                    .map { folder.appendingPathComponent($0) }
            }
        }
        if request.jpg.enabled {
            let folder = jpgFolder(for: request)
            jpgURLs = FileNaming.pageFileNames(base: request.jpgBaseName, count: pageCount, numbering: numbering,
                                               fileExtension: "jpg", existingIn: folder)
                .map { folder.appendingPathComponent($0) }
        }
        return (pdfURLs, jpgURLs)
    }

    static func jpgFolder(for request: ExportRequest) -> URL {
        request.jpg.subfolderPerDocument
            ? request.jpg.folderURL.appendingPathComponent(FileNaming.sanitize(request.jpgBaseName), isDirectory: true)
            : request.jpg.folderURL
    }

    /// Exécute l'export. À appeler hors du fil principal ; `progress` reçoit une fraction de 0 à 1 et un libellé.
    static func export(_ request: ExportRequest, progress: @escaping @Sendable (Double, String) -> Void) throws -> ExportResult {
        guard !request.pages.isEmpty else { throw ExportError.noPages }
        guard request.pdf.enabled || request.jpg.enabled else { throw ExportError.nothingEnabled }
        guard !FileNaming.sanitize(request.title).isEmpty else { throw ExportError.emptyTitle }
        if request.jpg.enabled, FileNaming.sanitize(request.jpgBaseName).isEmpty { throw ExportError.emptyTitle }

        let fileManager = FileManager.default
        let planned = plannedFiles(for: request)

        // Création des dossiers de destination.
        var folders: [URL] = []
        if request.pdf.enabled { folders.append(request.pdf.folderURL) }
        if request.jpg.enabled { folders.append(jpgFolder(for: request)) }
        for folder in folders {
            do {
                try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                throw ExportError.cannotCreateFolder(folder.path)
            }
        }

        // Aucun fichier existant n'est écrasé.
        for url in planned.pdf + planned.jpg where fileManager.fileExists(atPath: url.path) {
            throw ExportError.fileExists(url.lastPathComponent)
        }

        var result = ExportResult()
        var written: [URL] = []
        var ocrTexts: [String] = []
        var multipageWriter: PDFWriter?
        let total = Double(request.pages.count)
        let languages = request.pdf.ocrLanguage.visionLanguages

        do {
            if request.pdf.enabled, request.pdf.multipage, let url = planned.pdf.first {
                multipageWriter = try PDFWriter(url: url, title: request.title, keywords: request.keywords)
                written.append(url)
            }

            for (index, page) in request.pages.enumerated() {
                let pageNumber = index + 1
                progress(Double(index) / total, "Traitement de la page \(pageNumber) sur \(request.pages.count)…")

                try autoreleasepool {
                    guard let loaded = ImageProcessing.loadImage(at: page.url),
                          let upright = ImageProcessing.rotated(loaded, quarterTurns: page.rotation) else {
                        throw ExportError.cannotReadPage(pageNumber)
                    }
                    let sourceDPI = page.dpi > 0 ? page.dpi : 300

                    // OCR sur l'image en pleine résolution, une seule fois pour le PDF et l'index de recherche.
                    var ocr: OCRResult?
                    if request.pdf.ocrEnabled {
                        ocr = try? OCRService.recognize(upright, languages: languages)
                        ocrTexts.append(ocr?.text ?? "")
                    }

                    // Sortie JPG.
                    if request.jpg.enabled {
                        var image = upright
                        var dpi = sourceDPI
                        if request.jpg.dpi > 0, request.jpg.dpi < sourceDPI,
                           let smaller = ImageProcessing.resampled(image, scale: Double(request.jpg.dpi) / Double(sourceDPI)) {
                            image = smaller
                            dpi = request.jpg.dpi
                        }
                        if request.jpg.grayscale, let gray = ImageProcessing.grayscale(image) {
                            image = gray
                        }
                        let url = planned.jpg[index]
                        guard let data = ImageProcessing.jpegData(image, quality: request.jpg.quality, dpi: dpi,
                                                                  progressive: request.jpg.progressive) else {
                            throw ExportError.cannotWrite(url.lastPathComponent)
                        }
                        do {
                            try data.write(to: url, options: .atomic)
                        } catch {
                            throw ExportError.cannotWrite(url.lastPathComponent)
                        }
                        written.append(url)
                        result.jpgURLs.append(url)
                    }

                    // Sortie PDF.
                    if request.pdf.enabled {
                        var image = upright
                        var dpi = sourceDPI
                        if request.pdf.maxDPI > 0, request.pdf.maxDPI < sourceDPI,
                           let smaller = ImageProcessing.resampled(image, scale: Double(request.pdf.maxDPI) / Double(sourceDPI)) {
                            image = smaller
                            dpi = request.pdf.maxDPI
                        }
                        if let writer = multipageWriter {
                            try writer.addPage(image: image, dpi: dpi, ocr: ocr,
                                               compression: request.pdf.compression, quality: request.pdf.quality)
                        } else {
                            let url = planned.pdf[index]
                            let writer = try PDFWriter(url: url, title: "\(request.title) – page \(pageNumber)", keywords: request.keywords)
                            written.append(url)
                            try writer.addPage(image: image, dpi: dpi, ocr: ocr,
                                               compression: request.pdf.compression, quality: request.pdf.quality)
                            writer.close()
                            result.pdfURLs.append(url)
                        }
                    }
                }
            }

            if let writer = multipageWriter {
                progress(0.98, "Finalisation du PDF…")
                writer.close()
                result.pdfURLs.append(writer.url)
            }
        } catch {
            // En cas d'échec, on ne laisse aucun fichier partiel derrière soi.
            multipageWriter?.close()
            for url in written {
                try? fileManager.removeItem(at: url)
            }
            throw error
        }

        result.ocrText = ocrTexts.joined(separator: "\n\n")
        result.pageCount = request.pages.count
        progress(1, "Terminé")
        return result
    }
}
