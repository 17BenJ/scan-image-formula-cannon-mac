import Foundation

/// Règles de nommage synchronisé PDF + JPG.
///
/// Exemple avec le nom de base « Document » :
///   Document_001.pdf, Document_001_Page_001.jpg, Document_001_Page_002.jpg,
///   puis Document_002.pdf, Document_002_Page_001.jpg…
/// Le numéro du PDF est toujours celui des images associées.
enum FileNaming {
    /// Nombre de chiffres du numéro de document.
    static let documentDigits = 3

    /// Retire les caractères interdits dans un nom de fichier macOS.
    static func sanitize(_ name: String) -> String {
        var cleaned = name
        for forbidden in ["/", ":", "\n", "\r", "\t", "\0"] {
            cleaned = cleaned.replacingOccurrences(of: forbidden, with: "-")
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 200 { cleaned = String(cleaned.prefix(200)) }
        return cleaned
    }

    static func padded(_ number: Int, digits: Int) -> String {
        let text = String(max(0, number))
        guard text.count < digits else { return text }
        return String(repeating: "0", count: digits - text.count) + text
    }

    /// « Document » + 1 → « Document_001 »
    static func documentName(base: String, number: Int) -> String {
        let cleanBase = sanitize(base)
        return "\(cleanBase.isEmpty ? "Document" : cleanBase)_\(padded(number, digits: documentDigits))"
    }

    /// « Document_001 » → « Document_001.pdf »
    static func pdfFileName(title: String) -> String {
        "\(sanitize(title)).pdf"
    }

    /// « Document_001 », page 2 → « Document_001_Page_002.jpg »
    static func pageFileName(base: String, page: Int, separator: String, digits: Int, fileExtension: String) -> String {
        "\(sanitize(base))\(sanitize(separator))\(padded(page, digits: max(1, digits))).\(fileExtension)"
    }

    static func jpgFileName(base: String, page: Int, settings: JPGSettings) -> String {
        pageFileName(base: base, page: page, separator: settings.pageSeparator, digits: settings.pageDigits, fileExtension: "jpg")
    }

    /// Plus grand numéro de document déjà utilisé pour ce nom de base dans les dossiers indiqués.
    /// Reconnaît « Base_NNN.pdf », « Base_NNN_Page_001.jpg » et les sous-dossiers « Base_NNN ».
    static func highestNumber(base: String, in directories: [URL], fileManager: FileManager = .default) -> Int {
        let cleanBase = sanitize(base)
        let prefix = "\(cleanBase.isEmpty ? "Document" : cleanBase)_"
        var highest = 0
        for directory in directories {
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { continue }
            for name in names where name.hasPrefix(prefix) {
                let rest = name.dropFirst(prefix.count)
                let digits = rest.prefix { $0.isNumber && $0.isASCII }
                guard !digits.isEmpty, let value = Int(digits) else { continue }
                // Le numéro doit être suivi de la fin du nom, d'un point ou d'un séparateur.
                let after = rest.dropFirst(digits.count)
                if after.isEmpty || after.first == "." || after.first == "_" || after.first == " " || after.first == "-" {
                    highest = max(highest, value)
                }
            }
        }
        return highest
    }

    /// Prochain numéro libre : jamais inférieur au dernier numéro mémorisé ni aux fichiers présents.
    static func nextNumber(base: String, in directories: [URL], lastUsed: Int, fileManager: FileManager = .default) -> Int {
        max(lastUsed, highestNumber(base: base, in: directories, fileManager: fileManager)) + 1
    }

    /// Renvoie une URL qui n'écrase aucun fichier existant, en ajoutant « (2) », « (3) »… si nécessaire.
    static func uniqueURL(for url: URL, fileManager: FileManager = .default) -> URL {
        guard fileManager.fileExists(atPath: url.path) else { return url }
        let directory = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(stem) (\(index))" : "\(stem) (\(index)).\(ext)"
            let candidate = directory.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) { return candidate }
            index += 1
        }
    }
}
