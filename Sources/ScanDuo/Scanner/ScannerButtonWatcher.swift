import Foundation

/// Écoute du bouton « Start » du scanner Canon DR-C225 / DR-C225 II.
///
/// Le pilote TWAIN ne transmet pas l'appui sur ce bouton. Un petit programme embarqué dans
/// l'application (Contents/MacOS/ScanDuoPanel) interroge donc le panneau de commande du scanner
/// en USB et signale chaque appui.
///
/// Le pilote Canon exige un accès exclusif au scanner : l'écoute est suspendue avant chaque
/// numérisation (`suspend()`), puis reprise ensuite (`resume()`).
@MainActor
final class ScannerButtonWatcher: ObservableObject {
    enum State: Equatable {
        /// Option désactivée dans les réglages.
        case disabled
        /// Option activée, mais aucun DR-C225 n'est branché.
        case waitingForScanner
        /// Le programme d'écoute démarre.
        case starting
        /// Écoute suspendue pendant que le pilote utilise le scanner.
        case paused
        /// À l'écoute : un appui sur Start lance la numérisation.
        case listening
        /// Écoute impossible ; le texte en donne la raison.
        case unavailable(String)
    }

    @Published private(set) var state: State = .disabled
    /// Nombre d'appuis reçus depuis le lancement (affiché dans les réglages pour vérifier le bouton).
    @Published private(set) var pressCount = 0

    /// Dernière erreur renvoyée par le programme d'écoute, telle quelle (pour le rapport de diagnostic).
    private(set) var lastHelperError: String?

    /// Appelé à chaque appui sur le bouton Start.
    var onStartPressed: (() -> Void)?

    private var enabled = false
    private var productID: Int?
    private var suspendCount = 0
    private var process: Process?
    private var retryTimer: Timer?
    /// Continuations en attente de l'arrêt du programme d'écoute.
    private var exitWaiters: [CheckedContinuation<Void, Never>] = []

    /// Programme d'écoute embarqué dans l'application.
    static var helperURL: URL? {
        var candidates: [URL] = []
        if let auxiliary = Bundle.main.url(forAuxiliaryExecutable: "ScanDuoPanel") {
            candidates.append(auxiliary)
        }
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("ScanDuoPanel"))
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    // MARK: - Pilotage

    /// Indique si l'écoute est souhaitée et pour quel scanner (identifiant USB du produit, nil si débranché).
    func configure(enabled: Bool, productID: Int?) {
        guard enabled != self.enabled || productID != self.productID else { return }
        let scannerChanged = productID != self.productID
        self.enabled = enabled
        self.productID = productID
        if scannerChanged || !enabled { stopProcess() }
        evaluate()
    }

    /// Libère le scanner avant une opération du pilote Canon et attend l'arrêt effectif de l'écoute.
    func suspend() async {
        suspendCount += 1
        retryTimer?.invalidate()
        retryTimer = nil
        if enabled { state = .paused }
        guard let process, process.isRunning else { return }
        process.terminate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exitWaiters.append(continuation)
            // Le programme termine sa lecture en cours puis s'arrête ; s'il tarde, il est interrompu de force.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let current = self.process, current === process, current.isRunning else { return }
                kill(current.processIdentifier, SIGKILL)
            }
        }
    }

    /// Reprend l'écoute après une opération du pilote.
    func resume() {
        suspendCount = max(0, suspendCount - 1)
        if suspendCount == 0 { evaluate() }
    }

    /// Arrêt définitif (fermeture de l'application).
    func shutdown() {
        enabled = false
        retryTimer?.invalidate()
        retryTimer = nil
        stopProcess()
        state = .disabled
    }

    // MARK: - Fonctionnement interne

    /// Met l'écoute en accord avec ce qui est souhaité.
    private func evaluate() {
        retryTimer?.invalidate()
        retryTimer = nil
        guard enabled else {
            state = .disabled
            return
        }
        guard let productID else {
            state = .waitingForScanner
            return
        }
        guard ScannerButtonWatcher.helperURL != nil else {
            state = .unavailable("Le module d'écoute du bouton est absent de l'application : réinstallez ScanDuo.")
            return
        }
        guard suspendCount == 0 else {
            state = .paused
            return
        }
        // Un ancien programme est encore en train de s'arrêter : sa fin relancera l'écoute.
        guard process == nil else { return }
        launch(productID: productID)
    }

    private func stopProcess() {
        guard let process, process.isRunning else { return }
        process.terminate()
    }

    private func launch(productID: Int) {
        guard let url = ScannerButtonWatcher.helperURL else { return }
        let process = Process()
        process.executableURL = url
        process.arguments = ["watch",
                             "--vendor", String(USBMonitor.canonElectronicsVendorID),
                             "--product", String(productID)]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let buffer = PanelLineBuffer()
        output.fileHandleForReading.readabilityHandler = { [weak self, weak process] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let lines = buffer.append(data)
            guard !lines.isEmpty else { return }
            Task { @MainActor [weak self, weak process] in
                guard let self, let process, self.process === process else { return }
                for line in lines { self.handle(line: line) }
            }
        }
        process.terminationHandler = { [weak self] finished in
            output.fileHandleForReading.readabilityHandler = nil
            let status = finished.terminationStatus
            Task { @MainActor [weak self] in
                self?.processEnded(finished, status: status)
            }
        }
        do {
            try process.run()
            self.process = process
            state = .starting
        } catch {
            state = .unavailable("Impossible de lancer le module d'écoute du bouton : \(error.localizedDescription)")
        }
    }

    private func handle(line: String) {
        guard line.hasPrefix("{"), let data = line.data(using: .utf8),
              let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let kind = event["event"] as? String else { return }
        switch kind {
        case "ready":
            state = .listening
        case "button":
            guard event["name"] as? String == "start" else { return }
            pressCount += 1
            onStartPressed?()
        case "error":
            lastHelperError = line
        default:
            break
        }
    }

    private func processEnded(_ finished: Process, status: Int32) {
        guard process === finished else { return }
        process = nil
        let waiters = exitWaiters
        exitWaiters = []
        for waiter in waiters { waiter.resume() }

        // Arrêt voulu (option désactivée, numérisation en cours) : rien à signaler.
        guard enabled, suspendCount == 0, productID != nil else {
            evaluate()
            return
        }
        switch status {
        case 0:
            evaluate()
        case 3:
            state = .unavailable("Le scanner ne répond pas en USB : vérifiez qu'il est allumé et que son bac est ouvert.")
            scheduleRetry(after: 5)
        case 4:
            state = .unavailable("Un autre logiciel utilise le scanner (CaptureOnTouch, par exemple) : fermez-le pour que ScanDuo puisse écouter le bouton Start.")
            scheduleRetry(after: 10)
        case 6:
            state = .unavailable("Le scanner n'a pas répondu comme prévu à la lecture de son bouton Start.")
            scheduleRetry(after: 30)
        default:
            state = .unavailable("La liaison USB avec le scanner a été interrompue pendant l'écoute du bouton Start.")
            scheduleRetry(after: 10)
        }
    }

    private func scheduleRetry(after delay: TimeInterval) {
        retryTimer?.invalidate()
        retryTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.retryTimer = nil
                guard self.enabled, self.suspendCount == 0, self.process == nil, let productID = self.productID else { return }
                self.launch(productID: productID)
            }
        }
    }

    // MARK: - Diagnostic

    /// Lit une fois le panneau de commande du scanner et renvoie le résultat brut (pour le rapport de diagnostic).
    /// À n'appeler que lorsque l'écoute est suspendue.
    static func probe(productID: Int) async -> String {
        guard let url = helperURL else { return "module ScanDuoPanel absent de l'application" }
        return await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            let process = Process()
            process.executableURL = url
            process.arguments = ["probe",
                                 "--vendor", String(USBMonitor.canonElectronicsVendorID),
                                 "--product", String(productID)]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            process.terminationHandler = { finished in
                let data = (try? output.fileHandleForReading.readToEnd()) ?? Data()
                let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                continuation.resume(returning: "code \(finished.terminationStatus) — \(text.isEmpty ? "aucune réponse du scanner" : text)")
            }
            do {
                try process.run()
                // Un scanner qui ne répond pas ne doit pas bloquer le diagnostic.
                DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
                    if process.isRunning { process.terminate() }
                }
            } catch {
                continuation.resume(returning: "lancement impossible : \(error.localizedDescription)")
            }
        }
    }
}

/// Assemble en lignes les fragments lus sur la sortie du programme d'écoute (accès protégé par un verrou).
private final class PanelLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()

    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let lineData = pending.subdata(in: pending.startIndex..<newline)
            pending.removeSubrange(pending.startIndex...newline)
            if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                lines.append(line)
            }
        }
        return lines
    }
}
