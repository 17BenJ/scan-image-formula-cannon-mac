import Foundation
import Combine

/// État de l'installation nécessaire au Canon DR-C225 II.
struct ScannerEnvironment: Equatable {
    /// Le module TwainBridge est présent dans l'application.
    var bridgePresent = false
    /// Le pilote TWAIN Canon (DRC225.ds) est installé.
    var canonDriverInstalled = false
    /// Rosetta 2 est disponible (ou inutile sur un Mac Intel).
    var rosettaAvailable = false
    /// Ce Mac est un Apple Silicon.
    var isAppleSilicon = false
    /// Un DR-C225 / DR-C225 II est branché en USB.
    var canonScannerConnected = false
    /// Nom USB du scanner Canon branché, s'il y en a un.
    var connectedScannerName: String?
    /// Identifiant USB (produit) du DR-C225 branché, nil s'il n'y en a pas.
    var connectedProductID: Int?

    /// Tout est prêt pour numériser avec le Canon.
    var isReadyForCanon: Bool {
        bridgePresent && canonDriverInstalled && rosettaAvailable && canonScannerConnected
    }
}

/// Point d'entrée unique pour la découverte des scanners et la numérisation.
@MainActor
final class ScannerManager: ObservableObject {
    @Published private(set) var devices: [ScannerDevice] = []
    @Published private(set) var isRefreshing = false
    @Published private(set) var isScanning = false
    @Published private(set) var statusMessage = ""
    @Published private(set) var pagesAcquired = 0
    @Published private(set) var environment = ScannerEnvironment()

    /// Journal des échanges avec le pilote lors de la dernière numérisation (joint au diagnostic).
    @Published private(set) var lastScanJournal: [String] = []
    private(set) var lastScanDate: Date?

    let twain = TwainBackend()
    let imageCapture = ImageCaptureBackend()
    let usb = USBMonitor()
    /// Écoute du bouton Start du scanner.
    let button = ScannerButtonWatcher()

    private var refreshPending = false

    init() {
        usb.onChange = { [weak self] in
            guard let self else { return }
            self.updateEnvironment()
            Task { await self.refreshDevices() }
        }
        imageCapture.onDevicesChanged = { [weak self] in
            Task { await self?.refreshDevices() }
        }
    }

    /// Démarre la surveillance USB et la découverte des scanners.
    func start() {
        usb.start()
        imageCapture.start()
        updateEnvironment()
        Task { await refreshDevices() }
    }

    func updateEnvironment() {
        var updated = ScannerEnvironment()
        updated.bridgePresent = TwainBackend.bridgeURL != nil
        updated.canonDriverInstalled = TwainBackend.isCanonDriverInstalled
        updated.rosettaAvailable = TwainBackend.isRosettaAvailable
        updated.isAppleSilicon = TwainBackend.isAppleSilicon
        updated.canonScannerConnected = usb.isDRC225Connected
        updated.connectedScannerName = usb.canonScanners.first?.name
        updated.connectedProductID = usb.isDRC225Connected ? USBMonitor.drC225ProductID : nil
        if updated != environment { environment = updated }
    }

    /// Actualise la liste des scanners (sources TWAIN installées + scanners reconnus par macOS).
    func refreshDevices() async {
        guard !isScanning else { return }
        if isRefreshing {
            refreshPending = true
            return
        }
        isRefreshing = true
        updateEnvironment()
        var found: [ScannerDevice] = []
        if environment.bridgePresent && environment.rosettaAvailable {
            found += await twain.availableDevices()
        }
        found += await imageCapture.availableDevices()
        if found != devices { devices = found }
        isRefreshing = false
        if refreshPending {
            refreshPending = false
            await refreshDevices()
        }
    }

    func device(withID id: String?) -> ScannerDevice? {
        guard let id else { return nil }
        return devices.first { $0.id == id }
    }

    /// Scanner à utiliser : celui mémorisé s'il est disponible, sinon le Canon, sinon le premier trouvé.
    func preferredDevice(savedID: String?) -> ScannerDevice? {
        if let saved = device(withID: savedID) { return saved }
        if let canon = devices.first(where: { $0.kind == .twain && $0.name.localizedCaseInsensitiveContains("DR-C225") }) {
            return canon
        }
        return devices.first
    }

    private func backend(for device: ScannerDevice) -> ScannerBackend {
        switch device.kind {
        case .twain: return twain
        case .imageCapture: return imageCapture
        }
    }

    /// Lance une numérisation réelle sur le scanner indiqué.
    func scan(device: ScannerDevice, job: ScanJob) async throws -> ScanOutcome {
        guard !isScanning else { throw ScanError.busy }
        if device.kind == .twain {
            guard environment.bridgePresent else { throw ScanError.bridgeMissing }
            guard environment.rosettaAvailable else { throw ScanError.rosettaMissing }
        }
        isScanning = true
        pagesAcquired = 0
        statusMessage = "Connexion au scanner…"
        var journal: [String] = []
        // Le pilote a besoin d'un accès exclusif au scanner : l'écoute du bouton Start est suspendue.
        await button.suspend()
        defer {
            isScanning = false
            statusMessage = ""
            lastScanJournal = journal
            lastScanDate = Date()
            button.resume()
        }
        return try await backend(for: device).scan(device: device, job: job) { [weak self] progress in
            guard let self else { return }
            switch progress {
            case .message(let message):
                self.statusMessage = message
            case .page(let page):
                self.pagesAcquired += 1
                self.statusMessage = self.pagesAcquired == 1
                    ? "1 image reçue du scanner…"
                    : "\(self.pagesAcquired) images reçues du scanner…"
                journal.append("Image \(self.pagesAcquired) : \(page.width) × \(page.height) px à \(page.dpi) ppp")
            case .warning(let message):
                journal.append("AVERTISSEMENT : \(message)")
            case .journal(let line):
                journal.append(line)
            }
        }
    }

    /// État de l'écoute du bouton Start, en clair.
    var buttonStateDescription: String {
        switch button.state {
        case .disabled: return "désactivée dans les réglages"
        case .waitingForScanner: return "en attente du scanner (non branché)"
        case .starting: return "démarrage"
        case .paused: return "suspendue pendant l'utilisation du scanner"
        case .listening: return "active"
        case .unavailable(let reason): return "impossible — \(reason)"
        }
    }

    func cancelScan() {
        guard isScanning else { return }
        statusMessage = "Annulation…"
        twain.cancel()
        imageCapture.cancel()
    }

    /// Rapport de diagnostic complet, à transmettre en cas de difficulté.
    func diagnosticReport(for device: ScannerDevice?) async -> String {
        updateEnvironment()
        var lines: [String] = []
        lines.append("=== Diagnostic ScanDuo ===")
        lines.append("Date : \(Date().formatted(date: .abbreviated, time: .standard))")
        lines.append("macOS : \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("Processeur : \(environment.isAppleSilicon ? "Apple Silicon (arm64)" : "Intel (x86_64)")")
        lines.append("Rosetta 2 : \(environment.isAppleSilicon ? (environment.rosettaAvailable ? "installé" : "ABSENT") : "inutile sur Intel")")
        lines.append("Module TwainBridge : \(TwainBackend.bridgeURL?.path ?? "ABSENT")")
        lines.append("Pilote Canon DRC225.ds : \(environment.canonDriverInstalled ? "installé" : "ABSENT (\(TwainBackend.canonDataSourcePath))")")
        let dataSources = (try? FileManager.default.contentsOfDirectory(atPath: TwainBackend.dataSourcesDirectory)) ?? []
        lines.append("Sources TWAIN installées : \(dataSources.isEmpty ? "aucune" : dataSources.joined(separator: ", "))")
        if usb.canonScanners.isEmpty {
            lines.append("USB : aucun scanner Canon Electronics détecté")
        } else {
            for scanner in usb.canonScanners {
                lines.append(String(format: "USB : %@ (%04x:%04x)", scanner.name, scanner.vendorID, scanner.productID))
            }
        }
        lines.append("Scanners proposés par l'application : \(devices.isEmpty ? "aucun" : devices.map { "\($0.name) [\($0.kindLabel)]" }.joined(separator: ", "))")
        lines.append("")
        lines.append("=== Journal de la dernière numérisation ===")
        if lastScanJournal.isEmpty {
            lines.append("Aucune numérisation depuis le lancement de ScanDuo. Numérisez une fois puis relancez ce diagnostic pour obtenir le journal.")
        } else {
            if let lastScanDate {
                lines.append("Numérisation du \(lastScanDate.formatted(date: .abbreviated, time: .standard))")
            }
            lines.append(contentsOf: lastScanJournal)
        }

        // Le pilote et la lecture du panneau exigent chacun un accès exclusif : l'écoute du bouton est suspendue.
        let buttonStateBefore = buttonStateDescription
        await button.suspend()
        defer { button.resume() }

        lines.append("")
        lines.append("=== Bouton Start du scanner ===")
        lines.append("Module d'écoute : \(ScannerButtonWatcher.helperURL?.path ?? "ABSENT")")
        lines.append("État de l'écoute avant le diagnostic : \(buttonStateBefore)")
        lines.append("Appuis reçus depuis le lancement : \(button.pressCount)")
        if let lastError = button.lastHelperError {
            lines.append("Dernière erreur du module d'écoute : \(lastError)")
        }
        if let productID = environment.connectedProductID {
            let reading = await ScannerButtonWatcher.probe(productID: productID)
            lines.append("Lecture du panneau de commande : \(reading)")
        } else {
            lines.append("Lecture du panneau de commande : non effectuée (aucun DR-C225 branché)")
        }

        lines.append("")
        lines.append("=== Rapport du module TWAIN ===")
        if environment.bridgePresent && environment.rosettaAvailable {
            let source = device?.kind == .twain ? device?.name : nil
            lines.append(await twain.diagnosticReport(sourceName: source))
        } else {
            lines.append("Non exécuté (module absent ou Rosetta manquant).")
        }
        return lines.joined(separator: "\n")
    }
}
