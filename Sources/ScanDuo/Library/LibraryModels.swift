import Foundation

/// Document enregistré dans la bibliothèque (un PDF et/ou une série de JPG).
struct LibraryDocument: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    /// Titre du document, identique au nom du PDF sans extension (ex. « Document_001 »).
    var title: String
    /// Chemins des fichiers PDF (un seul en mode multipage, un par page sinon).
    var pdfPaths: [String] = []
    /// Chemins des images JPG, dans l'ordre des pages.
    var jpgPaths: [String] = []
    var createdAt: Date = Date()
    var pageCount: Int = 0
    var category: String = ""
    var keywords: [String] = []
    /// Dossier de classement (nil = racine).
    var folderID: UUID?
    var isArchived: Bool = false
    /// Texte reconnu par l'OCR, utilisé pour la recherche plein texte.
    var ocrText: String = ""
    var scannerName: String = ""
    var dpi: Int = 0
    var colorMode: String = ""
    var notes: String = ""

    init(title: String) {
        self.title = title
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, default: UUID())
        title = c.value(.title, default: "Sans titre")
        pdfPaths = c.value(.pdfPaths, default: [])
        jpgPaths = c.value(.jpgPaths, default: [])
        createdAt = c.value(.createdAt, default: Date())
        pageCount = c.value(.pageCount, default: 0)
        category = c.value(.category, default: "")
        keywords = c.value(.keywords, default: [])
        folderID = c.value(.folderID, default: nil)
        isArchived = c.value(.isArchived, default: false)
        ocrText = c.value(.ocrText, default: "")
        scannerName = c.value(.scannerName, default: "")
        dpi = c.value(.dpi, default: 0)
        colorMode = c.value(.colorMode, default: "")
        notes = c.value(.notes, default: "")
    }

    var pdfURLs: [URL] { pdfPaths.map { URL(fileURLWithPath: $0) } }
    var jpgURLs: [URL] { jpgPaths.map { URL(fileURLWithPath: $0) } }
    /// PDF principal (le premier), s'il existe.
    var primaryPDFURL: URL? { pdfURLs.first }
    /// Tous les fichiers du document.
    var allFileURLs: [URL] { pdfURLs + jpgURLs }
    /// Fichier à afficher en aperçu : le PDF, sinon la première image.
    var previewURL: URL? { primaryPDFURL ?? jpgURLs.first }

    /// Taille totale des fichiers présents sur le disque, en octets.
    var totalFileSize: Int64 {
        allFileURLs.reduce(Int64(0)) { total, url in
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            return total + size
        }
    }

    /// Indique si au moins un fichier du document existe encore sur le disque.
    var hasFilesOnDisk: Bool {
        allFileURLs.contains { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// Dossier de classement de la bibliothèque (arborescence libre : dossiers et sous-dossiers).
struct LibraryFolder: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    /// Dossier parent (nil = premier niveau).
    var parentID: UUID?
    var createdAt: Date = Date()

    init(name: String, parentID: UUID? = nil) {
        self.name = name
        self.parentID = parentID
    }
}

/// Entrée de l'historique des numérisations.
struct ScanHistoryEntry: Identifiable, Codable, Hashable {
    enum Outcome: String, Codable {
        case saved
        case cancelled
        case failed

        var label: String {
            switch self {
            case .saved: return "Enregistrée"
            case .cancelled: return "Annulée"
            case .failed: return "Échec"
            }
        }
    }

    var id: UUID = UUID()
    var date: Date = Date()
    var scannerName: String = ""
    var pageCount: Int = 0
    var duplex: Bool = false
    var dpi: Int = 0
    var colorMode: String = ""
    var outcome: Outcome = .saved
    /// Titre du document produit (vide si la numérisation n'a pas été enregistrée).
    var documentTitle: String = ""
    /// Identifiant du document de la bibliothèque, s'il existe.
    var documentID: UUID?
    /// Détail en cas d'échec ou d'annulation.
    var message: String = ""

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = c.value(.id, default: UUID())
        date = c.value(.date, default: Date())
        scannerName = c.value(.scannerName, default: "")
        pageCount = c.value(.pageCount, default: 0)
        duplex = c.value(.duplex, default: false)
        dpi = c.value(.dpi, default: 0)
        colorMode = c.value(.colorMode, default: "")
        outcome = c.value(.outcome, default: .saved)
        documentTitle = c.value(.documentTitle, default: "")
        documentID = c.value(.documentID, default: nil)
        message = c.value(.message, default: "")
    }
}

/// Contenu du fichier d'index de la bibliothèque.
struct LibraryIndex: Codable {
    var documents: [LibraryDocument] = []
    var folders: [LibraryFolder] = []
    var history: [ScanHistoryEntry] = []
    var categories: [String] = LibraryIndex.defaultCategories

    static let defaultCategories = [
        "Administratif", "Assurance", "Banque", "Contrats", "Factures",
        "Impôts", "Logement", "Personnel", "Professionnel", "Santé",
    ]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        documents = c.value(.documents, default: [])
        folders = c.value(.folders, default: [])
        history = c.value(.history, default: [])
        categories = c.value(.categories, default: LibraryIndex.defaultCategories)
    }
}

/// Tri de la liste des documents.
enum LibrarySort: String, CaseIterable, Identifiable {
    case dateDescending
    case dateAscending
    case title
    case category

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dateDescending: return "Date (récent d'abord)"
        case .dateAscending: return "Date (ancien d'abord)"
        case .title: return "Titre"
        case .category: return "Catégorie"
        }
    }

    func sorted(_ documents: [LibraryDocument]) -> [LibraryDocument] {
        switch self {
        case .dateDescending:
            return documents.sorted { $0.createdAt > $1.createdAt }
        case .dateAscending:
            return documents.sorted { $0.createdAt < $1.createdAt }
        case .title:
            return documents.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .category:
            return documents.sorted {
                if $0.category == $1.category { return $0.createdAt > $1.createdAt }
                if $0.category.isEmpty { return false }
                if $1.category.isEmpty { return true }
                return $0.category.localizedStandardCompare($1.category) == .orderedAscending
            }
        }
    }
}

/// Regroupement de la liste des documents.
enum LibraryGrouping: String, CaseIterable, Identifiable {
    case none
    case month
    case category

    var id: String { rawValue }

    var label: String {
        switch self {
        case .none: return "Aucun regroupement"
        case .month: return "Par mois"
        case .category: return "Par catégorie"
        }
    }
}
