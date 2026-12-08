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

        // 1. Réglages du scanner : trois colonnes (taille par défaut, puis taille minimale).
        try await capture(ScanSettingsView().injecting(appState), size: CGSize(width: 1180, height: 760), name: "1-reglages-trois-colonnes")
        try await capture(ScanSettingsView().injecting(appState), size: CGSize(width: 1040, height: 640), name: "1b-reglages-taille-minimale")

        // 2. Prévisualisation et édition, avec un document de six pages (taille par défaut, puis taille minimale).
        let session = try makeSession(settings: settings)
        appState.session = session
        appState.scanNotices = ["1 page blanche a été ignorée."]
        try await capture(EditorRootView().injecting(appState), size: CGSize(width: 1240, height: 820), name: "2-previsualisation-edition")
        appState.scanNotices = []
        try await capture(EditorRootView().injecting(appState), size: CGSize(width: 900, height: 600), name: "2b-edition-taille-minimale")

        // 2c. Demande affichée par « Rescanner cette page ».
        let secondPage = try XCTUnwrap(session.pages.dropFirst().first)
        try await capture(RescanSheet(session: session, pageID: secondPage.id) { _ in }.injecting(appState),
                          size: CGSize(width: 560, height: 300), name: "2c-rescanner-cette-page")
        appState.session = nil

        // 3 à 6. Fenêtre principale, avec les dimensions minimales fixées par l'application.
        appState.sidebarSelection = .dashboard
        try await capture(mainWindowContent(appState), size: CGSize(width: 1240, height: 800), fullSizeContent: true, name: "3-tableau-de-bord")
        appState.sidebarSelection = .documents
        try await capture(mainWindowContent(appState), size: CGSize(width: 1240, height: 800), fullSizeContent: true, name: "4-mes-documents")
        appState.sidebarSelection = .folders
        try await capture(mainWindowContent(appState), size: CGSize(width: 1240, height: 800), fullSizeContent: true, name: "5-mes-dossiers")
        appState.sidebarSelection = .history
        try await capture(mainWindowContent(appState), size: CGSize(width: 1240, height: 800), fullSizeContent: true, name: "6-historique")

        // 7. Recherche dans le texte des documents.
        appState.sidebarSelection = .documents
        appState.searchText = "facture"
        try await capture(mainWindowContent(appState), size: CGSize(width: 1240, height: 800), fullSizeContent: true, name: "7-recherche")
        appState.searchText = ""

        // Mesures : hauteur que chaque vue réclame quand on lui propose peu de place.
        appState.sidebarSelection = .dashboard
        logFittingSize("MainView (tableau de bord)", MainView().injecting(appState))
        appState.sidebarSelection = .documents
        logFittingSize("MainView (documents)", MainView().injecting(appState))
        logFittingSize("DashboardView", DashboardView().injecting(appState))
        logFittingSize("DocumentListView", DocumentListView(scope: .active).injecting(appState))
        logFittingSize("FoldersOverviewView", FoldersOverviewView().injecting(appState))
        logFittingSize("HistoryView", HistoryView().injecting(appState))
        logFittingSize("ScannerStatusLine", ScannerStatusLine().injecting(appState))
        appState.sidebarSelection = .dashboard
        try await capture(MainView().injecting(appState), size: CGSize(width: 1000, height: 640), fullSizeContent: true,
                          name: "8z-mesure-sans-cadre")

        // Mesures en fenêtre : taille minimale réclamée par chaque vue une fois affichée.
        logSplitViewDefaults("avant les mesures")
        for selection in [SidebarItem.dashboard, .documents, .folders, .history] {
            appState.sidebarSelection = selection
            try await measure("MainView \(selection)", MainView().injecting(appState))
        }
        appState.sidebarSelection = .dashboard
        try await measure("DashboardView seule", DashboardView().injecting(appState), fullSizeContent: false)
        try await measure("DocumentListView seule", DocumentListView(scope: .active).injecting(appState), fullSizeContent: false)
        try await measure("HistoryView seule", HistoryView().injecting(appState), fullSizeContent: false)
        try await measure("Split : texte + tableau de bord",
                          NavigationSplitView { Text("a") } detail: { DashboardView() }.injecting(appState))
        try await measure("Split : liste + vide",
                          NavigationSplitView { List { Text("a"); Text("b") }.listStyle(.sidebar) } detail: { Color.clear })
        try await measure("Split : liste avec pied + vide",
                          NavigationSplitView {
                              List { Text("a"); Text("b") }.listStyle(.sidebar)
                                  .safeAreaInset(edge: .bottom) { ScannerStatusLine().padding(10) }
                          } detail: { Color.clear }.injecting(appState))
        try await measure("Split : liste + vide, avec recherche et barre d'outils",
                          NavigationSplitView { List { Text("a"); Text("b") }.listStyle(.sidebar) } detail: { Color.clear }
                              .searchable(text: .constant(""), placement: .toolbar, prompt: "Rechercher")
                              .toolbar { Button("Numériser") {} })
        logSplitViewDefaults("après les mesures")

        // 8. Fenêtre principale à sa taille minimale.
        appState.sidebarSelection = .dashboard
        try await capture(mainWindowContent(appState), size: CGSize(width: 1000, height: 640), fullSizeContent: true, name: "8-tableau-de-bord-taille-minimale")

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
        session.pages = texts.enumerated().map { index, text in
            let url = directory.appendingPathComponent("page_\(index + 1).tiff")
            let image = TestSupport.makePageImage(width: 1240, height: 1754, text: "\(text)\nPage \(index + 1)")
            XCTAssertTrue(ImageProcessing.writeTIFF(image, to: url, dpi: 150))
            return ScannedPage(imageURL: url, pixelWidth: 1240, pixelHeight: 1754, dpi: 150)
        }
        return session
    }

    // MARK: - Capture

    /// Contenu de la fenêtre principale, tel que `ScanDuoApp` le présente.
    private func mainWindowContent(_ appState: AppState) -> some View {
        MainView().injecting(appState).frame(minWidth: 1000, minHeight: 640)
    }

    /// Affiche une vue dans une petite fenêtre et consigne la taille minimale que SwiftUI lui impose.
    private func measure<Content: View>(_ name: String, _ view: Content, fullSizeContent: Bool = true) async throws {
        let hosting = NSHostingView(rootView: view)
        hosting.sizingOptions = [.minSize]
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        if fullSizeContent { style.insert(.fullSizeContentView) }
        let window = CaptureWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 300), styleMask: style,
                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.setContentSize(CGSize(width: 700, height: 300))
        window.orderFrontRegardless()
        for _ in 0..<5 {
            try await Task.sleep(nanoseconds: 150_000_000)
            window.contentView?.layoutSubtreeIfNeeded()
        }
        print("MINIMUM \(name) : fenêtre \(Int(window.frame.width))x\(Int(window.frame.height))"
              + " ; minimum \(Int(window.contentMinSize.width))x\(Int(window.contentMinSize.height))")
        window.orderOut(nil)
        window.contentView = nil
    }

    private func logSplitViewDefaults(_ moment: String) {
        let entries = UserDefaults.standard.dictionaryRepresentation()
            .filter { $0.key.contains("NSSplitView") || $0.key.contains("NSWindow Frame") }
        print("PREFERENCES \(moment) : \(entries)")
    }

    private func logFittingSize<Content: View>(_ name: String, _ view: Content) {
        let controller = NSHostingController(rootView: view)
        let small = controller.sizeThatFits(in: CGSize(width: 1000, height: 200))
        let large = controller.sizeThatFits(in: CGSize(width: 1000, height: 2000))
        print("MESURE \(name) : proposé 1000x200 -> \(Int(small.width))x\(Int(small.height))"
              + " ; proposé 1000x2000 -> \(Int(large.width))x\(Int(large.height))")
    }

    private func capture<Content: View>(_ view: Content, size: CGSize, fullSizeContent: Bool = false,
                                        name: String) async throws {
        let hosting = NSHostingView(rootView: view)
        // Comme dans l'application : le contenu impose sa taille minimale, pas sa taille idéale.
        hosting.sizingOptions = [.minSize]
        var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
        if fullSizeContent { style.insert(.fullSizeContentView) }
        let window = CaptureWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style,
                                   backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "ScanDuo"
        window.contentView = hosting
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(x: 0, y: 0))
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

        let screen = NSScreen.main?.frame.size ?? .zero
        print("CAPTURE \(name) : demandé \(Int(size.width))x\(Int(size.height))"
              + " ; fenêtre \(Int(window.frame.width))x\(Int(window.frame.height))"
              + " ; contenu \(Int(hosting.frame.width))x\(Int(hosting.frame.height))"
              + " ; minimum \(Int(window.contentMinSize.width))x\(Int(window.contentMinSize.height))"
              + " ; idéal \(Int(hosting.fittingSize.width))x\(Int(hosting.fittingSize.height))"
              + " ; écran \(Int(screen.width))x\(Int(screen.height))")

        // Le contenu ne doit pas imposer une fenêtre plus grande que celle demandée.
        if !name.contains("mesure") {
            XCTAssertLessThanOrEqual(hosting.frame.width, size.width + 1, "\(name) : contenu plus large que la fenêtre")
            XCTAssertLessThanOrEqual(hosting.frame.height, size.height + 60, "\(name) : contenu plus haut que la fenêtre")
        }

        window.orderOut(nil)
        window.contentView = nil
    }
}

/// Fenêtre qui garde la taille demandée, même sur le petit écran virtuel d'un Mac de compilation.
private final class CaptureWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}
