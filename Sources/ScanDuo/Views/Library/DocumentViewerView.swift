import SwiftUI
import PDFKit
import AppKit

/// État de la visionneuse : document affiché et recherche dans son texte.
@MainActor
final class PDFViewerModel: ObservableObject {
    let pdfView: PDFView

    @Published private(set) var matchCount = 0
    /// Rang (à partir de 0) de l'occurrence affichée.
    @Published private(set) var currentIndex = 0
    @Published private(set) var pageCount = 0
    @Published private(set) var hasText = false
    @Published private(set) var loadFailed = false

    private var matches: [PDFSelection] = []

    init() {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = NSColor.underPageBackgroundColor
        pdfView = view
    }

    func load(_ url: URL) {
        clearSearch()
        guard let document = PDFDocument(url: url) else {
            pdfView.document = nil
            pageCount = 0
            hasText = false
            loadFailed = true
            return
        }
        loadFailed = false
        pdfView.document = document
        pdfView.autoScales = true
        pageCount = document.pageCount
        let text = document.string ?? ""
        hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Recherche toutes les occurrences, les surligne et affiche la première.
    func search(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let document = pdfView.document, !trimmed.isEmpty else {
            clearSearch()
            return
        }
        let found = document.findString(trimmed, withOptions: [.caseInsensitive, .diacriticInsensitive])
        for selection in found {
            selection.color = NSColor.systemYellow.withAlphaComponent(0.55)
        }
        matches = found
        matchCount = found.count
        currentIndex = 0
        pdfView.highlightedSelections = found.isEmpty ? nil : found
        if found.isEmpty {
            pdfView.clearSelection()
        } else {
            showCurrentMatch()
        }
    }

    func clearSearch() {
        matches = []
        matchCount = 0
        currentIndex = 0
        pdfView.highlightedSelections = nil
        pdfView.clearSelection()
    }

    func nextMatch() {
        guard !matches.isEmpty else { return }
        currentIndex = (currentIndex + 1) % matches.count
        showCurrentMatch()
    }

    func previousMatch() {
        guard !matches.isEmpty else { return }
        currentIndex = (currentIndex - 1 + matches.count) % matches.count
        showCurrentMatch()
    }

    private func showCurrentMatch() {
        guard matches.indices.contains(currentIndex) else { return }
        let selection = matches[currentIndex]
        pdfView.setCurrentSelection(selection, animate: true)
        pdfView.go(to: selection)
    }

    func zoomIn() {
        pdfView.autoScales = false
        pdfView.zoomIn(nil)
    }

    func zoomOut() {
        pdfView.autoScales = false
        pdfView.zoomOut(nil)
    }

    func zoomToFit() {
        pdfView.autoScales = true
    }
}

/// Affiche le PDFView géré par le modèle de la visionneuse.
@MainActor
struct PDFViewContainer: NSViewRepresentable {
    let model: PDFViewerModel

    func makeNSView(context: Context) -> PDFView {
        model.pdfView
    }

    func updateNSView(_ nsView: PDFView, context: Context) {}
}

/// Visionneuse intégrée : consultation d'un document et recherche de mots ou d'expressions dans son texte.
@MainActor
struct DocumentViewerView: View {
    let document: LibraryDocument
    let initialQuery: String

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PDFViewerModel()
    @State private var query = ""
    @State private var selectedPDFPath = ""

    init(document: LibraryDocument, initialQuery: String = "") {
        self.document = document
        self.initialQuery = initialQuery
    }

    private var pdfFiles: [URL] { DocumentActions.existingPDFs(of: document) }
    private var imageFiles: [URL] { DocumentActions.existingJPGs(of: document) }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            content
        }
        .frame(minWidth: 860, idealWidth: 980, minHeight: 640, idealHeight: 760)
        .onAppear { start() }
    }

    private func start() {
        query = initialQuery
        if let first = pdfFiles.first {
            selectedPDFPath = first.path
            model.load(first)
            if !initialQuery.isEmpty {
                model.search(initialQuery)
            }
        }
    }

    // MARK: - Barre supérieure

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: pdfFiles.isEmpty ? "photo.on.rectangle" : "doc.richtext")
                .foregroundStyle(Color.accentColor)
            Text(document.title)
                .font(.headline)
                .lineLimit(1)
            if pdfFiles.count > 1 {
                filePicker
            }
            Spacer(minLength: 12)
            if !pdfFiles.isEmpty {
                searchControls
                zoomControls
            }
            Button("Fermer") { dismiss() }
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var filePicker: some View {
        Picker("Fichier", selection: $selectedPDFPath) {
            ForEach(pdfFiles, id: \.path) { url in
                Text(url.lastPathComponent).tag(url.path)
            }
        }
        .labelsHidden()
        .frame(maxWidth: 240)
        .onChange(of: selectedPDFPath) { newPath in
            guard !newPath.isEmpty else { return }
            model.load(URL(fileURLWithPath: newPath))
            if !query.isEmpty { model.search(query) }
        }
    }

    private var searchControls: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Rechercher dans le document", text: $query)
                    .textFieldStyle(.plain)
                    .frame(width: 210)
                    .onSubmit {
                        if model.matchCount > 0 { model.nextMatch() } else { model.search(query) }
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Effacer la recherche")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7).fill(Theme.cardBackground))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Theme.separator, lineWidth: 1))
            .onChange(of: query) { newValue in
                model.search(newValue)
            }

            Text(matchLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minWidth: 84, alignment: .leading)

            Button {
                model.previousMatch()
            } label: {
                Image(systemName: "chevron.up")
            }
            .disabled(model.matchCount == 0)
            .help("Occurrence précédente")

            Button {
                model.nextMatch()
            } label: {
                Image(systemName: "chevron.down")
            }
            .disabled(model.matchCount == 0)
            .help("Occurrence suivante")
        }
        .disabled(!model.hasText)
        .help(model.hasText ? "Recherche dans le texte du document" : "Ce PDF ne contient pas de texte reconnu (OCR désactivé lors de la numérisation).")
    }

    private var matchLabel: String {
        if !model.hasText { return "Pas de texte" }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "" }
        if model.matchCount == 0 { return "Aucun résultat" }
        return "\(model.currentIndex + 1) sur \(model.matchCount)"
    }

    private var zoomControls: some View {
        HStack(spacing: 2) {
            Button {
                model.zoomOut()
            } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .help("Réduire")
            Button {
                model.zoomToFit()
            } label: {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
            }
            .help("Ajuster à la fenêtre")
            Button {
                model.zoomIn()
            } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .help("Agrandir")
        }
    }

    // MARK: - Contenu

    @ViewBuilder
    private var content: some View {
        if !pdfFiles.isEmpty {
            if model.loadFailed {
                EmptyStateView(systemImage: "exclamationmark.triangle",
                               title: "PDF illisible",
                               message: "Le fichier PDF de ce document ne peut pas être ouvert.")
            } else {
                PDFViewContainer(model: model)
            }
        } else if !imageFiles.isEmpty {
            ImagePagesView(urls: imageFiles)
        } else {
            EmptyStateView(systemImage: "questionmark.folder",
                           title: "Fichiers introuvables",
                           message: "Les fichiers de ce document n'existent plus à leur emplacement d'origine. Ils ont peut-être été déplacés ou supprimés hors de ScanDuo.")
        }
    }
}

/// Affiche les images JPG d'un document sans PDF, les unes sous les autres.
@MainActor
struct ImagePagesView: View {
    let urls: [URL]

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 16) {
                ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                    VStack(spacing: 6) {
                        ImageFileView(url: url, maxPixelSize: 2000)
                            .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                        Text("Page \(index + 1) — \(url.lastPathComponent)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

/// Image chargée depuis un fichier, réduite à la taille indiquée.
@MainActor
struct ImageFileView: View {
    let url: URL
    let maxPixelSize: Int

    @State private var image: NSImage?
    @State private var loadedPath = ""

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Theme.cardBackground)
                    .overlay(
                        Image(systemName: "photo")
                            .font(.largeTitle)
                            .foregroundStyle(.tertiary)
                    )
                    .frame(minHeight: 160)
            }
        }
        .onAppear { load() }
        .onChange(of: url) { _ in load() }
    }

    private func load() {
        guard loadedPath != url.path else { return }
        loadedPath = url.path
        image = ImageProcessing.thumbnail(at: url, maxPixelSize: maxPixelSize, quarterTurns: 0)
    }
}
