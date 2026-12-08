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

    func testDocumentNumberFormatIsConfigurable() {
        XCTAssertEqual(FileNaming.documentName(base: "Facture", number: 7, separator: " ", digits: 1), "Facture 7")
        XCTAssertEqual(FileNaming.documentName(base: "Facture", number: 7, separator: "", digits: 4), "Facture0007")
        XCTAssertEqual(FileNaming.documentName(base: "Facture", number: 12, separator: " n°", digits: 2), "Facture n°12")
    }

    private func jpgNames(_ base: String, count: Int, numbering: PageNumbering = PageNumbering()) -> [String] {
        FileNaming.pageFileNames(base: base, count: count, numbering: numbering, fileExtension: "jpg", existingIn: directory)
    }

    func testPDFAndJPGNamesStaySynchronized() {
        let title = FileNaming.documentName(base: "Document", number: 1)
        XCTAssertEqual(FileNaming.pdfFileName(title: title), "Document_001.pdf")
        XCTAssertEqual(jpgNames(title, count: 2), ["Document_001_Page_001.jpg", "Document_001_Page_002.jpg"])

        let second = FileNaming.documentName(base: "Document", number: 2)
        XCTAssertEqual(FileNaming.pdfFileName(title: second), "Document_002.pdf")
        XCTAssertEqual(jpgNames(second, count: 1), ["Document_002_Page_001.jpg"])
    }

    func testRenamingTheDocumentKeepsPageNumbering() {
        XCTAssertEqual(jpgNames("Facture EDF mars", count: 3).last, "Facture EDF mars_Page_003.jpg")
    }

    func testCustomSeparatorAndDigits() {
        let numbering = PageNumbering(enabled: true, separator: "-p", digits: 2)
        XCTAssertEqual(FileNaming.pageStem(base: "Contrat_004", index: 6, numbering: numbering), "Contrat_004-p07")
        XCTAssertEqual(FileNaming.pageStem(base: "Contrat_004", index: 122, numbering: numbering), "Contrat_004-p123")
    }

    /// Un seul chiffre et aucun séparateur : « Carte1.jpg », sans numéro de document imposé.
    func testExactNameWithSingleDigitPageNumber() {
        let glued = PageNumbering(enabled: true, separator: "", digits: 1)
        XCTAssertEqual(jpgNames("Carte", count: 3, numbering: glued), ["Carte1.jpg", "Carte2.jpg", "Carte3.jpg"])

        // L'espace est un séparateur valide.
        let spaced = PageNumbering(enabled: true, separator: " ", digits: 1)
        XCTAssertEqual(jpgNames("Carte", count: 2, numbering: spaced), ["Carte 1.jpg", "Carte 2.jpg"])
        XCTAssertEqual(FileNaming.pageStem(base: "Carte", index: 11, numbering: spaced), "Carte 12")
    }

    /// Sans numéro de page, la première image porte exactement le nom choisi.
    func testPagesWithoutNumber() {
        let none = PageNumbering(enabled: false, separator: "_Page_", digits: 3)
        XCTAssertEqual(jpgNames("Photo de classe", count: 1, numbering: none), ["Photo de classe.jpg"])
        // Deux fichiers ne peuvent pas porter le même nom : les pages suivantes reçoivent leur rang.
        XCTAssertEqual(jpgNames("Photo", count: 3, numbering: none), ["Photo.jpg", "Photo_Page_2.jpg", "Photo_Page_3.jpg"])
        let noSeparator = PageNumbering(enabled: false, separator: "", digits: 3)
        XCTAssertEqual(jpgNames("Photo", count: 2, numbering: noSeparator), ["Photo.jpg", "Photo_2.jpg"])
    }

    /// Sans numéro de document, la numérotation des pages continue après les fichiers déjà présents.
    func testPageNumberingContinuesAfterExistingFiles() {
        let numbering = PageNumbering(enabled: true, separator: " ", digits: 1)
        touch("Carte 1.jpg")
        touch("Carte 2.jpg")
        touch("carte 4.JPG")
        touch("Carte 9.pdf")
        touch("Carte postale 12.jpg")
        touch("Carte bis.jpg")
        XCTAssertEqual(FileNaming.highestPageNumber(base: "Carte", separator: " ", fileExtension: "jpg", in: directory), 4)
        XCTAssertEqual(jpgNames("Carte", count: 2, numbering: numbering), ["Carte 5.jpg", "Carte 6.jpg"])
        // Un autre nom repart de 1.
        XCTAssertEqual(jpgNames("Dessin", count: 1, numbering: numbering), ["Dessin 1.jpg"])
        // Sans dossier à examiner, la numérotation commence à 1.
        XCTAssertEqual(FileNaming.pageFileNames(base: "Carte", count: 1, numbering: numbering,
                                                fileExtension: "jpg", existingIn: nil), ["Carte 1.jpg"])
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

    /// Numéro de page collé au numéro de document (« Document_0181.jpg » = document 18, page 1).
    func testHighestNumberWithGluedPageNumbers() {
        touch("Document_018.pdf")
        touch("Document_0181.jpg")
        touch("Document_0184.jpg")
        XCTAssertEqual(FileNaming.highestNumber(base: "Document", gluedPageNumbers: true, in: [directory]), 18)
        // Autre format de numéro : « Document 7.pdf ».
        touch("Document 7.pdf")
        XCTAssertEqual(FileNaming.highestNumber(base: "Document", separator: " ", digits: 1, in: [directory]), 7)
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
