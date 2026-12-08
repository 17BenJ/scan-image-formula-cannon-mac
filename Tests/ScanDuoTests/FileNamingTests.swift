import XCTest
@testable import ScanDuo

/// Règles de nommage synchronisé PDF + JPG.
final class FileNamingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ScanDuoTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func touch(_ name: String) {
        FileManager.default.createFile(atPath: directory.appendingPathComponent(name).path, contents: Data())
    }

    func testDocumentNameIsPaddedOnThreeDigits() {
        XCTAssertEqual(FileNaming.documentName(base: "Document", number: 1), "Document_001")
        XCTAssertEqual(FileNaming.documentName(base: "Document", number: 42), "Document_042")
        XCTAssertEqual(FileNaming.documentName(base: "Document", number: 1234), "Document_1234")
        XCTAssertEqual(FileNaming.documentName(base: "  ", number: 7), "Document_007")
    }

    func testPDFAndJPGNamesStaySynchronized() {
        let settings = JPGSettings()
        let title = FileNaming.documentName(base: "Document", number: 1)
        XCTAssertEqual(FileNaming.pdfFileName(title: title), "Document_001.pdf")
        XCTAssertEqual(FileNaming.jpgFileName(base: title, page: 1, settings: settings), "Document_001_Page_001.jpg")
        XCTAssertEqual(FileNaming.jpgFileName(base: title, page: 2, settings: settings), "Document_001_Page_002.jpg")

        let second = FileNaming.documentName(base: "Document", number: 2)
        XCTAssertEqual(FileNaming.pdfFileName(title: second), "Document_002.pdf")
        XCTAssertEqual(FileNaming.jpgFileName(base: second, page: 1, settings: settings), "Document_002_Page_001.jpg")
    }

    func testRenamingTheDocumentKeepsPageNumbering() {
        let settings = JPGSettings()
        XCTAssertEqual(FileNaming.jpgFileName(base: "Facture EDF mars", page: 3, settings: settings),
                       "Facture EDF mars_Page_003.jpg")
    }

    func testCustomSeparatorAndDigits() {
        var settings = JPGSettings()
        settings.pageSeparator = "-p"
        settings.pageDigits = 2
        XCTAssertEqual(FileNaming.jpgFileName(base: "Contrat_004", page: 7, settings: settings), "Contrat_004-p07.jpg")
        XCTAssertEqual(FileNaming.jpgFileName(base: "Contrat_004", page: 123, settings: settings), "Contrat_004-p123.jpg")
    }

    func testSanitizeRemovesForbiddenCharacters() {
        XCTAssertEqual(FileNaming.sanitize("Facture 12/03: EDF"), "Facture 12-03- EDF")
        XCTAssertEqual(FileNaming.sanitize("  .cache  "), "cache")
        XCTAssertEqual(FileNaming.sanitize("Relevé\nbancaire"), "Relevé-bancaire")
        XCTAssertEqual(FileNaming.sanitize(String(repeating: "a", count: 300)).count, 200)
    }

    func testHighestNumberReadsExistingFiles() {
        touch("Document_001.pdf")
        touch("Document_001_Page_001.jpg")
        touch("Document_002.pdf")
        touch("Document_007_Page_003.jpg")
        touch("Document_abc.pdf")
        touch("Documentation_050.pdf")
        touch("Autre_099.pdf")
        XCTAssertEqual(FileNaming.highestNumber(base: "Document", in: [directory]), 7)
        XCTAssertEqual(FileNaming.highestNumber(base: "Autre", in: [directory]), 99)
        XCTAssertEqual(FileNaming.highestNumber(base: "Inconnu", in: [directory]), 0)
    }

    func testHighestNumberReadsDocumentSubfolders() throws {
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("Document_012"),
                                                withIntermediateDirectories: true)
        XCTAssertEqual(FileNaming.highestNumber(base: "Document", in: [directory]), 12)
    }

    func testNextNumberNeverGoesBackwards() {
        touch("Document_003.pdf")
        // Le dernier numéro mémorisé l'emporte s'il est plus grand que les fichiers présents.
        XCTAssertEqual(FileNaming.nextNumber(base: "Document", in: [directory], lastUsed: 9), 10)
        // Les fichiers présents l'emportent s'ils portent un numéro plus grand.
        XCTAssertEqual(FileNaming.nextNumber(base: "Document", in: [directory], lastUsed: 1), 4)
        XCTAssertEqual(FileNaming.nextNumber(base: "Nouveau", in: [directory], lastUsed: 0), 1)
    }

    func testUniqueURLNeverOverwrites() {
        let free = directory.appendingPathComponent("Libre.pdf")
        XCTAssertEqual(FileNaming.uniqueURL(for: free), free)

        touch("Pris.pdf")
        let taken = directory.appendingPathComponent("Pris.pdf")
        XCTAssertEqual(FileNaming.uniqueURL(for: taken).lastPathComponent, "Pris (2).pdf")
        touch("Pris (2).pdf")
        XCTAssertEqual(FileNaming.uniqueURL(for: taken).lastPathComponent, "Pris (3).pdf")
    }
}
