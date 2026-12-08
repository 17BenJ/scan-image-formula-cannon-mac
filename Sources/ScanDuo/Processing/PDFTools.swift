import Foundation
import PDFKit

enum PDFToolsError: LocalizedError {
    case nothingToMerge
    case unreadable(String)
    case destinationExists(String)
    case cannotCreateFolder(String)
    case writeFailed(String)
    case invalidRanges

    var errorDescription: String? {
        switch self {
        case .nothingToMerge:
            return "Aucune page à assembler : sélectionnez au moins un PDF lisible."
        case .unreadable(let name):
            return "Le fichier « \(name) » est introuvable ou n'est pas un PDF lisible."
        case .destinationExists(let name):
            return "Un fichier nommé « \(name) » existe déjà. Choisissez un autre nom pour ne rien écraser."
        case .cannotCreateFolder(let path):
            return "Impossible de créer le dossier de destination « \(path) »."
        case .writeFailed(let name):
            return "Impossible d'écrire le fichier « \(name) ». Vérifiez l'espace disque et les droits du dossier."
        case .invalidRanges:
            return "Les plages de pages indiquées ne sont pas valides."
        }
    }
}

/// Outils PDF de la bibliothèque : fusion, séparation et extraction de texte (PDFKit).
enum PDFTools {

    /// Nombre de pages d'un PDF (0 s'il est illisible).
    static func pageCount(of url: URL) -> Int {
        PDFDocument(url: url)?.pageCount ?? 0
    }

    /// Texte contenu dans un PDF (couche de texte OCR comprise).
    static func extractText(from url: URL) -> String {
        PDFDocument(url: url)?.string ?? ""
    }

    /// Fusionne plusieurs PDF, dans l'ordre indiqué, dans un nouveau fichier.
    /// N'écrase jamais un fichier existant ; échoue sans rien écrire si l'un des PDF est illisible.
    static func merge(_ urls: [URL], into destination: URL) throws {
        guard !urls.isEmpty else { throw PDFToolsError.nothingToMerge }
        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw PDFToolsError.destinationExists(destination.lastPathComponent)
        }

        let merged = PDFDocument()
        for url in urls {
            guard let source = PDFDocument(url: url) else {
                throw PDFToolsError.unreadable(url.lastPathComponent)
            }
            for index in 0..<source.pageCount {
                guard let page = source.page(at: index), let copy = page.copy() as? PDFPage else {
                    throw PDFToolsError.unreadable(url.lastPathComponent)
                }
                merged.insert(copy, at: merged.pageCount)
            }
        }
        guard merged.pageCount > 0 else { throw PDFToolsError.nothingToMerge }

        let folder = destination.deletingLastPathComponent()
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw PDFToolsError.cannotCreateFolder(folder.path)
        }
        guard merged.write(to: destination) else {
            try? fileManager.removeItem(at: destination)
            throw PDFToolsError.writeFailed(destination.lastPathComponent)
        }
    }

    /// Interprète une saisie de plages de pages, par exemple « 1-3, 5, 8-10 » (numéros à partir de 1).
    /// Renvoie nil si la saisie est vide, mal formée ou hors des limites du document.
    static func parseRanges(_ text: String, pageCount: Int) -> [ClosedRange<Int>]? {
        guard pageCount > 0 else { return nil }
        let separators = CharacterSet(charactersIn: ",;\n")
        let tokens = text.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return nil }

        var ranges: [ClosedRange<Int>] = []
        for token in tokens {
            // Accepte le trait d'union simple ainsi que les tirets typographiques.
            let normalized = token
                .replacingOccurrences(of: "–", with: "-")
                .replacingOccurrences(of: "—", with: "-")
                .replacingOccurrences(of: " ", with: "")
            let parts = normalized.components(separatedBy: "-")
            if parts.count == 1, let page = Int(parts[0]) {
                guard page >= 1, page <= pageCount else { return nil }
                ranges.append(page...page)
            } else if parts.count == 2, let first = Int(parts[0]), let last = Int(parts[1]) {
                guard first >= 1, last >= first, last <= pageCount else { return nil }
                ranges.append(first...last)
            } else {
                return nil
            }
        }
        return ranges
    }

    /// Sépare un PDF : crée un fichier par plage de pages, nommé « <baseName>_partie_01.pdf », etc.
    /// Aucun fichier existant n'est écrasé. En cas d'échec, les fichiers déjà créés sont supprimés.
    static func split(_ url: URL, ranges: [ClosedRange<Int>], into folder: URL, baseName: String) throws -> [URL] {
        guard let source = PDFDocument(url: url) else {
            throw PDFToolsError.unreadable(url.lastPathComponent)
        }
        let total = source.pageCount
        guard !ranges.isEmpty,
              ranges.allSatisfy({ $0.lowerBound >= 1 && $0.upperBound <= total }) else {
            throw PDFToolsError.invalidRanges
        }

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw PDFToolsError.cannotCreateFolder(folder.path)
        }

        let cleanBase = FileNaming.sanitize(baseName)
        let stem = cleanBase.isEmpty ? "Document" : cleanBase
        let digits = max(2, String(ranges.count).count)
        var created: [URL] = []

        do {
            for (index, range) in ranges.enumerated() {
                let part = PDFDocument()
                for pageNumber in range {
                    guard let page = source.page(at: pageNumber - 1), let copy = page.copy() as? PDFPage else {
                        throw PDFToolsError.unreadable(url.lastPathComponent)
                    }
                    part.insert(copy, at: part.pageCount)
                }
                let name = "\(stem)_partie_\(FileNaming.padded(index + 1, digits: digits)).pdf"
                let destination = FileNaming.uniqueURL(for: folder.appendingPathComponent(name))
                guard part.write(to: destination) else {
                    try? fileManager.removeItem(at: destination)
                    throw PDFToolsError.writeFailed(destination.lastPathComponent)
                }
                created.append(destination)
            }
        } catch {
            for file in created {
                try? fileManager.removeItem(at: file)
            }
            throw error
        }
        return created
    }
}
