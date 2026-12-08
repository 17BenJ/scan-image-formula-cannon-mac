import Foundation

// MARK: - Décodage tolérant

extension KeyedDecodingContainer {
    /// Décode une valeur si elle est présente et valide, sinon renvoie la valeur par défaut.
    /// Permet d'ajouter des réglages dans une future version sans perdre les préférences existantes.
    func value<T: Decodable>(_ key: Key, default defaultValue: T) -> T {
        guard let decoded = try? decodeIfPresent(T.self, forKey: key) else { return defaultValue }
        return decoded
    }
}

// MARK: - Réglages d'entrée (colonne de gauche)

enum ColorMode: String, Codable, CaseIterable, Identifiable {
    case color
    case grayscale
    case blackAndWhite

    var id: String { rawValue }

    var label: String {
        switch self {
        case .color: return "Couleur (24 bits)"
        case .grayscale: return "Niveaux de gris (8 bits)"
        case .blackAndWhite: return "Noir et blanc (1 bit)"
        }
    }

    var shortLabel: String {
        switch self {
        case .color: return "Couleur"
        case .grayscale: return "Niveaux de gris"
        case .blackAndWhite: return "Noir et blanc"
        }
    }

    /// Valeur transmise au pont TWAIN.
    var bridgeArgument: String {
        switch self {
        case .color: return "color"
        case .grayscale: return "gray"
        case .blackAndWhite: return "bw"
        }
    }
}

enum PaperSize: String, Codable, CaseIterable, Identifiable {
    case auto
    case a4
    case a5
    case a6
    case b5
    case letter
    case legal
    case businessCard

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "Détection automatique"
        case .a4: return "A4 (210 × 297 mm)"
        case .a5: return "A5 (148 × 210 mm)"
        case .a6: return "A6 (105 × 148 mm)"
        case .b5: return "B5 (182 × 257 mm)"
        case .letter: return "US Letter (216 × 279 mm)"
        case .legal: return "US Legal (216 × 356 mm)"
        case .businessCard: return "Carte de visite (90 × 55 mm)"
        }
    }

    /// Valeur transmise au pont TWAIN.
    var bridgeArgument: String {
        switch self {
        case .auto: return "auto"
        case .a4: return "a4"
        case .a5: return "a5"
        case .a6: return "a6"
        case .b5: return "b5"
        case .letter: return "letter"
        case .legal: return "legal"
        case .businessCard: return "card"
        }
    }

    /// Dimensions en millimètres (nil pour la détection automatique).
    var millimeters: (width: Double, height: Double)? {
        switch self {
        case .auto: return nil
        case .a4: return (210, 297)
        case .a5: return (148, 210)
        case .a6: return (105, 148)
        case .b5: return (182, 257)
        case .letter: return (215.9, 279.4)
        case .legal: return (215.9, 355.6)
        case .businessCard: return (90, 55)
        }
    }
}

struct InputSettings: Codable, Equatable {
    /// Identifiant du scanner sélectionné (voir `ScannerDevice.id`).
    var scannerID: String?
    var duplex: Bool = true
    var paperSize: PaperSize = .a4
    var dpi: Int = 300
    var colorMode: ColorMode = .color
    /// Luminosité de -100 à +100 (0 = neutre).
    var brightness: Double = 0
    /// Contraste de -100 à +100 (0 = neutre).
    var contrast: Double = 0
    var autoDeskew: Bool = true
    var skipBlankPages: Bool = true
    /// Sensibilité de la détection des pages blanches, de 0 (prudente) à 100 (agressive).
    var blankSensitivity: Double = 50
    /// Lance la numérisation lorsque l'on appuie sur le bouton Start du scanner.
    var startWithScannerButton: Bool = true
    /// Affiche la fenêtre de réglages du pilote du scanner : la numérisation est lancée depuis cette fenêtre.
    var showDriverUI: Bool = false

    static let dpiChoices = [100, 150, 200, 300, 400, 600]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scannerID = c.value(.scannerID, default: nil)
        duplex = c.value(.duplex, default: true)
        paperSize = c.value(.paperSize, default: .a4)
        dpi = c.value(.dpi, default: 300)
        colorMode = c.value(.colorMode, default: .color)
        brightness = c.value(.brightness, default: 0)
        contrast = c.value(.contrast, default: 0)
        autoDeskew = c.value(.autoDeskew, default: true)
        skipBlankPages = c.value(.skipBlankPages, default: true)
        blankSensitivity = c.value(.blankSensitivity, default: 50)
        startWithScannerButton = c.value(.startWithScannerButton, default: true)
        showDriverUI = c.value(.showDriverUI, default: false)
    }
}

// MARK: - Réglages PDF (colonne centrale)

enum PDFCompression: String, Codable, CaseIterable, Identifiable {
    case jpeg
    case lossless

    var id: String { rawValue }

    var label: String {
        switch self {
        case .jpeg: return "JPEG (fichiers légers)"
        case .lossless: return "Sans perte (qualité maximale)"
        }
    }
}

enum OCRLanguage: String, Codable, CaseIterable, Identifiable {
    case french
    case frenchEnglish
    case english
    case german
    case spanish
    case italian

    var id: String { rawValue }

    var label: String {
        switch self {
        case .french: return "Français"
        case .frenchEnglish: return "Français + anglais"
        case .english: return "Anglais"
        case .german: return "Allemand + français"
        case .spanish: return "Espagnol + français"
        case .italian: return "Italien + français"
        }
    }

    /// Codes de langue Vision, par ordre de priorité.
    var visionLanguages: [String] {
        switch self {
        case .french: return ["fr-FR"]
        case .frenchEnglish: return ["fr-FR", "en-US"]
        case .english: return ["en-US"]
        case .german: return ["de-DE", "fr-FR"]
        case .spanish: return ["es-ES", "fr-FR"]
        case .italian: return ["it-IT", "fr-FR"]
        }
    }
}

struct PDFSettings: Codable, Equatable {
    var enabled: Bool = true
    /// true : un seul PDF multipage ; false : un PDF par page.
    var multipage: Bool = true
    var compression: PDFCompression = .jpeg
    /// Qualité JPEG des images intégrées au PDF, de 1 à 100.
    var quality: Double = 75
    /// Résolution maximale des images du PDF (0 = identique à la numérisation).
    var maxDPI: Int = 0
    var ocrEnabled: Bool = true
    var ocrLanguage: OCRLanguage = .frenchEnglish
    /// Nom de base des documents : « Document » donne Document_001.pdf, Document_002.pdf…
    var baseName: String = "Document"
    /// Ajoute automatiquement un numéro de document après le nom. Désactivé : le nom est utilisé tel quel.
    var addNumber: Bool = true
    /// Texte inséré entre le nom et le numéro de document.
    var numberSeparator: String = "_"
    /// Nombre minimal de chiffres du numéro de document.
    var numberDigits: Int = FileNaming.documentDigits
    var folderPath: String = PDFSettings.defaultFolder

    static var defaultFolder: String {
        DefaultLocations.documentsRoot.appendingPathComponent("PDF", isDirectory: true).path
    }

    static let dpiChoices = [0, 300, 200, 150, 100]

    var folderURL: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.value(.enabled, default: true)
        multipage = c.value(.multipage, default: true)
        compression = c.value(.compression, default: .jpeg)
        quality = c.value(.quality, default: 75)
        maxDPI = c.value(.maxDPI, default: 0)
        ocrEnabled = c.value(.ocrEnabled, default: true)
        ocrLanguage = c.value(.ocrLanguage, default: .frenchEnglish)
        baseName = c.value(.baseName, default: "Document")
        addNumber = c.value(.addNumber, default: true)
        numberSeparator = c.value(.numberSeparator, default: "_")
        numberDigits = min(6, max(1, c.value(.numberDigits, default: FileNaming.documentDigits)))
        folderPath = c.value(.folderPath, default: PDFSettings.defaultFolder)
    }
}

// MARK: - Réglages JPG (colonne de droite)

struct JPGSettings: Codable, Equatable {
    var enabled: Bool = true
    /// Qualité JPEG de 1 à 100.
    var quality: Double = 85
    /// Résolution des images JPG (0 = identique à la numérisation).
    var dpi: Int = 0
    /// Encodage progressif (affichage par passes successives, fichiers souvent plus légers).
    var progressive: Bool = false
    /// Convertit les images JPG en niveaux de gris, quel que soit le mode de numérisation.
    var grayscale: Bool = false
    /// true : les images portent le nom du document (PDF). false : elles portent le nom `baseName`.
    var sameNameAsDocument: Bool = true
    /// Nom des images lorsqu'il est indépendant de celui du PDF.
    var baseName: String = "Image"
    /// Ajoute le numéro du document après le nom personnalisé des images.
    var addDocumentNumber: Bool = false
    /// Ajoute un numéro de page après le nom. Désactivé : la première image porte exactement le nom choisi.
    var addPageNumber: Bool = true
    /// Texte inséré entre le nom et le numéro de page.
    var pageSeparator: String = "_Page_"
    /// Nombre minimal de chiffres du numéro de page.
    var pageDigits: Int = 3
    /// Range les JPG de chaque document dans un sous-dossier portant son nom.
    var subfolderPerDocument: Bool = false
    var folderPath: String = JPGSettings.defaultFolder

    static var defaultFolder: String {
        DefaultLocations.documentsRoot.appendingPathComponent("JPG", isDirectory: true).path
    }

    static let dpiChoices = [0, 600, 300, 200, 150, 100, 72]

    var folderURL: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }

    /// Numérotation des pages appliquée aux noms de fichiers.
    var pageNumbering: PageNumbering {
        PageNumbering(enabled: addPageNumber, separator: pageSeparator, digits: pageDigits)
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = c.value(.enabled, default: true)
        quality = c.value(.quality, default: 85)
        dpi = c.value(.dpi, default: 0)
        progressive = c.value(.progressive, default: false)
        grayscale = c.value(.grayscale, default: false)
        sameNameAsDocument = c.value(.sameNameAsDocument, default: true)
        baseName = c.value(.baseName, default: "Image")
        addDocumentNumber = c.value(.addDocumentNumber, default: false)
        addPageNumber = c.value(.addPageNumber, default: true)
        pageSeparator = c.value(.pageSeparator, default: "_Page_")
        pageDigits = min(6, max(1, c.value(.pageDigits, default: 3)))
        subfolderPerDocument = c.value(.subfolderPerDocument, default: false)
        folderPath = c.value(.folderPath, default: JPGSettings.defaultFolder)
    }
}

// MARK: - Emplacements par défaut

enum DefaultLocations {
    /// ~/Documents/ScanDuo
    static var documentsRoot: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
        return documents.appendingPathComponent("ScanDuo", isDirectory: true)
    }

    /// ~/Library/Application Support/ScanDuo
    static var applicationSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let url = base.appendingPathComponent("ScanDuo", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Dossier temporaire des numérisations en cours d'édition.
    static var sessionsRoot: URL {
        let url = applicationSupport.appendingPathComponent("Sessions", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
