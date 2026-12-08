import XCTest
@testable import ScanDuo

/// Préférences persistantes, dont l'option « Édition après numérisation ».
@MainActor
final class SettingsStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var directory: URL!

    override func setUp() async throws {
        suiteName = "ScanDuoTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        directory = try TestSupport.makeTemporaryDirectory()
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: directory)
    }

    func testEditAfterScanIsEnabledByDefaultAndPersists() {
        let first = SettingsStore(defaults: defaults)
        XCTAssertTrue(first.editAfterScan, "L'édition après numérisation doit être activée par défaut.")

        // Elle reste activée d'un lancement à l'autre sans intervention.
        XCTAssertTrue(SettingsStore(defaults: defaults).editAfterScan)

        // Un choix explicite de l'utilisateur est lui aussi conservé.
        first.editAfterScan = false
        XCTAssertFalse(SettingsStore(defaults: defaults).editAfterScan)
        first.editAfterScan = true
        XCTAssertTrue(SettingsStore(defaults: defaults).editAfterScan)
    }

    func testAllSettingsSurviveRelaunch() {
        let store = SettingsStore(defaults: defaults)
        store.input.scannerID = "twain:Canon DR-C225 TWAIN"
        store.input.dpi = 400
        store.input.duplex = false
        store.pdf.baseName = "Facture"
        store.pdf.quality = 55
        store.pdf.folderPath = directory.appendingPathComponent("PDF").path
        store.jpg.quality = 91
        store.jpg.folderPath = directory.appendingPathComponent("JPG").path
        store.thumbnailSize = 240
        store.librarySort = "titleAscending"

        let relaunched = SettingsStore(defaults: defaults)
        XCTAssertEqual(relaunched.input, store.input)
        XCTAssertEqual(relaunched.pdf, store.pdf)
        XCTAssertEqual(relaunched.jpg, store.jpg)
        XCTAssertEqual(relaunched.thumbnailSize, 240)
        XCTAssertEqual(relaunched.librarySort, "titleAscending")
    }

    func testDocumentNumberingFollowsFilesAndMemory() {
        let store = SettingsStore(defaults: defaults)
        store.pdf.folderPath = directory.appendingPathComponent("PDF").path
        store.jpg.folderPath = directory.appendingPathComponent("JPG").path
        try? FileManager.default.createDirectory(at: store.pdf.folderURL, withIntermediateDirectories: true)

        XCTAssertEqual(store.nextDocumentNumber(base: "Document"), 1)
        store.commitDocumentNumber(1, base: "Document")
        XCTAssertEqual(store.nextDocumentNumber(base: "Document"), 2)

        // Un fichier déjà présent avec un numéro plus grand décale la numérotation.
        FileManager.default.createFile(atPath: store.pdf.folderURL.appendingPathComponent("Document_010.pdf").path, contents: Data())
        XCTAssertEqual(store.nextDocumentNumber(base: "Document"), 11)

        // Le numéro mémorisé empêche de réutiliser un numéro dont le fichier a été déplacé.
        store.commitDocumentNumber(25, base: "Document")
        let relaunched = SettingsStore(defaults: defaults)
        XCTAssertEqual(relaunched.nextDocumentNumber(base: "Document"), 26)

        // Chaque nom de base possède sa propre numérotation.
        XCTAssertEqual(store.nextDocumentNumber(base: "Facture"), 1)

        store.resetCounter(base: "Document")
        XCTAssertEqual(store.nextDocumentNumber(base: "Document"), 11)
    }
}
