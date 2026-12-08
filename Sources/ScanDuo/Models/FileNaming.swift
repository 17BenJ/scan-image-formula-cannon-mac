import Foundation

/// Numérotation des pages dans les noms de fichiers (JPG, et PDF en mode « un PDF par page »).
struct PageNumbering: Equatable, Sendable {
    /// false : la première page porte exactement le nom choisi, sans numéro.
    var enabled: Bool = true
    /// Texte inséré entre le nom et le numéro de page.
    var separator: String = "_Page_"
    /// Nombre minimal de chiffres (des zéros sont ajoutés devant si nécessaire).
    var digits: Int = 3
}

/// Noms attribués automatiquement à un document au moment de la numérisation.
struct DocumentNaming: Equatable, Sendable {
    /// Titre du document = nom du PDF sans extension.
    var title: String
    /// Nom des images JPG, avant le numéro de page.
    var jpgBaseName: String
    /// true : le nom des images suit le titre du document.
    var jpgLinked: Bool = true
    /// Numéro de document attribué (nil si aucun nom n'en contient).
    var number: Int?
    /// Nom de base auquel le compteur de documents est rattaché.
    var counterBase: String = ""
    /// Le titre contient le numéro de document.
    var titleHasNumber: Bool = false
    /// Le nom des images contient le numéro de document.
    var jpgHasNumber: Bool = false
}

/// Règles de nommage des PDF et des JPG.
///
/// Par défaut, avec le nom de base « Document » :
///   Document_001.pdf, Document_001_Page_001.jpg, Document_001_Page_002.jpg,
///   puis Document_002.pdf, Document_002_Page_001.jpg…
/// Le numéro de document et le numéro de page sont tous deux facultatifs,
/// et les images peuvent porter un nom entièrement indépendant de celui du PDF.
enum FileNaming {
    /// Nombre de chiffres du numéro de document par défaut.
    static let documentDigits = 3

    /// Retire les caractères interdits dans un nom de fichier macOS.
    static func sanitize(_ name: String) -> String {
        var cleaned = replaceForbidden(in: name)
        cleaned = cleaned.trimmingCharacters(in: .whitespaces)
        while cleaned.hasPrefix(".") { cleaned.removeFirst() }
        if cleaned.count > 200 { cleaned = String(cleaned.prefix(200)) }
        return cleaned
    }

    /// Nettoie un séparateur : les caractères interdits sont remplacés, mais les espaces sont conservés
    /// (« Carte 1.jpg » est un nom valide).
    static func sanitizeSeparator(_ separator: String) -> String {
        let cleaned = replaceForbidden(in: separator)
        return cleaned.count > 40 ? String(cleaned.prefix(40)) : cleaned
    }

    private static func replaceForbidden(in text: String) -> String {
        var cleaned = text
        for forbidden in ["/", ":", "\n", "\r", "\t", "\0"] {
            cleaned = cleaned.replacingOccurrences(of: forbidden, with: "-")
        }
        return cleaned
    }

    static func padded(_ number: Int, digits: Int) -> String {
        let text = String(max(0, number))
        guard text.count < digits else { return text }
        return String(repeating: "0", count: digits - text.count) + text
    }

    /// « Document » + 1 → « Document_001 » (séparateur et nombre de chiffres au choix).
    static func documentName(base: String, number: Int, separator: String = "_", digits: Int = documentDigits) -> String {
        let cleanBase = sanitize(base)
        return "\(cleanBase.isEmpty ? "Document" : cleanBase)\(sanitizeSeparator(separator))\(padded(number, digits: max(1, digits)))"
    }

    /// « Document_001 » → « Document_001.pdf »
    static func pdfFileName(title: String) -> String {
        "\(sanitize(title)).pdf"
    }

    // MARK: - Noms des pages

    /// Nom (sans extension) de la page d'indice `index` (à partir de 0).
    ///
    /// - Pages numérotées : nom + séparateur + numéro, le numéro de la première page étant `firstNumber`.
    /// - Pages non numérotées : la première page porte exactement le nom ; comme deux fichiers ne peuvent pas
    ///   porter le même nom, les suivantes reçoivent le séparateur suivi de leur rang (2, 3…).
    static func pageStem(base: String, index: Int, firstNumber: Int = 1, numbering: PageNumbering) -> String {
        let cleanBase = sanitize(base)
        let separator = sanitizeSeparator(numbering.separator)
        if numbering.enabled {
            return "\(cleanBase)\(separator)\(padded(firstNumber + index, digits: max(1, numbering.digits)))"
        }
        guard index > 0 else { return cleanBase }
        return "\(cleanBase)\(separator.isEmpty ? "_" : separator)\(index + 1)"
    }

    /// Noms de fichiers des `count` pages d'un document.
    ///
    /// Si des fichiers numérotés portant le même nom existent déjà dans `folder`, la numérotation continue
    /// après le plus grand numéro présent : « Carte 1.jpg … Carte 4.jpg » puis « Carte 5.jpg … ».
    /// Avec un numéro de document dans le nom, le nom est unique et les pages repartent donc de 1.
    static func pageFileNames(base: String, count: Int, numbering: PageNumbering, fileExtension: String,
                              existingIn folder: URL?, fileManager: FileManager = .default) -> [String] {
        var first = 1
        if numbering.enabled, let folder {
            first = highestPageNumber(base: base, separator: numbering.separator, fileExtension: fileExtension,
                                      in: folder, fileManager: fileManager) + 1
        }
        return (0..<max(0, count)).map {
            "\(pageStem(base: base, index: $0, firstNumber: first, numbering: numbering)).\(fileExtension)"
        }
    }

    /// Plus grand numéro de page déjà présent dans le dossier pour ce nom (0 si aucun).
    /// Reconnaît exactement « nom + séparateur + chiffres + extension », sans tenir compte de la casse.
    static func highestPageNumber(base: String, separator: String, fileExtension: String, in folder: URL,
                                  fileManager: FileManager = .default) -> Int {
        let prefix = (sanitize(base) + sanitizeSeparator(separator)).lowercased()
        guard !prefix.isEmpty, let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return 0 }
        let wantedExtension = fileExtension.lowercased()
        var highest = 0
        for name in names {
            let fileName = name as NSString
            guard fileName.pathExtension.lowercased() == wantedExtension else { continue }
            let stem = fileName.deletingPathExtension.lowercased()
            guard stem.hasPrefix(prefix) else { continue }
            let rest = stem.dropFirst(prefix.count)
            guard !rest.isEmpty, rest.count <= 9, rest.allSatisfy({ $0.isASCII && $0.isNumber }),
                  let value = Int(rest) else { continue }
            highest = max(highest, value)
        }
        return highest
    }

    // MARK: - Numéro de document

    /// Plus grand numéro de document déjà utilisé pour ce nom de base dans les dossiers indiqués.
    /// Reconnaît « Base_NNN.pdf », « Base_NNN_Page_001.jpg » et les sous-dossiers « Base_NNN ».
    ///
    /// - Parameter gluedPageNumbers: true lorsque le numéro de page est collé au numéro de document
    ///   (séparateur de page vide) : seuls les `digits` premiers chiffres forment alors le numéro de document.
    static func highestNumber(base: String, separator: String = "_", digits: Int = documentDigits,
                              gluedPageNumbers: Bool = false, in directories: [URL],
                              fileManager: FileManager = .default) -> Int {
        let cleanBase = sanitize(base)
        let prefix = ((cleanBase.isEmpty ? "Document" : cleanBase) + sanitizeSeparator(separator)).lowercased()
        var highest = 0
        for directory in directories {
            guard let names = try? fileManager.contentsOfDirectory(atPath: directory.path) else { continue }
            for name in names {
                let lowered = name.lowercased()
                guard lowered.hasPrefix(prefix) else { continue }
                let rest = lowered.dropFirst(prefix.count)
                var run = rest.prefix { $0.isNumber && $0.isASCII }
                guard !run.isEmpty, run.count <= 9 else { continue }
                // Le numéro doit être suivi de la fin du nom, d'un point ou d'un séparateur.
                let after = rest.dropFirst(run.count)
                if let next = after.first, next.isLetter || next.isNumber { continue }
                if gluedPageNumbers, run.count > max(1, digits) {
                    run = run.prefix(max(1, digits))
                }
                if let value = Int(run) {
                    highest = max(highest, value)
                }
            }
        }
        return highest
    }

    /// Prochain numéro libre : jamais inférieur au dernier numéro mémorisé ni aux fichiers présents.
    static func nextNumber(base: String, separator: String = "_", digits: Int = documentDigits,
                           gluedPageNumbers: Bool = false, in directories: [URL], lastUsed: Int,
                           fileManager: FileManager = .default) -> Int {
        max(lastUsed, highestNumber(base: base, separator: separator, digits: digits,
                                    gluedPageNumbers: gluedPageNumbers, in: directories,
                                    fileManager: fileManager)) + 1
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
