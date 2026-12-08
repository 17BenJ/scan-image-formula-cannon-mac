import Foundation
import Combine

/// Préférences persistantes de l'application.
///
/// Chaque modification est enregistrée immédiatement dans les préférences macOS (UserDefaults) :
/// scanner utilisé, réglages d'entrée, réglages PDF et JPG, dossiers de destination,
/// préférences d'affichage et option « Édition après numérisation ».
@MainActor
final class SettingsStore: ObservableObject {
    private enum Keys {
        static let input = "settings.input.v1"
        static let pdf = "settings.pdf.v1"
        static let jpg = "settings.jpg.v1"
        static let editAfterScan = "settings.editAfterScan"
        static let thumbnailSize = "display.thumbnailSize"
        static let counters = "naming.counters.v1"
        static let librarySort = "display.librarySort"
        static let libraryGrouping = "display.libraryGrouping"
    }

    private let defaults: UserDefaults

    @Published var input: InputSettings { didSet { save(input, key: Keys.input) } }
    @Published var pdf: PDFSettings { didSet { save(pdf, key: Keys.pdf) } }
    @Published var jpg: JPGSettings { didSet { save(jpg, key: Keys.jpg) } }

    /// « Édition après numérisation » : activée par défaut et conservée indéfiniment.
    /// L'application ne la désactive jamais d'elle-même.
    @Published var editAfterScan: Bool { didSet { defaults.set(editAfterScan, forKey: Keys.editAfterScan) } }

    /// Taille des vignettes dans la fenêtre d'édition.
    @Published var thumbnailSize: Double { didSet { defaults.set(thumbnailSize, forKey: Keys.thumbnailSize) } }

    /// Tri de la bibliothèque (valeur brute de `LibrarySort`).
    @Published var librarySort: String { didSet { defaults.set(librarySort, forKey: Keys.librarySort) } }

    /// Regroupement de la bibliothèque (valeur brute de `LibraryGrouping`).
    @Published var libraryGrouping: String { didSet { defaults.set(libraryGrouping, forKey: Keys.libraryGrouping) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        input = SettingsStore.load(InputSettings.self, key: Keys.input, defaults: defaults) ?? InputSettings()
        pdf = SettingsStore.load(PDFSettings.self, key: Keys.pdf, defaults: defaults) ?? PDFSettings()
        jpg = SettingsStore.load(JPGSettings.self, key: Keys.jpg, defaults: defaults) ?? JPGSettings()
        // Absente des préférences au premier lancement : activée par défaut.
        editAfterScan = defaults.object(forKey: Keys.editAfterScan) as? Bool ?? true
        let storedSize = defaults.double(forKey: Keys.thumbnailSize)
        thumbnailSize = storedSize >= 80 ? storedSize : 170
        librarySort = defaults.string(forKey: Keys.librarySort) ?? "dateDescending"
        libraryGrouping = defaults.string(forKey: Keys.libraryGrouping) ?? "none"
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func load<T: Decodable>(_ type: T.Type, key: String, defaults: UserDefaults) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    // MARK: - Nommage et numérotation des documents

    private var counters: [String: Int] {
        get { (defaults.dictionary(forKey: Keys.counters) as? [String: Int]) ?? [:] }
        set { defaults.set(newValue, forKey: Keys.counters) }
    }

    /// true lorsque les images portent un nom personnalisé suivi du numéro de document.
    private var jpgUsesOwnNumberedName: Bool {
        jpg.enabled && !jpg.sameNameAsDocument && jpg.addDocumentNumber
    }

    /// true lorsque le numéro de page est collé au numéro de document dans le nom des images.
    private var jpgPageNumbersAreGlued: Bool {
        jpg.enabled && jpg.addPageNumber && FileNaming.sanitizeSeparator(jpg.pageSeparator).isEmpty
    }

    /// Dossiers dans lesquels chercher les numéros déjà utilisés par le nom du document.
    private var namingDirectories: [URL] {
        var directories: [URL] = []
        if pdf.enabled { directories.append(pdf.folderURL) }
        if jpg.enabled, jpg.sameNameAsDocument { directories.append(jpg.folderURL) }
        if directories.isEmpty { directories = [pdf.folderURL, jpg.folderURL] }
        return directories
    }

    /// Prochain numéro de document pour le nom de base indiqué (sans le réserver).
    func nextDocumentNumber(base: String) -> Int {
        let key = FileNaming.sanitize(base)
        return FileNaming.nextNumber(base: base, separator: pdf.numberSeparator, digits: pdf.numberDigits,
                                     gluedPageNumbers: jpgPageNumbersAreGlued,
                                     in: namingDirectories, lastUsed: counters[key] ?? 0)
    }

    /// Noms du prochain document d'après les réglages actuels (le numéro n'est pas réservé).
    ///
    /// - Le titre (nom du PDF) est le nom de base, suivi du numéro de document si l'option est activée.
    /// - Les images portent soit le nom du document, soit un nom personnalisé, avec ou sans le numéro du document.
    func nextNaming() -> DocumentNaming {
        let cleanPDFBase = FileNaming.sanitize(pdf.baseName)
        let pdfBase = cleanPDFBase.isEmpty ? "Document" : cleanPDFBase
        let cleanJPGBase = FileNaming.sanitize(jpg.baseName)
        let jpgBase = cleanJPGBase.isEmpty ? pdfBase : cleanJPGBase
        let ownJPGName = !jpg.sameNameAsDocument
        let jpgNumbered = jpgUsesOwnNumberedName

        var naming = DocumentNaming(title: pdfBase, jpgBaseName: ownJPGName ? jpgBase : pdfBase,
                                    jpgLinked: !ownJPGName)
        guard pdf.addNumber || jpgNumbered else { return naming }

        // Un seul numéro par document : il tient compte de tous les noms qui le contiennent.
        naming.counterBase = pdf.addNumber ? pdfBase : jpgBase
        var highest = counters[naming.counterBase] ?? 0
        if pdf.addNumber {
            highest = max(highest, FileNaming.highestNumber(base: pdfBase, separator: pdf.numberSeparator,
                                                            digits: pdf.numberDigits,
                                                            gluedPageNumbers: jpgPageNumbersAreGlued,
                                                            in: namingDirectories))
        }
        if jpgNumbered {
            highest = max(highest, FileNaming.highestNumber(base: jpgBase, separator: pdf.numberSeparator,
                                                            digits: pdf.numberDigits,
                                                            gluedPageNumbers: jpgPageNumbersAreGlued,
                                                            in: [jpg.folderURL]))
        }
        let number = highest + 1
        naming.number = number

        if pdf.addNumber {
            naming.title = FileNaming.documentName(base: pdfBase, number: number,
                                                   separator: pdf.numberSeparator, digits: pdf.numberDigits)
            naming.titleHasNumber = true
        }
        if ownJPGName {
            if jpgNumbered {
                naming.jpgBaseName = FileNaming.documentName(base: jpgBase, number: number,
                                                             separator: pdf.numberSeparator, digits: pdf.numberDigits)
                naming.jpgHasNumber = true
            }
        } else {
            naming.jpgBaseName = naming.title
            naming.jpgHasNumber = naming.titleHasNumber
        }
        return naming
    }

    /// Mémorise le numéro utilisé pour que le suivant soit toujours supérieur.
    func commitDocumentNumber(_ number: Int, base: String) {
        let key = FileNaming.sanitize(base)
        var all = counters
        all[key] = max(all[key] ?? 0, number)
        counters = all
    }

    /// Remet à zéro le compteur mémorisé d'un nom de base (les fichiers existants restent pris en compte).
    func resetCounter(base: String) {
        var all = counters
        all[FileNaming.sanitize(base)] = nil
        counters = all
    }
}
