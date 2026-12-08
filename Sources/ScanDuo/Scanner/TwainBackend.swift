import Foundation

/// Communication avec les scanners TWAIN par l'intermédiaire du pont « TwainBridge ».
///
/// Pourquoi un pont : le pilote TWAIN Canon du DR-C225 II (DRC225.ds) est un binaire Intel (x86_64).
/// Il ne peut être chargé que par un processus Intel ; sur un Mac Apple Silicon, ce processus
/// s'exécute avec Rosetta 2. Le pont est un petit exécutable Intel embarqué dans l'application :
/// il charge le pilote via TWAIN.framework, pilote le scanner et écrit chaque page en TIFF.
/// Il communique par lignes JSON sur sa sortie standard.
@MainActor
final class TwainBackend: ScannerBackend {
    /// Emplacement du pilote Canon installé par le « TWAIN Driver for Mac ».
    static let canonDataSourcePath = "/Library/Image Capture/TWAIN Data Sources/DRC225.ds"
    /// Dossier système des sources de données TWAIN.
    static let dataSourcesDirectory = "/Library/Image Capture/TWAIN Data Sources"

    private var runningProcess: Process?
    private var cancelRequested = false

    // MARK: - Environnement

    /// Exécutable du pont, embarqué dans l'application (Contents/MacOS/TwainBridge).
    static var bridgeURL: URL? {
        var candidates: [URL] = []
        if let auxiliary = Bundle.main.url(forAuxiliaryExecutable: "TwainBridge") {
            candidates.append(auxiliary)
        }
        if let executable = Bundle.main.executableURL {
            candidates.append(executable.deletingLastPathComponent().appendingPathComponent("TwainBridge"))
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var isCanonDriverInstalled: Bool {
        FileManager.default.fileExists(atPath: canonDataSourcePath)
    }

    /// true si au moins une source de données TWAIN est installée.
    static var hasAnyDataSource: Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dataSourcesDirectory)) ?? []
        return names.contains { $0.hasSuffix(".ds") }
    }

    /// true si cette application s'exécute nativement sur Apple Silicon.
    static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    /// true si Rosetta 2 est installé (toujours vrai sur un Mac Intel, où il est inutile).
    static var isRosettaAvailable: Bool {
        guard isAppleSilicon else { return true }
        return FileManager.default.fileExists(atPath: "/Library/Apple/usr/libexec/oah/libRosettaRuntime")
    }

    // MARK: - Exécution du pont

    private struct BridgeRun {
        var exitCode: Int32
        var output: String
    }

    /// Lance le pont et transmet chaque ligne de sa sortie standard à `onLine` (sur le fil principal).
    private func runBridge(arguments: [String], onLine: ((String) -> Void)?) async throws -> BridgeRun {
        guard let bridge = TwainBackend.bridgeURL else { throw ScanError.bridgeMissing }
        guard TwainBackend.isRosettaAvailable else { throw ScanError.rosettaMissing }

        let process = Process()
        process.executableURL = bridge
        process.arguments = arguments
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let collector = LineCollector()

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<BridgeRun, Error>) in
            stdout.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else { return }
                let lines = collector.append(data)
                guard !lines.isEmpty else { return }
                DispatchQueue.main.async {
                    for line in lines { onLine?(line) }
                }
            }
            process.terminationHandler = { finished in
                stdout.fileHandleForReading.readabilityHandler = nil
                let remaining = (try? stdout.fileHandleForReading.readToEnd()) ?? Data()
                let lines = collector.append(remaining, flush: true)
                let status = finished.terminationStatus
                DispatchQueue.main.async {
                    for line in lines { onLine?(line) }
                    continuation.resume(returning: BridgeRun(exitCode: status, output: collector.fullText))
                }
            }
            do {
                try process.run()
                self.runningProcess = process
            } catch {
                stdout.fileHandleForReading.readabilityHandler = nil
                let nsError = error as NSError
                // EBADARCH (86) : exécutable Intel sans Rosetta.
                if nsError.domain == NSPOSIXErrorDomain && nsError.code == 86 {
                    continuation.resume(throwing: ScanError.rosettaMissing)
                } else {
                    continuation.resume(throwing: ScanError.driver("Impossible de lancer le module TWAIN : \(error.localizedDescription)"))
                }
            }
        }
    }

    private static func parse(_ line: String) -> [String: Any]? {
        guard line.hasPrefix("{"), let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    // MARK: - ScannerBackend

    func availableDevices() async -> [ScannerDevice] {
        guard TwainBackend.hasAnyDataSource else { return [] }
        var devices: [ScannerDevice] = []
        _ = try? await runBridge(arguments: ["list"]) { line in
            guard let event = TwainBackend.parse(line), event["event"] as? String == "source",
                  let name = event["name"] as? String, !name.isEmpty else { return }
            devices.append(ScannerDevice.twain(sourceName: name))
        }
        runningProcess = nil
        return devices
    }

    func scan(device: ScannerDevice, job: ScanJob, progress: @escaping (ScanProgress) -> Void) async throws -> ScanOutcome {
        guard runningProcess == nil else { throw ScanError.busy }
        cancelRequested = false
        try? FileManager.default.createDirectory(at: job.outputDirectory, withIntermediateDirectories: true)

        let settings = job.settings
        // Luminosité et contraste : l'échelle TWAIN va de -1000 à +1000.
        var arguments = [
            "scan",
            "--source", device.name,
            "--out", job.outputDirectory.path,
            "--dpi", String(settings.dpi),
            "--mode", settings.colorMode.bridgeArgument,
            "--duplex", settings.duplex ? "1" : "0",
            "--paper", settings.paperSize.bridgeArgument,
            "--brightness", String(Int((settings.brightness * 10).rounded())),
            "--contrast", String(Int((settings.contrast * 10).rounded())),
            "--deskew", settings.autoDeskew ? "1" : "0",
            "--prefix", "brut_\(Int(Date().timeIntervalSince1970))_",
        ]
        if let maxImages = job.maxImages, maxImages > 0 {
            arguments += ["--count", String(maxImages)]
        }
        if settings.showDriverUI {
            arguments += ["--ui", "1"]
        }

        var outcome = ScanOutcome()
        var failure: ScanError?

        let run: BridgeRun
        do {
            run = try await runBridge(arguments: arguments) { line in
                guard let event = TwainBackend.parse(line), let kind = event["event"] as? String else { return }
                switch kind {
                case "status":
                    if let message = event["message"] as? String { progress(.message(message)) }
                case "applied":
                    outcome.driverAppliedBrightness = (event["brightness"] as? Bool) ?? false
                    outcome.driverAppliedContrast = (event["contrast"] as? Bool) ?? false
                case "warning":
                    if let message = event["message"] as? String {
                        outcome.warnings.append(message)
                        progress(.warning(message))
                    }
                case "journal":
                    if let line = event["line"] as? String { progress(.journal(line)) }
                case "page":
                    guard let path = event["path"] as? String else { return }
                    let page = RawScannedPage(
                        url: URL(fileURLWithPath: path),
                        width: (event["width"] as? NSNumber)?.intValue ?? 0,
                        height: (event["height"] as? NSNumber)?.intValue ?? 0,
                        dpi: (event["dpi"] as? NSNumber)?.intValue ?? settings.dpi
                    )
                    outcome.pages.append(page)
                    progress(.page(page))
                case "error":
                    failure = TwainBackend.scanError(code: event["code"] as? String ?? "",
                                                     message: event["message"] as? String ?? "")
                default:
                    break
                }
            }
        } catch {
            runningProcess = nil
            throw error
        }
        runningProcess = nil

        if cancelRequested {
            throw ScanError.cancelled
        }
        if let failure {
            // Des pages déjà acquises avant un incident (bourrage en cours de lot) restent utilisables.
            if outcome.pages.isEmpty || failure == .cancelled { throw failure }
            outcome.warnings.append(failure.errorDescription ?? "Incident pendant la numérisation.")
            return outcome
        }
        if run.exitCode != 0 && outcome.pages.isEmpty {
            throw ScanError.driver("Le module TWAIN s'est arrêté de façon inattendue (code \(run.exitCode)). Lancez le diagnostic du scanner depuis les réglages.")
        }
        if outcome.pages.isEmpty {
            throw ScanError.noPages
        }
        return outcome
    }

    func cancel() {
        guard let process = runningProcess, process.isRunning else { return }
        cancelRequested = true
        // SIGINT : le pont termine proprement la session TWAIN avant de quitter.
        process.interrupt()
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, let current = self.runningProcess, current === process, current.isRunning else { return }
            current.terminate()
        }
    }

    private static func scanError(code: String, message: String) -> ScanError {
        switch code {
        case "no_paper": return .noPaper
        case "paper_jam": return .paperJam
        case "double_feed": return .doubleFeed
        case "cancelled": return .cancelled
        case "offline": return .scannerNotConnected
        case "no_dsm", "no_source": return .driverMissing
        default:
            return .driver(message.isEmpty ? "Erreur du pilote du scanner (\(code))." : message)
        }
    }

    // MARK: - Diagnostic

    /// Rapport texte complet : sources TWAIN installées et capacités de la source indiquée.
    func diagnosticReport(sourceName: String?) async -> String {
        var arguments = ["diagnose"]
        if let sourceName, !sourceName.isEmpty {
            arguments += ["--source", sourceName]
        }
        do {
            let run = try await runBridge(arguments: arguments, onLine: nil)
            runningProcess = nil
            return run.output.isEmpty ? "Le module TWAIN n'a renvoyé aucune information (code \(run.exitCode))." : run.output
        } catch {
            runningProcess = nil
            return "Diagnostic impossible : \(error.localizedDescription)"
        }
    }
}

/// Assemble en lignes les fragments lus sur la sortie du pont (accès protégé par un verrou).
private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private var all = Data()

    /// Ajoute des données et renvoie les lignes complètes. Avec `flush`, renvoie aussi la dernière ligne incomplète.
    func append(_ data: Data, flush: Bool = false) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        all.append(data)
        pending.append(data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let lineData = pending.subdata(in: pending.startIndex..<newline)
            pending.removeSubrange(pending.startIndex...newline)
            if let line = String(data: lineData, encoding: .utf8), !line.isEmpty {
                lines.append(line)
            }
        }
        if flush, !pending.isEmpty {
            if let line = String(data: pending, encoding: .utf8), !line.isEmpty {
                lines.append(line)
            }
            pending.removeAll()
        }
        return lines
    }

    var fullText: String {
        lock.lock()
        defer { lock.unlock() }
        return String(data: all, encoding: .utf8) ?? ""
    }
}
