import XCTest
import CoreGraphics
@testable import ScanDuo

final class ImageProcessingTests: XCTestCase {
    func testBlankPageDetection() {
        let blank = TestSupport.makePageImage()
        let written = TestSupport.makePageImage(text: "Bonjour, ceci est une page\navec du texte imprimé\nsur plusieurs lignes\npour vérifier la détection")
        XCTAssertTrue(ImageProcessing.isBlank(blank, sensitivity: 50))
        XCTAssertTrue(ImageProcessing.isBlank(blank, sensitivity: 0))
        XCTAssertFalse(ImageProcessing.isBlank(written, sensitivity: 50))
        XCTAssertFalse(ImageProcessing.isBlank(written, sensitivity: 100))
        XCTAssertLessThan(ImageProcessing.blankThreshold(sensitivity: 0), ImageProcessing.blankThreshold(sensitivity: 100))
    }

    func testNeutralAdjustmentChangesNothing() {
        let table = ImageProcessing.adjustmentTable(brightness: 0, contrast: 0)
        XCTAssertEqual(table.count, 256)
        for value in 0..<256 {
            XCTAssertEqual(Int(table[value]), value)
        }
    }

    func testBrightnessAndContrastTables() {
        let brighter = ImageProcessing.adjustmentTable(brightness: 40, contrast: 0)
        XCTAssertGreaterThan(brighter[100], 100)
        let darker = ImageProcessing.adjustmentTable(brightness: -40, contrast: 0)
        XCTAssertLessThan(darker[100], 100)

        let contrasted = ImageProcessing.adjustmentTable(brightness: 0, contrast: 60)
        XCTAssertLessThan(contrasted[60], 60)
        XCTAssertGreaterThan(contrasted[200], 200)
        XCTAssertEqual(Int(contrasted[128]), 128, accuracy: 2)
    }

    func testAdjustedImageKeepsItsSize() throws {
        let image = TestSupport.makePageImage(width: 400, height: 300, text: "Test")
        let adjusted = try XCTUnwrap(ImageProcessing.adjusted(image, brightness: 20, contrast: 20))
        XCTAssertEqual(adjusted.width, 400)
        XCTAssertEqual(adjusted.height, 300)
    }

    func testRotationSwapsDimensions() throws {
        let image = TestSupport.makePageImage(width: 400, height: 300)
        let quarter = try XCTUnwrap(ImageProcessing.rotated(image, quarterTurns: 1))
        XCTAssertEqual(quarter.width, 300)
        XCTAssertEqual(quarter.height, 400)
        let half = try XCTUnwrap(ImageProcessing.rotated(image, quarterTurns: 2))
        XCTAssertEqual(half.width, 400)
        XCTAssertEqual(half.height, 300)
        let none = try XCTUnwrap(ImageProcessing.rotated(image, quarterTurns: 0))
        XCTAssertEqual(none.width, 400)
    }

    func testJPEGEncodingAndTIFFRoundTrip() throws {
        let directory = try TestSupport.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let image = TestSupport.makePageImage(width: 600, height: 800, text: "JPEG")
        let high = try XCTUnwrap(ImageProcessing.jpegData(image, quality: 95, dpi: 300))
        let low = try XCTUnwrap(ImageProcessing.jpegData(image, quality: 20, dpi: 300))
        XCTAssertGreaterThan(high.count, low.count)

        let jpegURL = directory.appendingPathComponent("essai.jpg")
        try high.write(to: jpegURL)
        let jpegInfo = try XCTUnwrap(ImageProcessing.imageInfo(at: jpegURL))
        XCTAssertEqual(jpegInfo.width, 600)
        XCTAssertEqual(jpegInfo.height, 800)
        XCTAssertEqual(jpegInfo.dpi, 300)

        let tiffURL = directory.appendingPathComponent("essai.tiff")
        XCTAssertTrue(ImageProcessing.writeTIFF(image, to: tiffURL, dpi: 200))
        let tiffInfo = try XCTUnwrap(ImageProcessing.imageInfo(at: tiffURL))
        XCTAssertEqual(tiffInfo.width, 600)
        XCTAssertEqual(tiffInfo.dpi, 200)
    }
}
