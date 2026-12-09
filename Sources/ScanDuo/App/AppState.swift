import Foundation
import AppKit
import Combine

/// Rubriques de la barre latérale.
enum SidebarItem: Hashable {
    case dashboard
    case documents
    case archives
    case folders
    case folder(UUID)
    case history
}

/// État central de l'application : enchaîne numérisation, traitement, édition et enregistrement.
@MainActor
final class AppState: ObservableObject {
    let settings: SettingsStore
    let library: LibraryStore
    let scanner: ScannerManager
    let windows: WindowCoordinator

    /// Numérisation en cours d'édition (nil si aucune).
    @Published var session: ScanSession?
    /// Traitement des pages après acquisition (luminosité, pages blanches…).
    @Published private(set) var isProcessing = false
    @Published private(set) var isExporting = false
    @Published private(set) var exportProgress: Double = 0
    @Published private(set) var exportMessage = ""
    /// Fichiers en cours d'écriture pendant l'enregistrement (nil le reste du temps).
    @Published private(set) var exportPlan: (pdf: [URL], jpg: [URL])?
    /// Avertissements de la dernière numérisation (affichés dans la fenêtre d'édition).
    @Published var scanNotices: [String] = []

    // Navigation de la fenêtre principale.
    @Published var sidebarSelection: SidebarItem? = .dashboard
    @Published var searchText = ""
    /// Dernier document enregistré, mis en évidence dans la bibliothèque.
    @Published var lastSavedDocumentID: UUID?

    private var cancellables = Set<AnyCancellable>()

    convenience init() {
        self.init(settings: SettingsStore(), library: LibraryStore())
        cleanOrphanSessions()
    }

    /// Initialiseur avec préférences et bibliothèque fournies (utilisé par les tests automatiques).
    init(settings: SettingsStore, library: LibraryStore) {
        self.settings = settings
        self.library = library
        scanner = ScannerManager()
        windows = WindowCoordinator()
        windows.appState = self

        // Bouton Start du scanner : écouté tant que l'option est activée et qu'un DR-C225 est branché.
        scanner.button.onStartPressed = { [weak self] in
            self?.scannerStartButtonPressed()
        }
        Publishers.CombineLatest(
            settings.$input.map(\.startWithScannerButton).removeDuplicates(),
            scanner.$environment.map(\.connectedProductID).removeDuplicates()
        )
        .sink { [weak self] enabled, productID in
            self?.scanner.button.configure(enabled: enabled, productID: productID)
        }
        .store(in: &cancellables)
    }

    /// true pendant toute opération qui occupe le scanner ou le disque.
    var isBusy: Bool { scanner.isScanning || isProcessing || isExporting }

    /// Scanner qui sera utilisé pour la prochaine numérisation.
    var selectedDevice: ScannerDevice? {
        scanner.preferredDevice(savedID: settings.input.scannerID)
    }

    // MARK: - Nouvelle numérisation

    /// Lance la numérisation d'un nouveau document avec les réglages courants.
    func startScan() {
        Task { await performNewScan() }
    }

    /// Appui sur le bouton Start du scanner : même effet que le bouton « Numériser » des réglages,
    /// avec les réglages mémorisés.
    private func scannerStartButtonPressed() {
        guard settings.input.startWithScannerButton, !isBusy else { return }
        // Un message attend déjà une réponse : un nouvel appui n'en empile pas un second.
        guard NSApp.modalWindow == nil else { return }
        // Les messages et la progression doivent être visibles : ScanDuo passe au premier plan.
        if NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
            NSApp.activate(ignoringOtherApps: true)
        } else {
            windows.showMainWindow()
        }
        startScan()
    }

    private func performNewScan() async {
        if session != nil {
            windows.showEditor()
            Dialogs.info("Un document est déjà en cours d'édition",
                         "Enregistrez-le ou fermez-le avant de lancer une nouvelle numérisation.")
            return
        }
        guard !isBusy else { return }
        guard settings.pdf.enabled || settings.jpg.enabled else {
            Dialogs.error("Aucune sortie activée",
                          "Les sorties PDF et JPG sont toutes deux désactivées. Activez au moins l'une d'elles dans les réglages du scanner.")
            return
        }
        guard let device = selectedDevice else {
            Dialogs.error("Aucun scanner disponible", noScannerExplanation)
            return
        }

        let input = settings.input
        let directory = DefaultLocations.sessionsRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let newSession = ScanSession(directory: directory, inputSettings: input, device: device,
                                     naming: settings.nextNaming())
        scanNotices = []

        do {
            let acquired = try await acquirePages(device: device, input: input, maxImages: nil,
                                                  directory: directory, skipBlankPages: input.skipBlankPages)
            guard !acquired.pages.isEmpty else {
                newSession.deleteFiles()
                recordHistory(outcome: .cancelled, device: device, input: input, pageCount: 0,
                              message: "Toutes les pages ont été détectées comme blanches.")
                Dialogs.info("Aucune page conservée",
                             "Toutes les pages numérisées ont été détectées comme blanches. Diminuez la sensibilité ou désactivez la détection des pages blanches dans les réglages.")
                return
            }
            newSession.pages = acquired.pages
            scanNotices = acquired.notices
            session = newSession

            if settings.editAfterScan {
                // Édition après numérisation : la fenêtre de prévisualisation s'ouvre automatiquement.
                windows.showEditor()
            } else {
                let saved = await saveSession()
                if !saved { windows.showEditor() }
            }
        } catch {
            newSession.deleteFiles()
            let scanError = error as? ScanError
            recordHistory(outcome: scanError == .cancelled ? .cancelled : .failed, device: device, input: input,
                          pageCount: 0, message: error.localizedDescription)
            if scanError != .cancelled {
                Dialogs.error("La numérisation a échoué", error.localizedDescription)
            }
        }
    }

    private var noScannerExplanation: String {
        let environment = scanner.environment
        if !environment.canonDriverInstalled {
            return "Le pilote TWAIN Canon du DR-C225 II n'est pas installé. Téléchargez le « TWAIN Driver for Mac » sur le site Canon, installez-le, redémarrez le Mac puis relancez ScanDuo."
        }
        if !environment.rosettaAvailable {
            return ScanError.rosettaMissing.errorDescription ?? ""
        }
        if !environment.bridgePresent {
            return ScanError.bridgeMissing.errorDescription ?? ""
        }
        return "Aucun scanner n'a été trouvé. Branchez et allumez le scanner, puis cliquez sur « Actualiser » dans les réglages du scanner."
    }

    // MARK: - Acquisition et traitement

    private struct AcquiredPages {
        var pages: [ScannedPage] = []
        var notices: [String] = []
    }

    /// Numérise puis traite les images : corrections logicielles et détection des pages blanches.
    private func acquirePages(device: ScannerDevice, input: InputSettings, maxImages: Int?,
                              directory: URL, skipBlankPages: Bool) async throws -> AcquiredPages {
        let job = ScanJob(settings: input, maxImages: maxImages, outputDirectory: directory)
        let outcome = try await scanner.scan(device: device, job: job)

        isProcessing = true
        defer { isProcessing = false }

        // Luminosité et contraste : appliqués par l'application si le pilote ne les a pas pris en charge.
        let brightness = outcome.driverAppliedBrightness ? 0 : input.brightness
        let contrast = outcome.driverAppliedContrast ? 0 : input.contrast
        let rawPages = outcome.pages
        let sensitivity = input.blankSensitivity

        let processed = await Task.detached(priority: .userInitiated) {
            PageProcessor.process(rawPages, brightness: brightness, contrast: contrast,
                                  skipBlankPages: skipBlankPages, blankSensitivity: sensitivity)
        }.value

        var result = AcquiredPages()
        result.notices = outcome.warnings
        if processed.blankCount > 0 {
            result.notices.append(processed.blankCount == 1
                ? "1 page blanche a été ignorée."
                : "\(processed.blankCount) pages blanches ont été ignorées.")
        }
        result.pages = processed.pages.map {
            ScannedPage(imageURL: $0.url, pixelWidth: $0.width, pixelHeight: $0.height, dpi: $0.dpi > 0 ? $0.dpi : input.dpi)
        }
        return result
    }

    // MARK: - Rescanner une page

    /// Rescanne une seule page et remplace son image, sans toucher aux autres pages ni à leur ordre.
    /// Les réglages de la numérisation initiale sont réutilisés.
    /// - Parameter alsoReplaceNextPage: en recto verso, remplace aussi la page suivante par le verso de la feuille.
    @discardableResult
    func rescanPage(_ pageID: UUID, alsoReplaceNextPage: Bool) async -> Bool {
        guard let session, let index = session.index(of: pageID), !isBusy else { return false }
        let replaceNext = alsoReplaceNextPage && index + 1 < session.pages.count

        var input = session.inputSettings
        input.duplex = replaceNext
        let wanted = replaceNext ? 2 : 1

        do {
            // La détection des pages blanches est suspendue : la page rescannée est toujours conservée.
            let acquired = try await acquirePages(device: session.device, input: input, maxImages: wanted,
                                                  directory: session.directory, skipBlankPages: false)
            guard let first = acquired.pages.first else { throw ScanError.noPages }
            // La session a pu être fermée pendant la numérisation.
            guard self.session === session, let currentIndex = session.index(of: pageID) else {
                for page in acquired.pages {
                    try? FileManager.default.removeItem(at: page.imageURL)
                }
                return false
            }
            session.pages[currentIndex].replaceImage(with: first.imageURL, pixelWidth: first.pixelWidth,
                                                     pixelHeight: first.pixelHeight, dpi: first.dpi)
            var used = 1
            if replaceNext, acquired.pages.count > 1, currentIndex + 1 < session.pages.count {
                let second = acquired.pages[1]
                session.pages[currentIndex + 1].replaceImage(with: second.imageURL, pixelWidth: second.pixelWidth,
                                                             pixelHeight: second.pixelHeight, dpi: second.dpi)
                used = 2
            }
            // Images en trop (feuille supplémentaire restée dans le chargeur) : elles ne sont pas conservées.
            for extra in acquired.pages.dropFirst(used) {
                try? FileManager.default.removeItem(at: extra.imageURL)
            }
            session.objectWillChange.send()
            return true
        } catch {
            if (error as? ScanError) != .cancelled {
                Dialogs.error("Le rescannage a échoué", error.localizedDescription)
            }
            return false
        }
    }

    /// Numérise des feuilles supplémentaires et les ajoute à la fin du document en cours d'édition.
    @discardableResult
    func appendPages() async -> Bool {
        guard let session, !isBusy else { return false }
        do {
            let input = session.inputSettings
            let acquired = try await acquirePages(device: session.device, input: input, maxImages: nil,
                                                  directory: session.directory, skipBlankPages: input.skipBlankPages)
            guard self.session === session else { return false }
            session.pages.append(contentsOf: acquired.pages)
            scanNotices = acquired.notices
            return !acquired.pages.isEmpty
        } catch {
            if (error as? ScanError) != .cancelled {
                Dialogs.error("L'ajout de pages a échoué", error.localizedDescription)
            }
            return false
        }
    }

    // MARK: - Enregistrement (double sortie PDF + JPG)

    /// Demande d'export correspondant à l'état actuel de la session.
    func exportRequest(for session: ScanSession) -> ExportRequest {
        ExportRequest(
            pages: session.pages.map { ExportPageInput(url: $0.imageURL, rotation: $0.rotation, dpi: $0.dpi) },
            title: FileNaming.sanitize(session.title),
            jpgBaseName: FileNaming.sanitize(session.jpgBaseName),
            pdf: settings.pdf,
            jpg: settings.jpg
        )
    }

    /// Enregistre le document : génère le PDF et les JPG en une seule passe, puis l'ajoute à la bibliothèque.
    @discardableResult
    func saveSession() async -> Bool {
        guard let session, !isBusy else { return false }
        let request = exportRequest(for: session)

        exportPlan = ExportService.plannedFiles(for: request)
        isExporting = true
        exportProgress = 0
        exportMessage = "Préparation…"
        defer {
            isExporting = false
            exportMessage = ""
            exportPlan = nil
        }

        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try ExportService.export(request) { fraction, message in
                    Task { @MainActor [weak self] in
                        self?.exportProgress = fraction
                        self?.exportMessage = message
                    }
                }
            }.value

            var document = LibraryDocument(title: request.title)
            document.pdfPaths = result.pdfURLs.map(\.path)
            document.jpgPaths = result.jpgURLs.map(\.path)
            document.pageCount = result.pageCount
            document.ocrText = result.ocrText
            document.scannerName = session.device.name
            document.dpi = session.inputSettings.dpi
            document.colorMode = session.inputSettings.colorMode.shortLabel
            library.add(document)

            if let number = session.naming.number, session.keepsAutomaticNumber {
                settings.commitDocumentNumber(number, base: session.naming.counterBase)
            }
            recordHistory(outcome: .saved, device: session.device, input: session.inputSettings,
                          pageCount: result.pageCount, documentTitle: document.title, documentID: document.id)

            lastSavedDocumentID = document.id
            session.deleteFiles()
            self.session = nil
            scanNotices = []
            windows.closeEditor()
            library.saveNow()
            return true
        } catch {
            Dialogs.error("L'enregistrement a échoué", error.localizedDescription)
            return false
        }
    }

    /// Abandonne le document en cours d'édition sans l'enregistrer.
    func discardSession() {
        guard let session else { return }
        recordHistory(outcome: .cancelled, device: session.device, input: session.inputSettings,
                      pageCount: session.pages.count, message: "Document fermé sans enregistrement.")
        session.deleteFiles()
        self.session = nil
        scanNotices = []
        windows.closeEditor()
    }

    // MARK: - Historique et entretien

    private func recordHistory(outcome: ScanHistoryEntry.Outcome, device: ScannerDevice, input: InputSettings,
                               pageCount: Int, documentTitle: String = "", documentID: UUID? = nil, message: String = "") {
        var entry = ScanHistoryEntry()
        entry.scannerName = device.name
        entry.pageCount = pageCount
        entry.duplex = input.duplex
        entry.dpi = input.dpi
        entry.colorMode = input.colorMode.shortLabel
        entry.outcome = outcome
        entry.documentTitle = documentTitle
        entry.documentID = documentID
        entry.message = message
        library.addHistory(entry)
    }

    /// Supprime les dossiers de sessions abandonnées lors d'un précédent lancement.
    private func cleanOrphanSessions() {
        let root = DefaultLocations.sessionsRoot
        let contents = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for url in contents {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Ouvre la rubrique de la bibliothèque contenant le document indiqué.
    func reveal(documentID: UUID) {
        guard let document = library.document(withID: documentID) else { return }
        searchText = ""
        sidebarSelection = document.isArchived ? .archives : .documents
        lastSavedDocumentID = documentID
        windows.showMainWindow()
    }
}

// MARK: - Traitement des pages hors du fil principal

struct ProcessedPages: Sendable {
    var pages: [RawScannedPage] = []
    var blankCount = 0
}

enum PageProcessor {
    /// Applique les corrections logicielles et écarte les pages blanches.
    static func process(_ rawPages: [RawScannedPage], brightness: Double, contrast: Double,
                        skipBlankPages: Bool, blankSensitivity: Double) -> ProcessedPages {
        var result = ProcessedPages()
        let needsAdjustment = abs(brightness) > 0.01 || abs(contrast) > 0.01

        for raw in rawPages {
            autoreleasepool {
                var page = raw
                // Complète les informations manquantes à partir du fichier.
                if page.width <= 0 || page.height <= 0 || page.dpi <= 0, let info = ImageProcessing.imageInfo(at: raw.url) {
                    page = RawScannedPage(url: raw.url, width: info.width, height: info.height,
                                          dpi: info.dpi > 0 ? info.dpi : raw.dpi)
                }
                guard needsAdjustment || skipBlankPages else {
                    result.pages.append(page)
                    return
                }
                guard let image = ImageProcessing.loadImage(at: raw.url) else {
                    result.pages.append(page)
                    return
                }
                if skipBlankPages, ImageProcessing.isBlank(image, sensitivity: blankSensitivity) {
                    try? FileManager.default.removeItem(at: raw.url)
                    result.blankCount += 1
                    return
                }
                if needsAdjustment, let adjusted = ImageProcessing.adjusted(image, brightness: brightness, contrast: contrast) {
                    let adjustedURL = raw.url.deletingPathExtension().appendingPathExtension("corrige.tiff")
                    if ImageProcessing.writeTIFF(adjusted, to: adjustedURL, dpi: page.dpi) {
                        try? FileManager.default.removeItem(at: raw.url)
                        page = RawScannedPage(url: adjustedURL, width: adjusted.width, height: adjusted.height, dpi: page.dpi)
                    }
                }
                result.pages.append(page)
            }
        }
        return result
    }
}
