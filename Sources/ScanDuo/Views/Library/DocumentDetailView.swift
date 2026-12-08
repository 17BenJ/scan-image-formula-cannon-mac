import SwiftUI
import PDFKit
import AppKit

/// Aperçu de la première page d'un document (PDF ou image).
@MainActor
struct DocumentThumbnailView: View {
    let document: LibraryDocument
    var maxPixelSize: Int = 900

    @State private var image: NSImage?
    @State private var loadedKey = ""

    private var key: String {
        (DocumentActions.previewFile(of: document)?.path ?? "") + "|" + document.title
    }

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .shadow(color: .black.opacity(0.18), radius: 4, y: 1)
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "questionmark.folder")
                        .font(.system(size: 34, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("Fichier introuvable sur le disque")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        .onAppear { load() }
        .onChange(of: key) { _ in load() }
    }

    private func load() {
        guard loadedKey != key else { return }
        loadedKey = key
        image = DocumentThumbnailView.render(document, maxPixelSize: maxPixelSize)
    }

    /// Rend la première page du PDF, ou charge la première image du document.
    static func render(_ document: LibraryDocument, maxPixelSize: Int) -> NSImage? {
        if let pdfURL = DocumentActions.existingPDFs(of: document).first,
           let pdf = PDFDocument(url: pdfURL), let page = pdf.page(at: 0) {
            let bounds = page.bounds(for: .mediaBox)
            let longSide = max(bounds.width, bounds.height)
            guard longSide > 0 else { return nil }
            let scale = CGFloat(maxPixelSize) / longSide
            let size = NSSize(width: max(1, bounds.width * scale), height: max(1, bounds.height * scale))
            return page.thumbnail(of: size, for: .mediaBox)
        }
        if let imageURL = DocumentActions.existingJPGs(of: document).first {
            return ImageProcessing.thumbnail(at: imageURL, maxPixelSize: maxPixelSize, quarterTurns: 0)
        }
        return nil
    }
}

/// Panneau de détail d'un document : aperçu, métadonnées modifiables et actions.
@MainActor
struct DocumentDetailView: View {
    let documentID: UUID
    /// Ouvre la visionneuse intégrée.
    let onOpen: (LibraryDocument) -> Void
    /// Ouvre la feuille de séparation.
    let onSplit: (LibraryDocument) -> Void

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var library: LibraryStore

    @State private var titleDraft = ""
    @State private var keywordsDraft = ""
    @State private var notesDraft = ""
    @State private var draftsLoaded = false

    private var document: LibraryDocument? { library.document(withID: documentID) }

    var body: some View {
        Group {
            if let document {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        previewSection(document)
                        titleSection(document)
                        classificationSection(document)
                        notesSection(document)
                        actionsSection(document)
                        informationSection(document)
                    }
                    .padding(16)
                }
            } else {
                EmptyStateView(systemImage: "doc.questionmark", title: "Document introuvable",
                               message: "Ce document ne figure plus dans la bibliothèque.")
            }
        }
        .onAppear { loadDrafts() }
    }

    private func loadDrafts() {
        guard !draftsLoaded, let document else { return }
        draftsLoaded = true
        titleDraft = document.title
        keywordsDraft = document.keywords.joined(separator: ", ")
        notesDraft = document.notes
    }

    // MARK: - Aperçu

    private func previewSection(_ document: LibraryDocument) -> some View {
        VStack(spacing: 10) {
            DocumentThumbnailView(document: document)
                .frame(maxWidth: .infinity, maxHeight: 300)
                .onTapGesture(count: 2) { onOpen(document) }
                .help("Double-cliquez pour ouvrir le document")
            Button {
                onOpen(document)
            } label: {
                Label("Ouvrir et rechercher dans le document", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .disabled(DocumentActions.previewFile(of: document) == nil)
        }
    }

    // MARK: - Titre

    private func titleSection(_ document: LibraryDocument) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Titre")
                .font(.subheadline.weight(.medium))
            HStack(spacing: 8) {
                TextField("Titre du document", text: $titleDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitTitle(document) }
                Button("Renommer") { commitTitle(document) }
                    .disabled(!canRename(document))
            }
            Text("Renommer le document renomme aussi le PDF et les JPG sur le disque, en conservant la numérotation des pages.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func canRename(_ document: LibraryDocument) -> Bool {
        let clean = FileNaming.sanitize(titleDraft)
        return !clean.isEmpty && clean != document.title
    }

    private func commitTitle(_ document: LibraryDocument) {
        guard canRename(document) else {
            titleDraft = document.title
            return
        }
        do {
            try library.rename(document.id, to: titleDraft)
            titleDraft = library.document(withID: document.id)?.title ?? titleDraft
        } catch {
            Dialogs.error("Renommage impossible", error.localizedDescription)
            titleDraft = document.title
        }
    }

    // MARK: - Classement

    private func classificationSection(_ document: LibraryDocument) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            categoryRow(document)
            keywordsRow(document)
            folderRow(document)
        }
        .card(padding: 12)
    }

    private func categoryChoices(_ document: LibraryDocument) -> [String] {
        var choices = library.categories
        if !document.category.isEmpty, !choices.contains(document.category) {
            choices.append(document.category)
        }
        return choices
    }

    private func categoryBinding(_ document: LibraryDocument) -> Binding<String> {
        Binding<String>(
            get: { library.document(withID: document.id)?.category ?? "" },
            set: { library.setCategory($0, for: [document.id]) }
        )
    }

    private func categoryRow(_ document: LibraryDocument) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Catégorie", systemImage: "tag")
                .font(.subheadline.weight(.medium))
            HStack(spacing: 8) {
                Picker("Catégorie", selection: categoryBinding(document)) {
                    Text("Aucune").tag("")
                    ForEach(categoryChoices(document), id: \.self) { category in
                        Text(category).tag(category)
                    }
                }
                .labelsHidden()
                Button("Nouvelle catégorie…") {
                    DocumentActions.promptNewCategory(for: [document.id], library: library)
                }
            }
        }
    }

    private func keywordsRow(_ document: LibraryDocument) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Mots-clés", systemImage: "number")
                .font(.subheadline.weight(.medium))
            HStack(spacing: 8) {
                TextField("facture, edf, 2026…", text: $keywordsDraft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { commitKeywords(document) }
                Button("Appliquer") { commitKeywords(document) }
                    .disabled(LibraryStore.parseKeywords(keywordsDraft) == document.keywords)
            }
            Text("Séparez les mots-clés par des virgules.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func commitKeywords(_ document: LibraryDocument) {
        let keywords = LibraryStore.parseKeywords(keywordsDraft)
        library.setKeywords(keywords, for: document.id)
        keywordsDraft = keywords.joined(separator: ", ")
    }

    private func folderRow(_ document: LibraryDocument) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Dossier de classement", systemImage: "folder")
                .font(.subheadline.weight(.medium))
            Menu {
                FolderMenuItems(library: library, currentFolderID: document.folderID) { folderID in
                    library.move([document.id], toFolder: folderID)
                }
            } label: {
                Text(folderLabel(document))
            }
        }
    }

    private func folderLabel(_ document: LibraryDocument) -> String {
        let path = library.path(of: document.folderID)
        return path.isEmpty ? "Aucun dossier" : path
    }

    // MARK: - Notes

    private func notesSection(_ document: LibraryDocument) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("Notes", systemImage: "note.text")
                .font(.subheadline.weight(.medium))
            TextEditor(text: $notesDraft)
                .font(.body)
                .frame(minHeight: 64, maxHeight: 120)
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.separator, lineWidth: 1))
                .onChange(of: notesDraft) { newValue in
                    guard var current = library.document(withID: document.id), current.notes != newValue else { return }
                    current.notes = newValue
                    library.update(current)
                }
        }
    }

    // MARK: - Actions

    private func actionsSection(_ document: LibraryDocument) -> some View {
        let hasFiles = !DocumentActions.existingFiles(of: document).isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            Text("Actions")
                .font(.subheadline.weight(.medium))
            HStack(spacing: 8) {
                actionButton("Ouvrir avec Aperçu", systemImage: "eye") {
                    DocumentActions.openInPreview(document)
                }
                .disabled(!hasFiles)
                actionButton("Afficher dans le Finder", systemImage: "folder.badge.gearshape") {
                    DocumentActions.revealInFinder([document])
                }
                .disabled(!hasFiles)
            }
            HStack(spacing: 8) {
                actionButton("Exporter…", systemImage: "square.and.arrow.up.on.square") {
                    DocumentActions.export([document])
                }
                .disabled(!hasFiles)
                emailMenu(document)
                    .disabled(!hasFiles)
            }
            HStack(spacing: 8) {
                actionButton(document.isArchived ? "Désarchiver" : "Archiver",
                             systemImage: document.isArchived ? "tray.and.arrow.up" : "archivebox") {
                    library.setArchived(!document.isArchived, for: [document.id])
                }
                actionButton("Séparer le PDF…", systemImage: "scissors") {
                    onSplit(document)
                }
                .disabled(!DocumentActions.canSplit(document))
            }
            Button(role: .destructive) {
                DocumentActions.delete([document.id], library: library)
            } label: {
                Label("Supprimer…", systemImage: "trash")
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private func actionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity)
        }
    }

    private func emailMenu(_ document: LibraryDocument) -> some View {
        Menu {
            Button("Envoyer le PDF") {
                DocumentActions.shareByEmail([document], includeImages: false)
            }
            .disabled(DocumentActions.existingPDFs(of: document).isEmpty)
            Button("Envoyer le PDF et les images JPG") {
                DocumentActions.shareByEmail([document], includeImages: true)
            }
            .disabled(DocumentActions.existingJPGs(of: document).isEmpty)
        } label: {
            Label("Partager par e-mail", systemImage: "envelope")
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Informations

    private func informationSection(_ document: LibraryDocument) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Informations")
                .font(.subheadline.weight(.medium))
            infoRow("Date", document.createdAt.shortFrench)
            infoRow("Pages", String(document.pageCount))
            infoRow("Taille", document.totalFileSize.fileSizeDescription)
            scanInfoRows(document)
            infoRow("Texte reconnu (OCR)", document.ocrText.isEmpty ? "Non" : "Oui, document consultable")
            Divider()
            Text("Fichiers")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(document.allFileURLs, id: \.path) { url in
                fileRow(url)
            }
        }
        .card(padding: 12)
    }

    /// Lignes présentes uniquement pour les documents issus d'une numérisation.
    @ViewBuilder
    private func scanInfoRows(_ document: LibraryDocument) -> some View {
        if !document.scannerName.isEmpty {
            infoRow("Scanner", document.scannerName)
        }
        if document.dpi > 0 {
            infoRow("Résolution", "\(document.dpi) ppp")
        }
        if !document.colorMode.isEmpty {
            infoRow("Mode", document.colorMode)
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.callout)
    }

    private func fileRow(_ url: URL) -> some View {
        let exists = FileManager.default.fileExists(atPath: url.path)
        return HStack(spacing: 6) {
            Image(systemName: exists ? "doc" : "exclamationmark.triangle")
                .foregroundStyle(exists ? Color.secondary : Color.orange)
            Text(url.lastPathComponent)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(url.path)
            Spacer(minLength: 4)
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } label: {
                Image(systemName: "magnifyingglass.circle")
            }
            .buttonStyle(.plain)
            .disabled(!exists)
            .help("Afficher dans le Finder")
        }
    }
}

/// Éléments de menu listant l'arborescence des dossiers, pour classer un ou plusieurs documents.
@MainActor
struct FolderMenuItems: View {
    /// Passée explicitement : le contenu d'un menu ne reçoit pas toujours les objets d'environnement.
    let library: LibraryStore
    /// Dossier actuel (coché dans le menu) ; nil = aucun dossier.
    var currentFolderID: UUID?
    /// true pour ne cocher aucune ligne (sélection multiple).
    var hideCheckmark = false
    let onSelect: (UUID?) -> Void

    var body: some View {
        Button {
            onSelect(nil)
        } label: {
            if !hideCheckmark && currentFolderID == nil {
                Label("Aucun dossier", systemImage: "checkmark")
            } else {
                Text("Aucun dossier")
            }
        }
        let nodes = DocumentActions.folderTree(in: library)
        if !nodes.isEmpty {
            Divider()
            ForEach(nodes) { node in
                Button {
                    onSelect(node.id)
                } label: {
                    if !hideCheckmark && currentFolderID == node.id {
                        Label(node.indentedName, systemImage: "checkmark")
                    } else {
                        Text(node.indentedName)
                    }
                }
            }
        }
    }
}
