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

    private func makeStoreWithFolders() -> SettingsStore {
        let store = SettingsStore(defaults: defaults)
        store.pdf.folderPath = directory.appendingPathComponent("PDF").path
        store.jpg.folderPath = directory.appendingPathComponent("JPG").path
        try? FileManager.default.createDirectory(at: store.pdf.folderURL, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: store.jpg.folderURL, withIntermediateDirectories: true)
        return store
    }

    func testDefaultNamingKeepsNumberedSynchronizedNames() {
        let store = makeStoreWithFolders()
        let naming = store.nextNaming()
        XCTAssertEqual(naming.title, "Document_001")
        XCTAssertEqual(naming.jpgBaseName, "Document_001")
        XCTAssertTrue(naming.jpgLinked)
        XCTAssertEqual(naming.number, 1)
        XCTAssertTrue(naming.titleHasNumber)
    }

    /// Le numéro de document est facultatif : le nom du PDF est alors utilisé tel quel.
    func testPDFNameWithoutNumber() {
        let store = makeStoreWithFolders()
        store.pdf.baseName = "Cartes nom catégorie"
        store.pdf.addNumber = false
        let naming = store.nextNaming()
        XCTAssertEqual(naming.title, "Cartes nom catégorie")
        XCTAssertEqual(naming.jpgBaseName, "Cartes nom catégorie")
        XCTAssertNil(naming.number)
        XCTAssertFalse(naming.titleHasNumber)
    }

    /// Les images peuvent porter un nom entièrement indépendant, sans numéro de document.
    func testCustomJPGNameWithoutDocumentNumber() {
        let store = makeStoreWithFolders()
        store.pdf.baseName = "Cartes nom catégorie"
        store.jpg.sameNameAsDocument = false
        store.jpg.baseName = "Carte"
        store.jpg.addDocumentNumber = false
        let naming = store.nextNaming()
        XCTAssertEqual(naming.title, "Cartes nom catégorie_001")
        XCTAssertEqual(naming.jpgBaseName, "Carte")
        XCTAssertFalse(naming.jpgLinked)
        XCTAssertFalse(naming.jpgHasNumber)
        XCTAssertEqual(naming.number, 1)
    }

    /// Nom personnalisé avec le numéro du document : PDF et images partagent le même numéro.
    func testCustomJPGNameSharesTheDocumentNumber() {
        let store = makeStoreWithFolders()
        store.pdf.baseName = "Dossier"
        store.pdf.numberSeparator = " "
        store.pdf.numberDigits = 2
        store.jpg.sameNameAsDocument = false
        store.jpg.baseName = "Vue"
        store.jpg.addDocumentNumber = true
        FileManager.default.createFile(atPath: store.jpg.folderURL.appendingPathComponent("Vue 06_Page_001.jpg").path, contents: Data())
        FileManager.default.createFile(atPath: store.pdf.folderURL.appendingPathComponent("Dossier 03.pdf").path, contents: Data())
        let naming = store.nextNaming()
        XCTAssertEqual(naming.number, 7)
        XCTAssertEqual(naming.title, "Dossier 07")
        XCTAssertEqual(naming.jpgBaseName, "Vue 07")
        XCTAssertTrue(naming.jpgHasNumber)

        // PDF sans numéro, images numérotées : le compteur suit le nom des images.
        store.pdf.addNumber = false
        let jpgOnly = store.nextNaming()
        XCTAssertEqual(jpgOnly.title, "Dossier")
        XCTAssertEqual(jpgOnly.jpgBaseName, "Vue 07")
        XCTAssertEqual(jpgOnly.counterBase, "Vue")
    }

    func testNewNamingOptionsSurviveRelaunch() {
        let store = SettingsStore(defaults: defaults)
        store.pdf.addNumber = false
        store.pdf.numberSeparator = "-"
        store.pdf.numberDigits = 2
        store.jpg.sameNameAsDocument = false
        store.jpg.baseName = "Carte"
        store.jpg.addDocumentNumber = true
        store.jpg.addPageNumber = false
        store.jpg.pageSeparator = " "
        store.jpg.pageDigits = 1
        store.input.startWithScannerButton = false

        let relaunched = SettingsStore(defaults: defaults)
        XCTAssertEqual(relaunched.pdf, store.pdf)
        XCTAssertEqual(relaunched.jpg, store.jpg)
        XCTAssertFalse(relaunched.input.startWithScannerButton)
        XCTAssertEqual(relaunched.jpg.pageSeparator, " ")
    }
}
