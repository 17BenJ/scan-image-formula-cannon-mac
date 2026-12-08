import Foundation
import AppKit

/// Page numérisée, en cours d'édition.
@MainActor
final class ScannedPage: ObservableObject, Identifiable {
    nonisolated let id = UUID()
    /// Image d'origine sur le disque (sans perte), dans le dossier de la session.
    @Published private(set) var imageURL: URL
    /// Rotation en quarts de tour dans le sens horaire (0 à 3), appliquée à l'enregistrement.
    @Published private(set) var rotation: Int = 0
    @Published private(set) var thumbnail: NSImage?
    @Published private(set) var pixelWidth: Int
    @Published private(set) var pixelHeight: Int
    @Published private(set) var dpi: Int
    /// Incrémenté à chaque modification de l'image, pour rafraîchir les aperçus.
    @Published private(set) var revision = 0

    init(imageURL: URL, pixelWidth: Int, pixelHeight: Int, dpi: Int) {
        self.imageURL = imageURL
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.dpi = dpi
        refreshThumbnail()
    }

    /// Dimensions affichées, rotation comprise.
    var displayPixelSize: CGSize {
        rotation % 2 == 0
            ? CGSize(width: pixelWidth, height: pixelHeight)
            : CGSize(width: pixelHeight, height: pixelWidth)
    }

    func rotate(clockwise: Bool) {
        rotation = (rotation + (clockwise ? 1 : 3)) % 4
        revision += 1
        refreshThumbnail()
    }

    /// Remplace l'image de la page (rescannage) sans changer son identité ni sa position.
    func replaceImage(with url: URL, pixelWidth: Int, pixelHeight: Int, dpi: Int) {
        let previous = imageURL
        imageURL = url
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.dpi = dpi
        rotation = 0
        revision += 1
        refreshThumbnail()
        if previous != url {
            try? FileManager.default.removeItem(at: previous)
        }
    }

    private func refreshThumbnail() {
        thumbnail = ImageProcessing.thumbnail(at: imageURL, maxPixelSize: 480, quarterTurns: rotation)
    }

    /// Aperçu en grande taille pour la visionneuse.
    func previewImage(maxPixelSize: Int = 2400) -> NSImage? {
        ImageProcessing.thumbnail(at: imageURL, maxPixelSize: maxPixelSize, quarterTurns: rotation)
    }
}

/// Numérisation en cours d'édition, avant l'enregistrement définitif.
@MainActor
final class ScanSession: ObservableObject, Identifiable {
    nonisolated let id = UUID()
    let createdAt = Date()
    /// Dossier temporaire contenant les images de la session.
    let directory: URL
    /// Réglages utilisés pour la numérisation initiale ; réutilisés pour rescanner une page.
    let inputSettings: InputSettings
    let device: ScannerDevice
    /// Noms attribués automatiquement à ce document au moment de la numérisation.
    let naming: DocumentNaming

    @Published var pages: [ScannedPage] = []

    /// Titre du document = nom du PDF sans extension.
    @Published var title: String {
        didSet {
            if jpgNameLinked, jpgBaseName != title { jpgBaseName = title }
        }
    }

    /// Nom des fichiers JPG, avant le numéro de page. Suit automatiquement le titre tant que `jpgNameLinked` est vrai.
    @Published var jpgBaseName: String

    /// Lorsque vrai, modifier le titre du document met à jour le nom des JPG.
    @Published var jpgNameLinked: Bool {
        didSet {
            if jpgNameLinked, jpgBaseName != title { jpgBaseName = title }
        }
    }

    init(directory: URL, inputSettings: InputSettings, device: ScannerDevice, naming: DocumentNaming) {
        self.directory = directory
        self.inputSettings = inputSettings
        self.device = device
        self.naming = naming
        self.title = naming.title
        self.jpgBaseName = naming.jpgLinked ? naming.title : naming.jpgBaseName
        self.jpgNameLinked = naming.jpgLinked
    }

    /// true si le numéro de document attribué figure encore dans le nom du PDF ou des images
    /// (il est alors mémorisé pour que le document suivant reçoive le numéro suivant).
    var keepsAutomaticNumber: Bool {
        guard naming.number != nil else { return false }
        if naming.titleHasNumber, title.hasPrefix(naming.title) { return true }
        if naming.jpgHasNumber, jpgBaseName.hasPrefix(naming.jpgBaseName) { return true }
        return false
    }

    func page(withID id: UUID) -> ScannedPage? {
        pages.first { $0.id == id }
    }

    func index(of id: UUID) -> Int? {
        pages.firstIndex { $0.id == id }
    }

    func removePages(_ ids: Set<UUID>) {
        let removed = pages.filter { ids.contains($0.id) }
        pages.removeAll { ids.contains($0.id) }
        for page in removed {
            try? FileManager.default.removeItem(at: page.imageURL)
        }
    }

    /// Déplace une page juste avant la page cible (glisser-déposer).
    func movePage(_ id: UUID, before targetID: UUID) {
        guard id != targetID, let from = index(of: id) else { return }
        let page = pages.remove(at: from)
        let to = index(of: targetID) ?? pages.count
        pages.insert(page, at: to)
    }

    /// Déplace une page à la position de la page cible : si elle vient d'avant, elle se place après la cible ;
    /// si elle vient d'après, elle se place avant. C'est le comportement naturel d'un glisser-déposer dans une grille.
    func movePage(_ id: UUID, onto targetID: UUID) {
        guard id != targetID, let from = index(of: id), let target = index(of: targetID) else { return }
        let page = pages.remove(at: from)
        pages.insert(page, at: target)
    }

    func movePageToEnd(_ id: UUID) {
        guard let from = index(of: id) else { return }
        let page = pages.remove(at: from)
        pages.append(page)
    }

    /// Décale une page d'un cran vers le début (-1) ou la fin (+1).
    func shiftPage(_ id: UUID, by offset: Int) {
        guard let from = index(of: id) else { return }
        let to = from + offset
        guard to >= 0, to < pages.count else { return }
        pages.swapAt(from, to)
    }

    /// Supprime le dossier temporaire de la session.
    func deleteFiles() {
        try? FileManager.default.removeItem(at: directory)
    }
}
