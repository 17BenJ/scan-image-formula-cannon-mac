import XCTest
import PDFKit
@testable import ScanDuo

/// Double sortie PDF + JPG à partir d'une seule série de pages.
final class ExportServiceTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try TestSupport.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeRequest(pages: [ExportPageInput], title: String = "Document_001", ocr: Bool = false) -> ExportRequest {
        var pdf = PDFSettings()
        pdf.folderPath = directory.appendingPathComponent("PDF").path
        pdf.ocrEnabled = ocr
        var jpg = JPGSettings()
        jpg.folderPath = directory.appendingPathComponent("JPG").path
        return ExportRequest(pages: pages, title: title, jpgBaseName: title, pdf: pdf, jpg: jpg)
    }

    private func makePages(_ count: Int) throws -> [ExportPageInput] {
        try (1...count).map { index in
            try TestSupport.writePage(in: directory, name: "source_\(index).tiff", text: "PAGE \(index)")
        }
    }

    func testSingleScanProducesMultipagePDFAndOneJPGPerPage() throws {
        let request = makeRequest(pages: try makePages(3))
        let result = try ExportService.export(request) { _, _ in }

        XCTAssertEqual(result.pageCount, 3)
        XCTAssertEqual(result.pdfURLs.map(\.lastPathComponent), ["Document_001.pdf"])
        XCTAssertEqual(result.jpgURLs.map(\.lastPathComponent),
                       ["Document_001_Page_001.jpg", "Document_001_Page_002.jpg", "Document_001_Page_003.jpg"])

        let pdfURL = try XCTUnwrap(result.pdfURLs.first)
        XCTAssertEqual(PDFDocument(url: pdfURL)?.pageCount, 3)
        for url in result.jpgURLs {
            let size = try XCTUnwrap(TestSupport.pixelSize(of: url))
            XCTAssertEqual(size.width, 1240)
            XCTAssertEqual(size.height, 1754)
        }
    }

    func testPlannedFilesMatchWrittenFiles() throws {
        let request = makeRequest(pages: try makePages(2), title: "Courrier_007")
        let planned = ExportService.plannedFiles(for: request)
        let result = try ExportService.export(request) { _, _ in }
        XCTAssertEqual(planned.pdf, result.pdfURLs)
        XCTAssertEqual(planned.jpg, result.jpgURLs)
    }

    func testOnePDFPerPageMode() throws {
        var request = makeRequest(pages: try makePages(2))
        request.pdf.multipage = false
        let result = try ExportService.export(request) { _, _ in }
        XCTAssertEqual(result.pdfURLs.map(\.lastPathComponent), ["Document_001_Page_001.pdf", "Document_001_Page_002.pdf"])
        for url in result.pdfURLs {
            XCTAssertEqual(PDFDocument(url: url)?.pageCount, 1)
        }
        XCTAssertEqual(result.jpgURLs.count, 2)
    }

    func testIndependentJPGNameKeepsPageNumbering() throws {
        var request = makeRequest(pages: try makePages(2), title: "Contrat de location")
        request.jpgBaseName = "Contrat images"
        let result = try ExportService.export(request) { _, _ in }
        XCTAssertEqual(result.pdfURLs.map(\.lastPathComponent), ["Contrat de location.pdf"])
        XCTAssertEqual(result.jpgURLs.map(\.lastPathComponent),
                       ["Contrat images_Page_001.jpg", "Contrat images_Page_002.jpg"])
    }

    /// Nom exact des images, un seul chiffre, pas de numéro de document : la numérotation continue
    /// d'une numérisation à l'autre au lieu d'écraser ou de bloquer.
    func testExactJPGNamesContinueAcrossScans() throws {
        var request = makeRequest(pages: try makePages(2), title: "Cartes_001")
        request.jpgBaseName = "Carte"
        request.jpg.pageSeparator = " "
        request.jpg.pageDigits = 1
        let first = try ExportService.export(request) { _, _ in }
        XCTAssertEqual(first.jpgURLs.map(\.lastPathComponent), ["Carte 1.jpg", "Carte 2.jpg"])

        request.title = "Cartes_002"
        let second = try ExportService.export(request) { _, _ in }
        XCTAssertEqual(second.pdfURLs.map(\.lastPathComponent), ["Cartes_002.pdf"])
        XCTAssertEqual(second.jpgURLs.map(\.lastPathComponent), ["Carte 3.jpg", "Carte 4.jpg"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.jpgURLs[0].path))
    }

    /// Sans numéro de page, une numérisation d'une page donne exactement le nom choisi.
    func testJPGWithoutPageNumber() throws {
        var request = makeRequest(pages: try makePages(1), title: "Portrait")
        request.jpg.addPageNumber = false
        let result = try ExportService.export(request) { _, _ in }
        XCTAssertEqual(result.pdfURLs.map(\.lastPathComponent), ["Portrait.pdf"])
        XCTAssertEqual(result.jpgURLs.map(\.lastPathComponent), ["Portrait.jpg"])

        // Le même nom une seconde fois : rien n'est écrasé, l'enregistrement est refusé.
        XCTAssertThrowsError(try ExportService.export(request) { _, _ in }) { error in
            guard case ExportError.fileExists = error else {
                return XCTFail("Erreur inattendue : \(error)")
            }
        }
    }

    func testExistingFilesAreNeverOverwritten() throws {
        let request = makeRequest(pages: try makePages(1))
        _ = try ExportService.export(request) { _, _ in }
        let pdfURL = ExportService.plannedFiles(for: request).pdf[0]
        let before = try Data(contentsOf: pdfURL)

        XCTAssertThrowsError(try ExportService.export(request) { _, _ in }) { error in
            guard case ExportError.fileExists = error else {
                return XCTFail("Erreur inattendue : \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: pdfURL), before)
    }

    func testFailureLeavesNoPartialFile() throws {
        var pages = try makePages(2)
        pages.append(ExportPageInput(url: directory.appendingPathComponent("absente.tiff"), rotation: 0, dpi: 150))
        let request = makeRequest(pages: pages)
        XCTAssertThrowsError(try ExportService.export(request) { _, _ in })

        let planned = ExportService.plannedFiles(for: request)
        for url in planned.pdf + planned.jpg {
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "\(url.lastPathComponent) aurait dû être supprimé")
        }
    }

    func testRotationIsAppliedToBothOutputs() throws {
        let page = try TestSupport.writePage(in: directory, name: "paysage.tiff", width: 800, height: 1200,
                                             text: "ROTATION", rotation: 1)
        let result = try ExportService.export(makeRequest(pages: [page])) { _, _ in }
        let size = try XCTUnwrap(TestSupport.pixelSize(of: try XCTUnwrap(result.jpgURLs.first)))
        XCTAssertEqual(size.width, 1200)
        XCTAssertEqual(size.height, 800)

        let pdfPage = try XCTUnwrap(PDFDocument(url: try XCTUnwrap(result.pdfURLs.first))?.page(at: 0))
        let bounds = pdfPage.bounds(for: .mediaBox)
        XCTAssertGreaterThan(bounds.width, bounds.height)
    }

    func testJPGResolutionIsReducedIndependentlyOfPDF() throws {
        let page = try TestSupport.writePage(in: directory, name: "page.tiff", width: 1200, height: 1600, text: "DPI", dpi: 300)
        var request = makeRequest(pages: [page])
        request.jpg.dpi = 150
        let result = try ExportService.export(request) { _, _ in }
        let size = try XCTUnwrap(TestSupport.pixelSize(of: try XCTUnwrap(result.jpgURLs.first)))
        XCTAssertEqual(size.width, 600)
        XCTAssertEqual(size.height, 800)

        // Le PDF conserve la taille physique de la page : 1200 px à 300 ppp = 4 pouces = 288 points.
        let pdfPage = try XCTUnwrap(PDFDocument(url: try XCTUnwrap(result.pdfURLs.first))?.page(at: 0))
        XCTAssertEqual(pdfPage.bounds(for: .mediaBox).width, 288, accuracy: 1)
    }

    func testSubfolderPerDocument() throws {
        var request = makeRequest(pages: try makePages(2))
        request.jpg.subfolderPerDocument = true
        let result = try ExportService.export(request) { _, _ in }
        for url in result.jpgURLs {
            XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "Document_001")
        }
    }

    func testOnlyOneOutputEnabled() throws {
        var pdfOnly = makeRequest(pages: try makePages(1), title: "Seulement_PDF")
        pdfOnly.jpg.enabled = false
        let pdfResult = try ExportService.export(pdfOnly) { _, _ in }
        XCTAssertEqual(pdfResult.pdfURLs.count, 1)
        XCTAssertTrue(pdfResult.jpgURLs.isEmpty)

        var jpgOnly = makeRequest(pages: try makePages(1), title: "Seulement_JPG")
        jpgOnly.pdf.enabled = false
        let jpgResult = try ExportService.export(jpgOnly) { _, _ in }
        XCTAssertTrue(jpgResult.pdfURLs.isEmpty)
        XCTAssertEqual(jpgResult.jpgURLs.count, 1)

        var none = makeRequest(pages: try makePages(1), title: "Rien")
        none.pdf.enabled = false
        none.jpg.enabled = false
        XCTAssertThrowsError(try ExportService.export(none) { _, _ in })
    }

    /// OCR réel (Vision) : le texte reconnu alimente la recherche et la couche de texte du PDF.
    func testOCRMakesPDFSearchable() throws {
        let page = try TestSupport.writePage(in: directory, name: "facture.tiff", width: 1654, height: 2339,
                                             text: "FACTURE 2026\nMontant total", dpi: 200)
        let result = try ExportService.export(makeRequest(pages: [page], ocr: true)) { _, _ in }

        let recognized = TestSupport.fold(result.ocrText)
        try XCTSkipIf(recognized.isEmpty, "La reconnaissance de texte Vision n'est pas disponible sur cette machine.")
        XCTAssertTrue(recognized.contains("facture"), "Texte reconnu : \(result.ocrText)")
        XCTAssertTrue(recognized.contains("montant"), "Texte reconnu : \(result.ocrText)")

        let pdfText = TestSupport.fold(PDFTools.extractText(from: try XCTUnwrap(result.pdfURLs.first)))
        XCTAssertTrue(pdfText.contains("facture"), "Texte du PDF : \(pdfText)")
        let document = try XCTUnwrap(PDFDocument(url: try XCTUnwrap(result.pdfURLs.first)))
        XCTAssertFalse(document.findString("facture", withOptions: [.caseInsensitive]).isEmpty)
    }
}
