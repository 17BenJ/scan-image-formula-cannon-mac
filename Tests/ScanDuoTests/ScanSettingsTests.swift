import XCTest
@testable import ScanDuo

/// Réglages : valeurs par défaut, enregistrement et relecture tolérante.
final class ScanSettingsTests: XCTestCase {
    func testDefaults() {
        let input = InputSettings()
        XCTAssertTrue(input.duplex)
        XCTAssertEqual(input.dpi, 300)
        XCTAssertEqual(input.paperSize, .a4)
        XCTAssertEqual(input.colorMode, .color)

        let pdf = PDFSettings()
        XCTAssertTrue(pdf.enabled)
        XCTAssertTrue(pdf.multipage)
        XCTAssertTrue(pdf.ocrEnabled)
        XCTAssertEqual(pdf.baseName, "Document")

        let jpg = JPGSettings()
        XCTAssertTrue(jpg.enabled)
        XCTAssertEqual(jpg.pageSeparator, "_Page_")
        XCTAssertEqual(jpg.pageDigits, 3)
    }

    func testRoundTrip() throws {
        var input = InputSettings()
        input.scannerID = "twain:Canon DR-C225 TWAIN"
        input.duplex = false
        input.dpi = 600
        input.paperSize = .legal
        input.colorMode = .blackAndWhite
        input.brightness = -20
        input.contrast = 35
        input.blankSensitivity = 80
        let decodedInput = try JSONDecoder().decode(InputSettings.self, from: JSONEncoder().encode(input))
        XCTAssertEqual(decodedInput, input)

        var pdf = PDFSettings()
        pdf.multipage = false
        pdf.compression = .lossless
        pdf.quality = 60
        pdf.maxDPI = 200
        pdf.ocrLanguage = .french
        pdf.baseName = "Facture"
        pdf.folderPath = "/tmp/pdf"
        let decodedPDF = try JSONDecoder().decode(PDFSettings.self, from: JSONEncoder().encode(pdf))
        XCTAssertEqual(decodedPDF, pdf)

        var jpg = JPGSettings()
        jpg.quality = 92
        jpg.dpi = 150
        jpg.progressive = true
        jpg.grayscale = true
        jpg.pageSeparator = "-"
        jpg.pageDigits = 2
        jpg.subfolderPerDocument = true
        jpg.folderPath = "/tmp/jpg"
        let decodedJPG = try JSONDecoder().decode(JPGSettings.self, from: JSONEncoder().encode(jpg))
        XCTAssertEqual(decodedJPG, jpg)
    }

    /// Des préférences enregistrées par une version antérieure (clés manquantes ou valeurs inconnues)
    /// ne doivent jamais faire perdre les autres réglages.
    func testDecodingToleratesMissingAndInvalidKeys() throws {
        let partial = Data(#"{"dpi": 200, "duplex": false, "paperSize": "format-inconnu"}"#.utf8)
        let input = try JSONDecoder().decode(InputSettings.self, from: partial)
        XCTAssertEqual(input.dpi, 200)
        XCTAssertFalse(input.duplex)
        XCTAssertEqual(input.paperSize, .a4)
        XCTAssertEqual(input.colorMode, .color)
        XCTAssertTrue(input.skipBlankPages)

        let pdf = try JSONDecoder().decode(PDFSettings.self, from: Data(#"{"baseName": "Courrier"}"#.utf8))
        XCTAssertEqual(pdf.baseName, "Courrier")
        XCTAssertTrue(pdf.enabled)
        XCTAssertEqual(pdf.quality, 75)

        let jpg = try JSONDecoder().decode(JPGSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(jpg, JPGSettings())
    }

    func testBridgeArguments() {
        XCTAssertEqual(ColorMode.color.bridgeArgument, "color")
        XCTAssertEqual(ColorMode.grayscale.bridgeArgument, "gray")
        XCTAssertEqual(ColorMode.blackAndWhite.bridgeArgument, "bw")
        XCTAssertEqual(PaperSize.auto.bridgeArgument, "auto")
        XCTAssertEqual(PaperSize.businessCard.bridgeArgument, "card")
        XCTAssertNil(PaperSize.auto.millimeters)
        XCTAssertEqual(PaperSize.a4.millimeters?.width, 210)
    }
}
