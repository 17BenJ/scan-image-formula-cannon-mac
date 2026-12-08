import Foundation

/// Scanner utilisable par l'application.
struct ScannerDevice: Identifiable, Hashable, Codable {
    enum Kind: String, Codable {
        /// Pilote TWAIN (cas du Canon imageFORMULA DR-C225 II).
        case twain
        /// Scanner reconnu par macOS (ImageCaptureCore / AirScan).
        case imageCapture
    }

    /// Identifiant stable : « twain:<nom de la source> » ou « ica:<identifiant macOS> ».
    let id: String
    let name: String
    let kind: Kind

    var kindLabel: String {
        switch kind {
        case .twain: return "TWAIN"
        case .imageCapture: return "macOS"
        }
    }

    static func twain(sourceName: String) -> ScannerDevice {
        ScannerDevice(id: "twain:\(sourceName)", name: sourceName, kind: .twain)
    }
}

/// Image brute produite par le scanner, avant tout traitement.
struct RawScannedPage {
    let url: URL
    let width: Int
    let height: Int
    let dpi: Int
}

/// Demande de numérisation.
struct ScanJob {
    var settings: InputSettings
    /// Nombre maximal d'images à acquérir (nil = tout le chargeur).
    var maxImages: Int?
    /// Dossier où déposer les images brutes.
    var outputDirectory: URL
}

enum ScanProgress {
    case message(String)
    case page(RawScannedPage)
    case warning(String)
    /// Ligne du journal des échanges avec le pilote (réglage demandé, réponse, valeur en vigueur).
    case journal(String)
}

struct ScanOutcome {
    var pages: [RawScannedPage] = []
    /// true si le pilote a appliqué lui-même la luminosité (sinon l'application la corrige).
    var driverAppliedBrightness = false
    /// true si le pilote a appliqué lui-même le contraste.
    var driverAppliedContrast = false
    var warnings: [String] = []
}

enum ScanError: LocalizedError, Equatable {
    case noScannerSelected
    case bridgeMissing
    case rosettaMissing
    case driverMissing
    case scannerNotConnected
    case noPaper
    case paperJam
    case doubleFeed
    case cancelled
    case noPages
    case busy
    case driver(String)

    var errorDescription: String? {
        switch self {
        case .noScannerSelected:
            return "Aucun scanner n'est sélectionné. Choisissez un scanner dans les réglages."
        case .bridgeMissing:
            return "Le module de communication TWAIN (TwainBridge) est introuvable dans l'application. Réinstallez ScanDuo."
        case .rosettaMissing:
            return "Le pilote Canon est un logiciel Intel : sur un Mac Apple Silicon, il nécessite Rosetta 2. Installez-le avec la commande « softwareupdate --install-rosetta --agree-to-license » dans le Terminal, puis relancez ScanDuo."
        case .driverMissing:
            return "Le pilote TWAIN du scanner n'est pas installé. Installez le « TWAIN Driver for Mac » fourni par Canon pour le DR-C225 II, puis redémarrez le Mac."
        case .scannerNotConnected:
            return "Le scanner ne répond pas. Vérifiez qu'il est allumé, que son bac est ouvert et que le câble USB est branché."
        case .noPaper:
            return "Le chargeur est vide. Placez les feuilles dans le scanner puis relancez la numérisation."
        case .paperJam:
            return "Bourrage papier. Ouvrez le scanner, retirez les feuilles coincées puis relancez la numérisation."
        case .doubleFeed:
            return "Double alimentation détectée : plusieurs feuilles sont passées en même temps. Replacez les feuilles et relancez."
        case .cancelled:
            return "Numérisation annulée."
        case .noPages:
            return "Aucune page n'a été numérisée."
        case .busy:
            return "Une numérisation est déjà en cours."
        case .driver(let message):
            return message
        }
    }
}

/// Interface commune aux modes de communication avec un scanner.
@MainActor
protocol ScannerBackend: AnyObject {
    /// Scanners actuellement disponibles par ce mode de communication.
    func availableDevices() async -> [ScannerDevice]
    /// Lance une numérisation réelle. Ne produit jamais d'image factice : échoue si le scanner est inaccessible.
    func scan(device: ScannerDevice, job: ScanJob, progress: @escaping (ScanProgress) -> Void) async throws -> ScanOutcome
    /// Interrompt la numérisation en cours.
    func cancel()
}
