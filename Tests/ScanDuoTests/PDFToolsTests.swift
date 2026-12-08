import XCTest
import PDFKit
@testable import ScanDuo

final class PDFToolsTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try TestSupport.makeTemporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Crée un PDF de `pageCount` pages avec la chaîne d'export de l'application.
    private func makePDF(named title: String, pageCount: Int) throws -> URL {
        let pages = try (1...pageCount).map { index in
            try TestSupport.writePage(in: directory, name: "\(title)_\(index).tiff", width: 620, height: 877, text: "P\(index)")
        }
        var pdf = PDFSettings()
        pdf.folderPath = directory.path
        pdf.ocrEnabled = false
        var jpg = JPGSettings()
        jpg.enabled = false
        let request = ExportRequest(pages: pages, title: title, jpgBaseName: title, pdf: pdf, jpg: jpg)
        return try XCTUnwrap(try ExportService.export(request) { _, _ in }.pdfURLs.first)
    }

    func testParseRanges() {
        XCTAssertEqual(PDFTools.parseRanges("1-3, 5, 8-10", pageCount: 10), [1...3, 5...5, 8...10])
        XCTAssertEqual(PDFTools.parseRanges("2 – 4; 6", pageCount: 6), [2...4, 6...6])
        XCTAssertNil(PDFTools.parseRanges("", pageCount: 5))
        XCTAssertNil(PDFTools.parseRanges("0-2", pageCount: 5))
        XCTAssertNil(PDFTools.parseRanges("4-2", pageCount: 5))
        XCTAssertNil(PDFTools.parseRanges("1-9", pageCount: 5))
        XCTAssertNil(PDFTools.parseRanges("un, deux", pageCount: 5))
    }

    func testMergeKeepsPageOrderAndNeverOverwrites() throws {
        let first = try makePDF(named: "Premier", pageCount: 2)
        let second = try makePDF(named: "Second", pageCount: 3)
        let destination = directory.appendingPathComponent("Fusion.pdf")

        try PDFTools.merge([first, second], into: destination)
        XCTAssertEqual(PDFTools.pageCount(of: destination), 5)
        // Les originaux sont conservés.
        XCTAssertEqual(PDFTools.pageCount(of: first), 2)
        XCTAssertEqual(PDFTools.pageCount(of: second), 3)

        XCTAssertThrowsError(try PDFTools.merge([first, second], into: destination))
        XCTAssertThrowsError(try PDFTools.merge([], into: directory.appendingPathComponent("Vide.pdf")))
    }

    func testSplitCreatesOneFilePerRange() throws {
        let source = try makePDF(named: "Dossier", pageCount: 5)
        let parts = try PDFTools.split(source, ranges: [1...2, 3...5], into: directory, baseName: "Dossier")
        XCTAssertEqual(parts.map(\.lastPathComponent), ["Dossier_partie_01.pdf", "Dossier_partie_02.pdf"])
        XCTAssertEqual(PDFTools.pageCount(of: parts[0]), 2)
        XCTAssertEqual(PDFTools.pageCount(of: parts[1]), 3)
        XCTAssertEqual(PDFTools.pageCount(of: source), 5)

        XCTAssertThrowsError(try PDFTools.split(source, ranges: [4...9], into: directory, baseName: "Dossier"))
    }
}
