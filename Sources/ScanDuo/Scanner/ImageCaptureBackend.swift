import Foundation
import ImageCaptureCore

/// Scanners reconnus nativement par macOS (ImageCaptureCore : pilotes ICA, AirScan, scanners réseau).
///
/// Remarque : le Canon DR-C225 II n'apparaît PAS ici, car Canon ne fournit pour lui qu'un pilote TWAIN.
/// Ce mode sert aux autres scanners (multifonctions AirPrint/AirScan, par exemple).
@MainActor
final class ImageCaptureBackend: ScannerBackend {
    private let coordinator = ImageCaptureCoordinator()
    private var started = false

    /// Appelé lorsqu'un scanner apparaît ou disparaît.
    var onDevicesChanged: (() -> Void)? {
        get { coordinator.onDevicesChanged }
        set { coordinator.onDevicesChanged = newValue }
    }

    func start() {
        guard !started else { return }
        started = true
        coordinator.startBrowsing()
    }

    func availableDevices() async -> [ScannerDevice] {
        start()
        return coordinator.scanners.compactMap { scanner in
            guard let name = scanner.name else { return nil }
            let identifier = scanner.uuidString ?? name
            return ScannerDevice(id: "ica:\(identifier)", name: name, kind: .imageCapture)
        }
    }

    func scan(device: ScannerDevice, job: ScanJob, progress: @escaping (ScanProgress) -> Void) async throws -> ScanOutcome {
        guard let scanner = coordinator.scanners.first(where: { "ica:\($0.uuidString ?? $0.name ?? "")" == device.id }) else {
            throw ScanError.scannerNotConnected
        }
        guard !coordinator.isBusy else { throw ScanError.busy }
        try? FileManager.default.createDirectory(at: job.outputDirectory, withIntermediateDirectories: true)

        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<ScanOutcome, Error>) in
            coordinator.beginScan(scanner: scanner, job: job, progress: progress) { result in
                continuation.resume(with: result)
            }
        }
    }

    func cancel() {
        coordinator.cancelScan()
    }
}

/// Reçoit les notifications ImageCaptureCore (toujours délivrées sur le fil principal).
final class ImageCaptureCoordinator: NSObject, ICDeviceBrowserDelegate, ICScannerDeviceDelegate {
    private let browser = ICDeviceBrowser()
    private(set) var scanners: [ICScannerDevice] = []
    var onDevicesChanged: (() -> Void)?

    // État de la numérisation en cours.
    private var activeScanner: ICScannerDevice?
    private var job: ScanJob?
    private var progress: ((ScanProgress) -> Void)?
    private var completion: ((Result<ScanOutcome, Error>) -> Void)?
    private var outcome = ScanOutcome()
    private var cancelled = false
    private var scanRequested = false

    var isBusy: Bool { completion != nil }

    func startBrowsing() {
        browser.delegate = self
        let mask = ICDeviceTypeMask.scanner.rawValue
            | ICDeviceLocationTypeMask.local.rawValue
            | ICDeviceLocationTypeMask.shared.rawValue
            | ICDeviceLocationTypeMask.bonjour.rawValue
        if let typeMask = ICDeviceTypeMask(rawValue: mask) {
            browser.browsedDeviceTypeMask = typeMask
        }
        browser.start()
    }

    // MARK: - ICDeviceBrowserDelegate

    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard let scanner = device as? ICScannerDevice, !scanners.contains(scanner) else { return }
        scanners.append(scanner)
        if !moreComing { onDevicesChanged?() }
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        scanners.removeAll { $0 === device }
        if device === activeScanner {
            finish(.failure(ScanError.scannerNotConnected))
        }
        if !moreGoing { onDevicesChanged?() }
    }

    // MARK: - Numérisation

    func beginScan(scanner: ICScannerDevice, job: ScanJob, progress: @escaping (ScanProgress) -> Void,
                   completion: @escaping (Result<ScanOutcome, Error>) -> Void) {
        self.activeScanner = scanner
        self.job = job
        self.progress = progress
        self.completion = completion
        self.outcome = ScanOutcome()
        self.cancelled = false
        self.scanRequested = false
        scanner.delegate = self
        progress(.message("Connexion au scanner…"))
        if scanner.hasOpenSession {
            selectFunctionalUnit(on: scanner)
        } else {
            scanner.requestOpenSession()
        }
    }

    func cancelScan() {
        guard let scanner = activeScanner else { return }
        cancelled = true
        scanner.cancelScan()
    }

    private func finish(_ result: Result<ScanOutcome, Error>) {
        guard let completion else { return }
        self.completion = nil
        let scanner = activeScanner
        activeScanner = nil
        job = nil
        progress = nil
        if let scanner, scanner.hasOpenSession {
            scanner.requestCloseSession()
        }
        completion(result)
    }

    private func selectFunctionalUnit(on scanner: ICScannerDevice) {
        let available = scanner.availableFunctionalUnitTypes.map { $0.uintValue }
        let feeder = ICScannerFunctionalUnitType.documentFeeder
        let flatbed = ICScannerFunctionalUnitType.flatbed
        let wanted = available.contains(feeder.rawValue) ? feeder : flatbed
        if scanner.selectedFunctionalUnit.type == wanted {
            configureAndScan(scanner)
        } else {
            scanner.requestSelect(wanted)
        }
    }

    private func configureAndScan(_ scanner: ICScannerDevice) {
        guard let job, !scanRequested else { return }
        scanRequested = true
        let settings = job.settings
        let unit = scanner.selectedFunctionalUnit

        unit.measurementUnit = .inches
        // Résolution prise en charge la plus proche de celle demandée.
        let supported = Array(unit.supportedResolutions)
        if let closest = supported.min(by: { abs($0 - settings.dpi) < abs($1 - settings.dpi) }) {
            unit.resolution = closest
            if closest != settings.dpi {
                let message = "Résolution \(settings.dpi) ppp non prise en charge : \(closest) ppp utilisés."
                outcome.warnings.append(message)
                progress?(.warning(message))
            }
        }

        switch settings.colorMode {
        case .color:
            unit.pixelDataType = .RGB
            unit.bitDepth = .depth8Bits
        case .grayscale:
            unit.pixelDataType = .gray
            unit.bitDepth = .depth8Bits
        case .blackAndWhite:
            unit.pixelDataType = .BW
            unit.bitDepth = .depth1Bit
        }

        if let feeder = unit as? ICScannerFunctionalUnitDocumentFeeder {
            switch settings.paperSize {
            case .a4, .auto: feeder.documentType = .typeA4
            case .a5: feeder.documentType = .typeA5
            case .a6: feeder.documentType = .typeA6
            case .b5: feeder.documentType = .typeB5
            case .letter: feeder.documentType = .typeUSLetter
            case .legal: feeder.documentType = .typeUSLegal
            case .businessCard: feeder.documentType = .typeBusinessCard
            }
            if feeder.supportsDuplexScanning {
                feeder.duplexScanningEnabled = settings.duplex
            } else if settings.duplex {
                let message = "Ce scanner ne gère pas le recto verso : numérisation en recto seul."
                outcome.warnings.append(message)
                progress?(.warning(message))
            }
        } else {
            // Vitre : zone de numérisation au format demandé, limitée à la taille physique.
            let physical = unit.physicalSize
            var area = NSRect(origin: .zero, size: physical)
            if let size = settings.paperSize.millimeters {
                area.size.width = min(physical.width, CGFloat(size.width / 25.4))
                area.size.height = min(physical.height, CGFloat(size.height / 25.4))
            }
            unit.scanArea = area
        }

        scanner.transferMode = .fileBased
        scanner.downloadsDirectory = job.outputDirectory
        scanner.documentName = "brut_\(Int(Date().timeIntervalSince1970))"
        scanner.documentUTI = "public.tiff"
        progress?(.message("Numérisation en cours…"))
        scanner.requestScan()
    }

    // MARK: - ICDeviceDelegate

    func didRemove(_ device: ICDevice) {
        if device === activeScanner {
            finish(.failure(ScanError.scannerNotConnected))
        }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
        guard device === activeScanner else { return }
        if let error {
            finish(.failure(ScanError.driver("Impossible d'ouvrir la session avec le scanner : \(error.localizedDescription)")))
        }
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {}

    func deviceDidBecomeReady(_ device: ICDevice) {
        guard let scanner = device as? ICScannerDevice, scanner === activeScanner else { return }
        selectFunctionalUnit(on: scanner)
    }

    // MARK: - ICScannerDeviceDelegate

    func scannerDevice(_ scanner: ICScannerDevice, didSelect functionalUnit: ICScannerFunctionalUnit, error: Error?) {
        guard scanner === activeScanner else { return }
        if let error {
            finish(.failure(ScanError.driver("Sélection du chargeur impossible : \(error.localizedDescription)")))
            return
        }
        configureAndScan(scanner)
    }

    func scannerDevice(_ scanner: ICScannerDevice, didScanTo url: URL) {
        guard scanner === activeScanner else { return }
        let info = ImageProcessing.imageInfo(at: url)
        let page = RawScannedPage(url: url, width: info?.width ?? 0, height: info?.height ?? 0,
                                  dpi: (info?.dpi ?? 0) > 0 ? (info?.dpi ?? 0) : scanner.selectedFunctionalUnit.resolution)
        outcome.pages.append(page)
        progress?(.page(page))
        if let limit = job?.maxImages, limit > 0, outcome.pages.count >= limit {
            scanner.cancelScan()
        }
    }

    func scannerDevice(_ scanner: ICScannerDevice, didCompleteScanWithError error: Error?) {
        guard scanner === activeScanner else { return }
        if cancelled {
            finish(.failure(ScanError.cancelled))
        } else if let error, outcome.pages.isEmpty {
            finish(.failure(ScanError.driver("La numérisation a échoué : \(error.localizedDescription)")))
        } else if outcome.pages.isEmpty {
            finish(.failure(ScanError.noPaper))
        } else {
            finish(.success(outcome))
        }
    }
}
