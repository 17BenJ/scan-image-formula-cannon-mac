import Foundation
import IOKit

/// Périphérique USB détecté.
struct USBDeviceInfo: Hashable {
    let vendorID: Int
    let productID: Int
    let name: String
}

/// Détection des scanners Canon branchés en USB, par interrogation du registre IOKit.
///
/// Fonctionne sans pilote : permet d'indiquer « scanner connecté » même si le pilote TWAIN
/// n'est pas encore installé, et d'actualiser la liste des scanners au branchement.
@MainActor
final class USBMonitor: ObservableObject {
    /// Identifiant USB du fabricant Canon Electronics (scanners imageFORMULA).
    static let canonElectronicsVendorID = 0x1083
    /// Identifiant USB du DR-C225 / DR-C225 II.
    static let drC225ProductID = 0x1658

    @Published private(set) var canonScanners: [USBDeviceInfo] = []
    private var timer: Timer?
    /// Appelé lorsque la liste des scanners branchés change.
    var onChange: (() -> Void)?

    var isDRC225Connected: Bool {
        canonScanners.contains { $0.productID == USBMonitor.drC225ProductID }
    }

    func start() {
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func refresh() {
        let found = USBMonitor.connectedDevices(vendorID: USBMonitor.canonElectronicsVendorID)
        if found != canonScanners {
            canonScanners = found
            onChange?()
        }
    }

    /// Périphériques USB du fabricant indiqué actuellement branchés.
    nonisolated static func connectedDevices(vendorID: Int) -> [USBDeviceInfo] {
        var result: [USBDeviceInfo] = []
        for className in ["IOUSBHostDevice", "IOUSBDevice"] {
            guard let matching = IOServiceMatching(className) else { continue }
            var iterator: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { continue }
            var service = IOIteratorNext(iterator)
            while service != 0 {
                let vendor = intProperty(service, "idVendor")
                if vendor == vendorID {
                    let product = intProperty(service, "idProduct") ?? 0
                    let name = stringProperty(service, "USB Product Name")
                        ?? stringProperty(service, "kUSBProductString")
                        ?? "Scanner Canon"
                    let info = USBDeviceInfo(vendorID: vendorID, productID: product, name: name)
                    if !result.contains(info) { result.append(info) }
                }
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            IOObjectRelease(iterator)
            if !result.isEmpty { break }
        }
        return result
    }

    private nonisolated static func intProperty(_ service: io_service_t, _ key: String) -> Int? {
        guard let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() else { return nil }
        return (value as? NSNumber)?.intValue
    }

    private nonisolated static func stringProperty(_ service: io_service_t, _ key: String) -> String? {
        guard let value = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() else { return nil }
        return value as? String
    }
}
