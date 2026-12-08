import XCTest
@testable import ScanDuo

/// Bibliothèque documentaire : recherche, classement, renommage et persistance.
@MainActor
final class LibraryStoreTests: XCTestCase {
    private var directory: URL!
    private var indexURL: URL!

    override func setUp() async throws {
        directory = try TestSupport.makeTemporaryDirectory()
        indexURL = directory.appendingPathComponent("library.json")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeDocument(_ title: String, ocr: String = "", keywords: [String] = []) -> LibraryDocument {
        var document = LibraryDocument(title: title)
        document.ocrText = ocr
        document.keywords = keywords
        return document
    }

    func testSearchIgnoresCaseAndAccents() {
        let library = LibraryStore(indexURL: indexURL)
        library.add(makeDocument("Document_001", ocr: "Reçu de paiement — Électricité de France", keywords: ["énergie"]))
        library.add(makeDocument("Document_002", ocr: "Attestation d'assurance habitation"))
        library.add(makeDocument("Bail appartement"))

        XCTAssertEqual(library.search("recu").map(\.title), ["Document_001"])
        XCTAssertEqual(library.search("ELECTRICITE france").map(\.title), ["Document_001"])
        XCTAssertEqual(library.search("energie").map(\.title), ["Document_001"])
        XCTAssertEqual(library.search("assurance habitation").map(\.title), ["Document_002"])
        XCTAssertEqual(library.search("bail").map(\.title), ["Bail appartement"])
        XCTAssertTrue(library.search("introuvable").isEmpty)
        XCTAssertEqual(library.search("  ").count, 3)

        let snippet = library.snippet(for: "paiement", in: library.documents[0])
        XCTAssertNotNil(snippet)
        XCTAssertTrue(snippet?.contains("paiement") ?? false)
    }

    func testFoldersArchivesAndCategories() throws {
        let library = LibraryStore(indexURL: indexURL)
        let invoices = try XCTUnwrap(library.createFolder(name: "Factures", parentID: nil))
        let year = try XCTUnwrap(library.createFolder(name: "2026", parentID: invoices.id))
        XCTAssertNil(library.createFolder(name: "   ", parentID: nil))
        XCTAssertEqual(library.children(of: nil).map(\.name), ["Factures"])
        XCTAssertEqual(library.children(of: invoices.id).map(\.name), ["2026"])
        XCTAssertEqual(library.path(of: year.id), "Factures › 2026")

        let first = makeDocument("Document_001")
        let second = makeDocument("Document_002")
        library.add(first)
        library.add(second)
        library.move([first.id], toFolder: year.id)
        XCTAssertEqual(library.documentsInFolder(invoices.id, includingSubfolders: true).map(\.id), [first.id])
        XCTAssertTrue(library.documentsInFolder(invoices.id, includingSubfolders: false).isEmpty)
        XCTAssertEqual(library.documentCount(inFolder: invoices.id), 1)

        library.setArchived(true, for: [second.id])
        XCTAssertEqual(library.activeDocuments.map(\.id), [first.id])
        XCTAssertEqual(library.archivedDocuments.map(\.id), [second.id])

        library.setCategory("Impôts", for: [first.id])
        library.setKeywords(["Taxe foncière", "taxe foncière", " 2026 "], for: first.id)
        let updated = try XCTUnwrap(library.document(withID: first.id))
        XCTAssertEqual(updated.category, "Impôts")
        XCTAssertEqual(updated.keywords.count, 2)
        XCTAssertTrue(library.categories.contains("Impôts"))

        // Supprimer un dossier ne supprime pas ses documents : ils remontent dans le dossier parent.
        library.deleteFolder(year.id)
        XCTAssertEqual(library.document(withID: first.id)?.folderID, invoices.id)
        library.deleteFolder(invoices.id)
        XCTAssertNil(library.document(withID: first.id)?.folderID)
        XCTAssertEqual(library.documents.count, 2)
    }

    func testRenameRenamesPDFAndJPGFilesTogether() throws {
        let pdf = directory.appendingPathComponent("Document_001.pdf")
        let firstPage = directory.appendingPathComponent("Document_001_Page_001.jpg")
        let secondPage = directory.appendingPathComponent("Document_001_Page_002.jpg")
        for url in [pdf, firstPage, secondPage] {
            FileManager.default.createFile(atPath: url.path, contents: Data("x".utf8))
        }
        var document = makeDocument("Document_001")
        document.pdfPaths = [pdf.path]
        document.jpgPaths = [firstPage.path, secondPage.path]

        let library = LibraryStore(indexURL: indexURL)
        library.add(document)
        try library.rename(document.id, to: "Facture EDF")

        let renamed = try XCTUnwrap(library.document(withID: document.id))
        XCTAssertEqual(renamed.title, "Facture EDF")
        XCTAssertEqual(renamed.pdfURLs.map(\.lastPathComponent), ["Facture EDF.pdf"])
        XCTAssertEqual(renamed.jpgURLs.map(\.lastPathComponent), ["Facture EDF_Page_001.jpg", "Facture EDF_Page_002.jpg"])
        for url in renamed.allFileURLs {
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: pdf.path))

        // Un nom déjà pris est refusé et rien n'est modifié.
        FileManager.default.createFile(atPath: directory.appendingPathComponent("Occupé.pdf").path, contents: Data())
        XCTAssertThrowsError(try library.rename(document.id, to: "Occupé"))
        XCTAssertEqual(library.document(withID: document.id)?.title, "Facture EDF")
        XCTAssertThrowsError(try library.rename(document.id, to: "   "))
    }

    func testIndexIsSavedAndReloaded() throws {
        let library = LibraryStore(indexURL: indexURL)
        let folder = try XCTUnwrap(library.createFolder(name: "Banque", parentID: nil))
        var document = makeDocument("Relevé_003", ocr: "Relevé de compte", keywords: ["banque"])
        document.folderID = folder.id
        document.pageCount = 4
        library.add(document)
        var entry = ScanHistoryEntry()
        entry.documentTitle = "Relevé_003"
        entry.pageCount = 4
        library.addHistory(entry)
        library.saveNow()

        let reloaded = LibraryStore(indexURL: indexURL)
        XCTAssertEqual(reloaded.documents.map(\.title), ["Relevé_003"])
        XCTAssertEqual(reloaded.documents.first?.folderID, folder.id)
        XCTAssertEqual(reloaded.documents.first?.pageCount, 4)
        XCTAssertEqual(reloaded.folders.map(\.name), ["Banque"])
        XCTAssertEqual(reloaded.history.first?.documentTitle, "Relevé_003")
    }
}
