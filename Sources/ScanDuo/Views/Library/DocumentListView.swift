import SwiftUI
import AppKit

/// Périmètre d'une liste de documents.
enum DocumentScope: Hashable {
    /// « Mes documents » : tous les documents non archivés.
    case active
    /// « Mes archives ».
    case archived
    /// Contenu d'un dossier de classement, sous-dossiers compris.
    case folder(UUID)
}

/// Groupe de documents affiché sous un même intertitre.
struct DocumentSection: Identifiable {
    let id: String
    let title: String
    let documents: [LibraryDocument]
}

/// Liste des documents d'une rubrique, avec recherche, tri, regroupement, panneau de détail et actions.
@MainActor
struct DocumentListView: View {
    let scope: DocumentScope

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var settings: SettingsStore

    @State private var selection: Set<UUID> = []
    @State private var viewerDocument: LibraryDocument?
    @State private var splitDocument: LibraryDocument?
    @State private var scrollTarget: UUID?

    init(scope: DocumentScope) {
        self.scope = scope
    }

    // MARK: - Données

    private var scopeFolderID: UUID? {
        if case .folder(let id) = scope { return id }
        return nil
    }

    private var folderIsMissing: Bool {
        guard let id = scopeFolderID else { return false }
        return library.folder(withID: id) == nil
    }

    private var scopedDocuments: [LibraryDocument] {
        switch scope {
        case .active: return library.activeDocuments
        case .archived: return library.archivedDocuments
        case .folder(let id): return library.documentsInFolder(id, includingSubfolders: true)
        }
    }

    private var sort: LibrarySort {
        LibrarySort(rawValue: settings.librarySort) ?? LibrarySort.dateDescending
    }

    private var grouping: LibraryGrouping {
        LibraryGrouping(rawValue: settings.libraryGrouping) ?? LibraryGrouping.none
    }

    private var trimmedQuery: String {
        appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleDocuments: [LibraryDocument] {
        sort.sorted(library.search(appState.searchText, in: scopedDocuments))
    }

    private var selectedDocuments: [LibraryDocument] {
        visibleDocuments.filter { selection.contains($0.id) }
    }

    private func orderedDocuments(_ ids: Set<UUID>) -> [LibraryDocument] {
        visibleDocuments.filter { ids.contains($0.id) }
    }

    private func sections(for documents: [LibraryDocument]) -> [DocumentSection] {
        var order: [String] = []
        var titles: [String: String] = [:]
        var groups: [String: [LibraryDocument]] = [:]
        let calendar = Calendar(identifier: .gregorian)

        for document in documents {
            let key: String
            let title: String
            switch grouping {
            case .none:
                key = "tous"
                title = "Documents"
            case .month:
                let parts = calendar.dateComponents([.year, .month], from: document.createdAt)
                key = "\(parts.year ?? 0)-\(parts.month ?? 0)"
                let label = document.createdAt.monthYearFrench
                title = label.prefix(1).uppercased() + String(label.dropFirst())
            case .category:
                key = document.category.isEmpty ? "~sans" : document.category
                title = document.category.isEmpty ? "Sans catégorie" : document.category
            }
            if groups[key] == nil {
                order.append(key)
                titles[key] = title
            }
            groups[key, default: []].append(document)
        }
        return order.map { DocumentSection(id: $0, title: titles[$0] ?? $0, documents: groups[$0] ?? []) }
    }

    private func snippet(for document: LibraryDocument) -> String? {
        guard !trimmedQuery.isEmpty else { return nil }
        return library.snippet(for: appState.searchText, in: document)
    }

    /// Nombre de résultats de la recherche situés hors de la rubrique affichée.
    private var matchesElsewhere: Int {
        guard !trimmedQuery.isEmpty else { return 0 }
        switch scope {
        case .active:
            return library.search(appState.searchText, in: library.archivedDocuments).count
        case .archived:
            return library.search(appState.searchText, in: library.activeDocuments).count
        case .folder:
            let inActive = library.search(appState.searchText, in: library.activeDocuments).count
            return max(0, inActive - visibleDocuments.count)
        }
    }

    /// Rubrique où se trouvent les autres résultats.
    private var elsewhereTarget: SidebarItem {
        scope == .active ? SidebarItem.archives : SidebarItem.documents
    }

    private var elsewhereTitle: String {
        let place = scope == .active ? "Mes archives" : "Mes documents"
        let count = matchesElsewhere
        return count == 1 ? "Afficher le résultat trouvé dans \(place)" : "Afficher les \(count) résultats trouvés dans \(place)"
    }

    private var scopeTitle: String {
        switch scope {
        case .active: return "Mes documents"
        case .archived: return "Mes archives"
        case .folder(let id): return library.folder(withID: id)?.name ?? "Dossier"
        }
    }

    private var scopeIcon: String {
        switch scope {
        case .active: return "doc.on.doc"
        case .archived: return "archivebox"
        case .folder: return "folder"
        }
    }

    // MARK: - Corps

    var body: some View {
        Group {
            if folderIsMissing {
                EmptyStateView(systemImage: "folder.badge.questionmark", title: "Dossier introuvable",
                               message: "Ce dossier a été supprimé. Choisissez une autre rubrique dans la barre latérale.")
            } else {
                HStack(spacing: 0) {
                    listPane
                        .frame(minWidth: 360, maxWidth: .infinity, maxHeight: .infinity)
                    Divider()
                    detailPane
                        .frame(width: 370)
                        .frame(maxHeight: .infinity)
                        .background(Theme.windowBackground)
                }
            }
        }
        .sheet(item: $viewerDocument) { document in
            DocumentViewerView(document: document, initialQuery: trimmedQuery)
        }
        .sheet(item: $splitDocument) { document in
            SplitDocumentSheet(document: document, library: library) { created in
                if let first = created.first {
                    selection = [first.id]
                    scrollTarget = first.id
                }
            }
        }
        .onAppear { applyHighlight() }
        .onChange(of: appState.lastSavedDocumentID) { _ in applyHighlight() }
        .onChange(of: library.documents.count) { _ in pruneSelection() }
    }

    private func applyHighlight() {
        guard let id = appState.lastSavedDocumentID,
              visibleDocuments.contains(where: { $0.id == id }) else { return }
        selection = [id]
        scrollTarget = id
    }

    private func pruneSelection() {
        let known = Set(scopedDocuments.map { $0.id })
        let pruned = selection.intersection(known)
        if pruned != selection { selection = pruned }
    }

    // MARK: - Volet liste

    private var listPane: some View {
        VStack(spacing: 0) {
            headerBar
            if let folderID = scopeFolderID {
                FolderNavigationBar(folderID: folderID)
            }
            Divider()
            if visibleDocuments.isEmpty {
                emptyState
            } else {
                documentList
            }
        }
    }

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: scopeIcon)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(scopeTitle)
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                Text(countLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            displayMenu
            if scope != .archived {
                Button {
                    importPDFs()
                } label: {
                    Label("Importer des PDF…", systemImage: "square.and.arrow.down")
                }
                .help("Ajoute des PDF existants à la bibliothèque, sans les déplacer")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var countLabel: String {
        let count = visibleDocuments.count
        let base = count == 0 ? "Aucun document" : (count == 1 ? "1 document" : "\(count) documents")
        return trimmedQuery.isEmpty ? base : "\(base) pour « \(trimmedQuery) »"
    }

    private var displayMenu: some View {
        Menu {
            Picker("Trier par", selection: $settings.librarySort) {
                ForEach(LibrarySort.allCases) { option in
                    Text(option.label).tag(option.rawValue)
                }
            }
            .pickerStyle(.inline)
            Picker("Regrouper", selection: $settings.libraryGrouping) {
                ForEach(LibraryGrouping.allCases) { option in
                    Text(option.label).tag(option.rawValue)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label("Tri et regroupement", systemImage: "arrow.up.arrow.down")
        }
        .fixedSize()
        .help("Classement par date, titre ou catégorie")
    }

    @ViewBuilder
    private var emptyState: some View {
        if !trimmedQuery.isEmpty {
            VStack(spacing: 4) {
                EmptyStateView(systemImage: "magnifyingglass", title: "Aucun résultat dans cette rubrique",
                               message: "Aucun document de « \(scopeTitle) » ne contient « \(trimmedQuery) » dans son titre, ses mots-clés, sa catégorie, ses notes ou son texte reconnu.")
                    .frame(maxHeight: 260)
                if matchesElsewhere > 0 {
                    Button(elsewhereTitle) {
                        appState.sidebarSelection = elsewhereTarget
                    }
                }
                Spacer()
            }
        } else {
            switch scope {
            case .active:
                VStack(spacing: 4) {
                    EmptyStateView(systemImage: "doc.viewfinder", title: "Aucun document",
                                   message: "Numérisez un premier document ou importez des PDF existants.")
                        .frame(maxHeight: 260)
                    HStack(spacing: 12) {
                        Button {
                            appState.startScan()
                        } label: {
                            Label("Numériser", systemImage: "scanner")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(appState.isBusy)
                        Button("Importer des PDF…") { importPDFs() }
                    }
                    Spacer()
                }
            case .archived:
                EmptyStateView(systemImage: "archivebox", title: "Aucune archive",
                               message: "Les documents que vous archivez depuis « Mes documents » apparaissent ici.")
            case .folder:
                EmptyStateView(systemImage: "folder", title: "Dossier vide",
                               message: "Classez des documents dans ce dossier avec l'action « Déplacer vers le dossier », ou importez des PDF.")
            }
        }
    }

    private var documentList: some View {
        ScrollViewReader { proxy in
            List(selection: $selection) {
                if grouping == LibraryGrouping.none {
                    ForEach(visibleDocuments) { document in
                        row(document)
                    }
                } else {
                    ForEach(sections(for: visibleDocuments)) { section in
                        Section(header: Text(section.title)) {
                            ForEach(section.documents) { document in
                                row(document)
                            }
                        }
                    }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .contextMenu(forSelectionType: UUID.self) { ids in
                contextMenuItems(for: ids)
            } primaryAction: { ids in
                if let id = ids.first, let document = library.document(withID: id) {
                    viewerDocument = document
                }
            }
            .onChange(of: scrollTarget) { target in
                guard let target else { return }
                withAnimation { proxy.scrollTo(target, anchor: .center) }
                scrollTarget = nil
            }
        }
    }

    private func row(_ document: LibraryDocument) -> some View {
        DocumentRowView(document: document,
                        folderPath: scopeFolderID == document.folderID ? "" : library.path(of: document.folderID),
                        snippet: snippet(for: document),
                        isNew: document.id == appState.lastSavedDocumentID)
            .tag(document.id)
    }

    // MARK: - Volet détail

    @ViewBuilder
    private var detailPane: some View {
        let selected = selectedDocuments
        if selected.count == 1, let document = selected.first {
            DocumentDetailView(documentID: document.id,
                               onOpen: { viewerDocument = $0 },
                               onSplit: { splitDocument = $0 })
                .id(document.id)
        } else if selected.count > 1 {
            multiSelectionPanel(selected)
        } else {
            EmptyStateView(systemImage: "doc.text.magnifyingglass", title: "Aucun document sélectionné",
                           message: "Sélectionnez un document pour le consulter, le renommer, le classer ou le partager. Sélectionnez-en plusieurs pour les fusionner.")
        }
    }

    private func multiSelectionPanel(_ documents: [LibraryDocument]) -> some View {
        let ids = Set(documents.map { $0.id })
        let pages = documents.reduce(0) { $0 + $1.pageCount }
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "\(documents.count) documents sélectionnés",
                              systemImage: "doc.on.doc.fill",
                              subtitle: pages == 1 ? "1 page au total" : "\(pages) pages au total")
                mergeBlock(documents)
                Divider()
                batchFileActions(documents)
                batchClassificationActions(documents, ids: ids)
                Divider()
                Button(role: .destructive) {
                    deleteDocuments(ids)
                } label: {
                    Label("Supprimer…", systemImage: "trash")
                        .frame(maxWidth: .infinity)
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private func mergeBlock(_ documents: [LibraryDocument]) -> some View {
        Button {
            merge(documents)
        } label: {
            Label("Fusionner les PDF…", systemImage: "arrow.triangle.merge")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!DocumentActions.canMerge(documents))
        Text("Les PDF sont assemblés dans l'ordre de la liste. Les documents d'origine sont conservés.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func batchFileActions(_ documents: [LibraryDocument]) -> some View {
        batchButton("Afficher dans le Finder", systemImage: "folder.badge.gearshape") {
            DocumentActions.revealInFinder(documents)
        }
        batchButton("Exporter…", systemImage: "square.and.arrow.up.on.square") {
            DocumentActions.export(documents)
        }
        Menu {
            Button("Envoyer les PDF") {
                DocumentActions.shareByEmail(documents, includeImages: false)
            }
            Button("Envoyer les PDF et les images JPG") {
                DocumentActions.shareByEmail(documents, includeImages: true)
            }
        } label: {
            Label("Partager par e-mail", systemImage: "envelope")
        }
    }

    @ViewBuilder
    private func batchClassificationActions(_ documents: [LibraryDocument], ids: Set<UUID>) -> some View {
        let allArchived = documents.allSatisfy { $0.isArchived }
        batchButton(allArchived ? "Désarchiver" : "Archiver",
                    systemImage: allArchived ? "tray.and.arrow.up" : "archivebox") {
            library.setArchived(!allArchived, for: ids)
        }
        Menu {
            FolderMenuItems(library: library, currentFolderID: nil, hideCheckmark: true) { folderID in
                library.move(ids, toFolder: folderID)
            }
        } label: {
            Label("Déplacer vers le dossier", systemImage: "folder")
        }
        Menu {
            categoryMenuItems(for: ids)
        } label: {
            Label("Catégorie", systemImage: "tag")
        }
    }

    private func batchButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity)
        }
    }

    // MARK: - Menus

    @ViewBuilder
    private func categoryMenuItems(for ids: Set<UUID>) -> some View {
        Button("Aucune") {
            library.setCategory("", for: ids)
        }
        Divider()
        ForEach(library.categories, id: \.self) { category in
            Button(category) {
                library.setCategory(category, for: ids)
            }
        }
        Divider()
        Button("Nouvelle catégorie…") {
            DocumentActions.promptNewCategory(for: ids, library: library)
        }
    }

    @ViewBuilder
    private func contextMenuItems(for ids: Set<UUID>) -> some View {
        let documents = orderedDocuments(ids)
        if documents.isEmpty {
            if scope != .archived {
                Button("Importer des PDF…") { importPDFs() }
            }
        } else {
            openMenuItems(documents)
            Divider()
            shareMenuItems(documents)
            Divider()
            classificationMenuItems(documents, ids: ids)
            Divider()
            pdfMenuItems(documents)
            Divider()
            Button("Supprimer…", role: .destructive) { deleteDocuments(ids) }
        }
    }

    @ViewBuilder
    private func openMenuItems(_ documents: [LibraryDocument]) -> some View {
        if documents.count == 1, let document = documents.first {
            Button("Ouvrir") { viewerDocument = document }
            Button("Ouvrir avec Aperçu") { DocumentActions.openInPreview(document) }
        }
        Button("Afficher dans le Finder") { DocumentActions.revealInFinder(documents) }
    }

    @ViewBuilder
    private func shareMenuItems(_ documents: [LibraryDocument]) -> some View {
        Button("Exporter…") { DocumentActions.export(documents) }
        Menu("Partager par e-mail") {
            Button("Envoyer le PDF") {
                DocumentActions.shareByEmail(documents, includeImages: false)
            }
            Button("Envoyer le PDF et les images JPG") {
                DocumentActions.shareByEmail(documents, includeImages: true)
            }
        }
    }

    @ViewBuilder
    private func classificationMenuItems(_ documents: [LibraryDocument], ids: Set<UUID>) -> some View {
        archiveMenuItem(documents)
        Menu("Déplacer vers le dossier") {
            FolderMenuItems(library: library, currentFolderID: nil, hideCheckmark: true) { folderID in
                library.move(ids, toFolder: folderID)
            }
        }
        Menu("Catégorie") {
            categoryMenuItems(for: ids)
        }
    }

    @ViewBuilder
    private func pdfMenuItems(_ documents: [LibraryDocument]) -> some View {
        Button("Fusionner les PDF…") { merge(documents) }
            .disabled(!DocumentActions.canMerge(documents))
        if documents.count == 1, let document = documents.first {
            Button("Séparer le PDF…") { splitDocument = document }
                .disabled(!DocumentActions.canSplit(document))
        }
    }

    private func archiveMenuItem(_ documents: [LibraryDocument]) -> some View {
        let allArchived = documents.allSatisfy { $0.isArchived }
        let ids = Set(documents.map { $0.id })
        return Button(allArchived ? "Désarchiver" : "Archiver") {
            library.setArchived(!allArchived, for: ids)
        }
    }

    // MARK: - Actions

    private func importPDFs() {
        let imported = DocumentActions.importPDFs(into: scopeFolderID, library: library)
        guard let first = imported.first else { return }
        selection = Set(imported.map { $0.id })
        scrollTarget = first.id
    }

    private func merge(_ documents: [LibraryDocument]) {
        guard let merged = DocumentActions.merge(documents, library: library, settings: settings) else { return }
        selection = [merged.id]
        scrollTarget = merged.id
    }

    private func deleteDocuments(_ ids: Set<UUID>) {
        if DocumentActions.delete(ids, library: library) {
            selection.subtract(ids)
            if let last = appState.lastSavedDocumentID, ids.contains(last) {
                appState.lastSavedDocumentID = nil
            }
        }
    }
}

/// Ligne de la liste des documents.
@MainActor
struct DocumentRowView: View {
    let document: LibraryDocument
    /// Chemin du dossier de classement (vide s'il ne doit pas être rappelé).
    let folderPath: String
    /// Extrait du texte reconnu contenant le terme recherché.
    let snippet: String?
    /// true pour le document qui vient d'être enregistré.
    let isNew: Bool

    private var iconName: String {
        if !document.pdfPaths.isEmpty { return "doc.richtext" }
        if !document.jpgPaths.isEmpty { return "photo" }
        return "doc"
    }

    private var detailLine: String {
        var parts: [String] = [document.createdAt.shortFrench]
        parts.append(document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages")
        if !document.pdfPaths.isEmpty && !document.jpgPaths.isEmpty {
            parts.append("PDF + JPG")
        } else if !document.pdfPaths.isEmpty {
            parts.append("PDF")
        } else if !document.jpgPaths.isEmpty {
            parts.append("JPG")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: iconName)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
                .frame(width: 30)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                titleLine
                Text(detailLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                tagsLine
                if let snippet {
                    Text(snippet)
                        .font(.caption)
                        .italic()
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var titleLine: some View {
        HStack(spacing: 6) {
            Text(document.title)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            if isNew {
                Text("Nouveau")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(Color.accentColor.opacity(0.18)))
                    .foregroundStyle(Color.accentColor)
            }
            if document.isArchived {
                Image(systemName: "archivebox")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help("Document archivé")
            }
            if !document.hasFilesOnDisk {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Color.orange)
                    .help("Les fichiers de ce document sont introuvables sur le disque")
            }
        }
    }

    @ViewBuilder
    private var tagsLine: some View {
        let labels = tagLabels
        if !labels.isEmpty {
            Text(labels.joined(separator: "   "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private var tagLabels: [String] {
        var labels: [String] = []
        if !document.category.isEmpty { labels.append("◆ \(document.category)") }
        if !folderPath.isEmpty { labels.append("▸ \(folderPath)") }
        labels.append(contentsOf: document.keywords.prefix(6).map { "#\($0)" })
        return labels
    }
}

/// Barre de navigation d'un dossier : chemin, dossier parent, sous-dossiers et création de sous-dossier.
@MainActor
struct FolderNavigationBar: View {
    let folderID: UUID

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var library: LibraryStore

    var body: some View {
        let children = library.children(of: folderID)
        HStack(spacing: 8) {
            Button {
                if let parent = library.folder(withID: folderID)?.parentID {
                    appState.sidebarSelection = .folder(parent)
                } else {
                    appState.sidebarSelection = .folders
                }
            } label: {
                Label("Dossier parent", systemImage: "chevron.left")
            }
            .help("Remonter d'un niveau")

            Text(library.path(of: folderID))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)

            if !children.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(children) { child in
                            Button {
                                appState.sidebarSelection = .folder(child.id)
                            } label: {
                                Label("\(child.name) (\(library.documentCount(inFolder: child.id)))", systemImage: "folder")
                            }
                        }
                    }
                }
            }
            Spacer(minLength: 4)
            Button {
                if let name = Dialogs.prompt("Nouveau sous-dossier", "Nom du sous-dossier :", confirmTitle: "Créer") {
                    library.createFolder(name: name, parentID: folderID)
                }
            } label: {
                Label("Nouveau sous-dossier…", systemImage: "folder.badge.plus")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
    }
}
