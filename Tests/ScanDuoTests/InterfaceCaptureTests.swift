import XCTest
import SwiftUI
import AppKit
@testable import ScanDuo

/// Affiche les fenêtres principales avec des données d'essai et enregistre une image de chacune,
/// pour contrôler la mise en page à chaque compilation.
///
/// Ce test ne s'exécute que si la variable d'environnement SCANDUO_CAPTURES_DIR est définie.
/// Il n'utilise ni les préférences ni la bibliothèque de l'utilisateur.
@MainActor
final class InterfaceCaptureTests: XCTestCase {
    private var work: URL!
    private var output: URL!
    private var suiteName: String!

    func testCaptureMainWindows() async throws {
        guard let path = ProcessInfo.processInfo.environment["SCANDUO_CAPTURES_DIR"], !path.isEmpty else {
            throw XCTSkip("Captures d'interface désactivées (SCANDUO_CAPTURES_DIR non défini).")
        }
        output = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        work = try TestSupport.makeTemporaryDirectory()
        suiteName = "ScanDuoCaptures-\(UUID().uuidString)"
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: work)
        }

        _ = NSApplication.shared
        NSApp.setActivationPolicy(.regular)

        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        let settings = SettingsStore(defaults: defaults)
        settings.pdf.folderPath = work.appendingPathComponent("PDF").path
        settings.jpg.folderPath = work.appendingPathComponent("JPG").path
        let library = LibraryStore(indexURL: work.appendingPathComponent("library.json"))
        let appState = AppState(settings: settings, library: library)

        try populate(library: library, settings: settings)

        // 1. Réglages du scanner : trois colonnes.
        try await capture(ScanSettingsView().injecting(appState), size: CGSize(width: 1180, height: 760), name: "1-reglages-trois-colonnes")

        // 2. Prévisualisation et édition, avec un document de six pages.
        let session = try makeSession(settings: settings)
        appState.session = session
        appState.scanNotices = ["1 page blanche a été ignorée."]
        try await capture(EditorRootView().injecting(appState), size: CGSize(width: 1240, height: 820), name: "2-previsualisation-edition")
        appState.session = nil
        appState.scanNotices = []

        // 3 à 6. Fenêtre principale.
        appState.sidebarSelection = .dashboard
        try await capture(MainView().injecting(appState), size: CGSize(width: 1240, height: 800), name: "3-tableau-de-bord")
        appState.sidebarSelection = .documents
        try await capture(MainView().injecting(appState), size: CGSize(width: 1240, height: 800), name: "4-mes-documents")
        appState.sidebarSelection = .folders
        try await capture(MainView().injecting(appState), size: CGSize(width: 1240, height: 800), name: "5-mes-dossiers")
        appState.sidebarSelection = .history
        try await capture(MainView().injecting(appState), size: CGSize(width: 1240, height: 800), name: "6-historique")

        // 7. Recherche dans le texte des documents.
        appState.sidebarSelection = .documents
        appState.searchText = "facture"
        try await capture(MainView().injecting(appState), size: CGSize(width: 1240, height: 800), name: "7-recherche")
        appState.searchText = ""

        session.deleteFiles()
    }

    // MARK: - Données d'essai

    private func samplePage(_ name: String, text: String) throws -> ExportPageInput {
        try TestSupport.writePage(in: work, name: name, width: 1240, height: 1754, text: text, dpi: 150)
    }

    /// Crée de vrais documents (PDF + JPG) avec la chaîne d'export de l'application.
    private func populate(library: LibraryStore, settings: SettingsStore) throws {
        let invoices = try XCTUnwrap(library.createFolder(name: "Factures", parentID: nil))
        let year = try XCTUnwrap(library.createFolder(name: "2026", parentID: invoices.id))
        _ = library.createFolder(name: "Banque", parentID: nil)
        _ = library.createFolder(name: "Santé", parentID: nil)

        let samples: [(text: String, pages: Int, category: String, keywords: [String], folder: UUID?, archived: Bool)] = [
            ("FACTURE 2026\nÉlectricité\nMontant total", 3, "Factures", ["énergie", "logement"], year.id, false),
            ("RELEVÉ DE COMPTE\nNovembre 2026", 2, "Banque", ["compte courant"], nil, false),
            ("CONTRAT\nLocation", 4, "Contrats", ["bail"], nil, false),
            ("ATTESTATION\nAssurance habitation", 1, "Assurance", [], nil, true),
        ]
        for (index, sample) in samples.enumerated() {
            let number = index + 1
            let title = FileNaming.documentName(base: "Document", number: number)
            let pages = try (1...sample.pages).map { page in
                try samplePage("doc\(number)_\(page).tiff", text: "\(sample.text)\nPage \(page)")
            }
            var pdf = settings.pdf
            pdf.ocrEnabled = false
            let request = ExportRequest(pages: pages, title: title, jpgBaseName: title, pdf: pdf, jpg: settings.jpg)
            let result = try ExportService.export(request) { _, _ in }

            var document = LibraryDocument(title: title)
            document.pdfPaths = result.pdfURLs.map(\.path)
            document.jpgPaths = result.jpgURLs.map(\.path)
            document.pageCount = result.pageCount
            document.ocrText = sample.text
            document.category = sample.category
            document.keywords = sample.keywords
            document.folderID = sample.folder
            document.isArchived = sample.archived
            document.scannerName = "Canon DR-C225 TWAIN"
            document.dpi = 300
            document.colorMode = "Couleur"
            library.add(document)
            settings.commitDocumentNumber(number, base: "Document")

            var entry = ScanHistoryEntry()
            entry.scannerName = "Canon DR-C225 TWAIN"
            entry.pageCount = result.pageCount
            entry.duplex = true
            entry.dpi = 300
            entry.colorMode = "Couleur"
            entry.outcome = .saved
            entry.documentTitle = title
            entry.documentID = document.id
            library.addHistory(entry)
        }
        var failed = ScanHistoryEntry()
        failed.scannerName = "Canon DR-C225 TWAIN"
        failed.outcome = .failed
        failed.dpi = 300
        failed.colorMode = "Couleur"
        failed.message = "Le chargeur est vide."
        library.addHistory(failed)
    }

    private func makeSession(settings: SettingsStore) throws -> ScanSession {
        let directory = work.appendingPathComponent("session", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = ScanSession(directory: directory, inputSettings: settings.input,
                                  device: .twain(sourceName: "Canon DR-C225 TWAIN"),
                                  baseName: "Document", documentNumber: settings.nextDocumentNumber(base: "Document"))
        let texts = ["FACTURE 2026\nÉlectricité", "Détail de la\nconsommation", "Conditions\ngénérales", "Échéancier",
                     "Coupon de\npaiement", "Informations\nutiles"]
        session.pages = try texts.enumerated().map { index, text in
            let url = directory.appendingPathComponent("page_\(index + 1).tiff")
            let image = TestSupport.makePageImage(width: 1240, height: 1754, text: "\(text)\nPage \(index + 1)")
            XCTAssertTrue(ImageProcessing.writeTIFF(image, to: url, dpi: 150))
            return ScannedPage(imageURL: url, pixelWidth: 1240, pixelHeight: 1754, dpi: 150)
        }
        return session
    }

    // MARK: - Capture

    private func capture<Content: View>(_ view: Content, size: CGSize, name: String) async throws {
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "ScanDuo"
        window.contentView = hosting
        window.setContentSize(size)
        window.center()
        window.orderFrontRegardless()

        // Laisse à l'interface le temps de se mettre en page et de charger ses images.
        for _ in 0..<12 {
            try await Task.sleep(nanoseconds: 150_000_000)
            window.contentView?.layoutSubtreeIfNeeded()
        }

        let target: NSView = window.contentView?.superview ?? hosting
        let bounds = target.bounds
        let representation = try XCTUnwrap(target.bitmapImageRepForCachingDisplay(in: bounds))
        target.cacheDisplay(in: bounds, to: representation)
        let data = try XCTUnwrap(representation.representation(using: .png, properties: [:]))
        try data.write(to: output.appendingPathComponent("\(name).png"))

        window.orderOut(nil)
        window.contentView = nil
    }
}
