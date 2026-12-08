import SwiftUI
import AppKit

/// Tableau de bord : numérisation, recherche, accès aux rubriques, état du scanner et activité récente.
@MainActor
struct DashboardView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var scanner: ScannerManager

    @State private var viewerDocument: LibraryDocument?
    /// Saisie de la barre de recherche du tableau de bord, validée par Entrée ou par « Rechercher ».
    @State private var draft = ""

    init() {}

    /// Recherche active de la fenêtre (champ de la barre d'outils).
    private var trimmedQuery: String {
        appState.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                header
                searchBar
                if !trimmedQuery.isEmpty {
                    searchResultsCard
                }
                tilesRow
                HStack(alignment: .top, spacing: Theme.spacing) {
                    scannerCard
                    settingsCard
                }
                recentDocumentsCard
                recentScansCard
            }
            .padding(24)
            .frame(maxWidth: 1080, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .sheet(item: $viewerDocument) { document in
            DocumentViewerView(document: document, initialQuery: trimmedQuery)
        }
        .onAppear { draft = appState.searchText }
        .onChange(of: appState.searchText) { newValue in
            if newValue != draft { draft = newValue }
        }
    }

    // MARK: - En-tête

    private var header: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: "scanner")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("Tableau de bord")
                    .font(.largeTitle.weight(.semibold))
                Text(headerSubtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            if appState.session != nil {
                Button {
                    appState.windows.showEditor()
                } label: {
                    Label("Reprendre l'édition en cours", systemImage: "square.and.pencil")
                }
                .controlSize(.large)
            }
            Button {
                appState.windows.showSettings()
            } label: {
                Label("Réglages du scanner", systemImage: "slider.horizontal.3")
            }
            .controlSize(.large)
            Button {
                appState.startScan()
            } label: {
                Label("Numériser", systemImage: "doc.viewfinder")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(appState.isBusy)
            .help("Numérise un nouveau document avec les réglages actuels")
        }
    }

    private var headerSubtitle: String {
        if scanner.isScanning {
            return scanner.statusMessage.isEmpty ? "Numérisation en cours…" : scanner.statusMessage
        }
        if let device = appState.selectedDevice {
            return "Scanner prêt : \(device.name)"
        }
        return "Aucun scanner utilisable pour l'instant — voir l'état du scanner ci-dessous."
    }

    // MARK: - Recherche

    private var trimmedDraft: String {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Rechercher un mot ou une expression dans vos documents (titre, mots-clés, texte reconnu)…",
                      text: $draft)
                .textFieldStyle(.plain)
                .font(.title3)
                .onSubmit { runSearch() }
            if !draft.isEmpty {
                Button {
                    clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Effacer la recherche")
            }
            Button("Rechercher") {
                runSearch()
            }
            .disabled(trimmedDraft.isEmpty)
        }
        .card(padding: 12)
    }

    /// Lance la recherche : les résultats s'affichent dans « Mes documents ».
    private func runSearch() {
        let query = trimmedDraft
        guard !query.isEmpty else { return }
        appState.searchText = query
        appState.sidebarSelection = .documents
    }

    private func clearSearch() {
        draft = ""
        if !appState.searchText.isEmpty { appState.searchText = "" }
    }

    /// Résultats dans toute la bibliothèque, archives comprises.
    private var searchResults: [LibraryDocument] {
        LibrarySort.dateDescending.sorted(library.search(appState.searchText))
    }

    private var searchResultsCard: some View {
        let results = searchResults
        let shown = Array(results.prefix(8))
        let archivedCount = results.filter { $0.isArchived }.count
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Résultats de la recherche", systemImage: "doc.text.magnifyingglass",
                          subtitle: resultsSubtitle(results.count, archived: archivedCount))
            if results.isEmpty {
                Text("La recherche porte sur les titres, catégories, mots-clés, notes et sur le texte reconnu par l'OCR, archives comprises.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(shown) { document in
                    DashboardDocumentRow(document: document,
                                         detail: library.snippet(for: appState.searchText, in: document),
                                         onOpen: { viewerDocument = document },
                                         onReveal: { appState.reveal(documentID: document.id) })
                    Divider()
                }
            }
            searchResultsButtons(total: results.count, archived: archivedCount)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func searchResultsButtons(total: Int, archived: Int) -> some View {
        HStack(spacing: 8) {
            if total > archived {
                Button("Voir les résultats dans Mes documents") {
                    appState.sidebarSelection = .documents
                }
            }
            if archived > 0 {
                Button("Voir les résultats dans Mes archives") {
                    appState.sidebarSelection = .archives
                }
            }
            Spacer(minLength: 8)
            Button("Effacer la recherche") {
                clearSearch()
            }
        }
    }

    private func resultsSubtitle(_ count: Int, archived: Int) -> String {
        var text: String
        switch count {
        case 0: text = "Aucun résultat pour « \(trimmedQuery) »"
        case 1: text = "1 document pour « \(trimmedQuery) »"
        default: text = "\(count) documents pour « \(trimmedQuery) »"
        }
        if archived == 1 {
            text += ", dont 1 archivé"
        } else if archived > 1 {
            text += ", dont \(archived) archivés"
        }
        if count > 8 {
            text += " — les 8 plus récents sont affichés"
        }
        return text
    }

    // MARK: - Rubriques

    private var tilesRow: some View {
        HStack(alignment: .top, spacing: Theme.spacing) {
            DashboardTile(title: "Mes documents", value: library.activeDocuments.count,
                          caption: "Documents numérisés et importés", systemImage: "doc.on.doc", tint: Color.blue) {
                appState.sidebarSelection = .documents
            }
            DashboardTile(title: "Mes archives", value: library.archivedDocuments.count,
                          caption: "Documents archivés", systemImage: "archivebox", tint: Color.brown) {
                appState.sidebarSelection = .archives
            }
            DashboardTile(title: "Mes dossiers", value: library.folders.count,
                          caption: "Dossiers et sous-dossiers de classement", systemImage: "folder", tint: Color.orange) {
                appState.sidebarSelection = .folders
            }
            DashboardTile(title: "Historique des numérisations", value: library.history.count,
                          caption: lastScanCaption, systemImage: "clock.arrow.circlepath", tint: Color.purple) {
                appState.sidebarSelection = .history
            }
        }
    }

    private var lastScanCaption: String {
        guard let last = library.history.first else { return "Aucune numérisation pour l'instant" }
        return "Dernière : \(last.date.shortFrench)"
    }

    // MARK: - État du scanner

    private var scannerCard: some View {
        let environment = scanner.environment
        return VStack(alignment: .leading, spacing: 9) {
            SectionHeader(title: "État du scanner", systemImage: "scanner",
                          subtitle: appState.selectedDevice?.name ?? "Aucun scanner sélectionné")
            DashboardStatusRow(isOK: environment.canonScannerConnected,
                               text: usbStatusText(environment))
            DashboardStatusRow(isOK: environment.canonDriverInstalled,
                               text: environment.canonDriverInstalled
                                   ? "Pilote TWAIN Canon installé"
                                   : "Pilote TWAIN Canon non installé (« TWAIN Driver for Mac » du DR-C225 II)")
            if environment.isAppleSilicon {
                DashboardStatusRow(isOK: environment.rosettaAvailable,
                                   text: environment.rosettaAvailable
                                       ? "Rosetta 2 disponible (requis par le pilote Canon)"
                                       : "Rosetta 2 non installé (requis par le pilote Canon)")
            }
            DashboardStatusRow(isOK: environment.bridgePresent,
                               text: environment.bridgePresent
                                   ? "Module de liaison TWAIN présent"
                                   : "Module de liaison TWAIN absent de l'application")
            DashboardStatusRow(isOK: !scanner.devices.isEmpty, text: devicesStatusText)
            scannerCardButtons
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private func usbStatusText(_ environment: ScannerEnvironment) -> String {
        if environment.canonScannerConnected {
            if let name = environment.connectedScannerName, !name.isEmpty {
                return "Scanner branché en USB : \(name)"
            }
            return "Scanner Canon DR-C225 branché en USB"
        }
        return "Scanner Canon DR-C225 non détecté en USB (vérifiez le câble et l'alimentation)"
    }

    private var devicesStatusText: String {
        let count = scanner.devices.count
        switch count {
        case 0: return "Aucun scanner disponible pour la numérisation"
        case 1: return "1 scanner disponible : \(scanner.devices[0].name) (\(scanner.devices[0].kindLabel))"
        default: return "\(count) scanners disponibles"
        }
    }

    private var scannerCardButtons: some View {
        HStack(spacing: 8) {
            Button {
                Task { await scanner.refreshDevices() }
            } label: {
                Label("Actualiser", systemImage: "arrow.clockwise")
            }
            .disabled(scanner.isRefreshing || scanner.isScanning)
            if scanner.isRefreshing {
                ProgressView()
                    .controlSize(.small)
                Text("Recherche des scanners…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    // MARK: - Réglages actuels

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionHeader(title: "Réglages actuels", systemImage: "slider.horizontal.3",
                          subtitle: "Utilisés pour la prochaine numérisation")
            DashboardInfoRow(label: "Entrée", value: inputSummary)
            DashboardInfoRow(label: "PDF", value: pdfSummary)
            DashboardInfoRow(label: "JPG", value: jpgSummary)
            DashboardInfoRow(label: "Édition après numérisation",
                             value: settings.editAfterScan ? "Activée" : "Désactivée")
            HStack(spacing: 8) {
                Button {
                    appState.windows.showSettings()
                } label: {
                    Label("Modifier les réglages…", systemImage: "gearshape")
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var inputSummary: String {
        let input = settings.input
        let sides = input.duplex ? "Recto verso" : "Recto seul"
        return "\(sides) · \(input.dpi) ppp · \(input.colorMode.label) · \(input.paperSize.label)"
    }

    private var pdfSummary: String {
        let pdf = settings.pdf
        guard pdf.enabled else { return "Désactivé" }
        let ocr = pdf.ocrEnabled ? "OCR activé" : "sans OCR"
        return "\(ocr) · \(abbreviatedPath(pdf.folderPath))"
    }

    private var jpgSummary: String {
        let jpg = settings.jpg
        guard jpg.enabled else { return "Désactivé" }
        return "Qualité \(Int(jpg.quality)) % · \(abbreviatedPath(jpg.folderPath))"
    }

    private func abbreviatedPath(_ path: String) -> String {
        (path as NSString).abbreviatingWithTildeInPath
    }

    // MARK: - Activité récente

    private var recentDocuments: [LibraryDocument] {
        Array(LibrarySort.dateDescending.sorted(library.activeDocuments).prefix(6))
    }

    private var recentDocumentsCard: some View {
        let documents = recentDocuments
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader(title: "Documents récents", systemImage: "doc.on.doc")
                Button("Tout afficher") {
                    appState.sidebarSelection = .documents
                }
            }
            if documents.isEmpty {
                Text("Aucun document pour l'instant. Cliquez sur « Numériser » pour créer votre premier document.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(documents) { document in
                    DashboardDocumentRow(document: document,
                                         detail: nil,
                                         onOpen: { viewerDocument = document },
                                         onReveal: { appState.reveal(documentID: document.id) })
                    Divider()
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    private var recentScansCard: some View {
        let entries = Array(library.history.prefix(5))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionHeader(title: "Dernières numérisations", systemImage: "clock.arrow.circlepath")
                Button("Historique complet") {
                    appState.sidebarSelection = .history
                }
            }
            if entries.isEmpty {
                Text("Aucune numérisation n'a encore été effectuée.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(entries) { entry in
                    DashboardHistoryRow(entry: entry)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

/// Tuile cliquable donnant accès à une rubrique.
@MainActor
struct DashboardTile: View {
    let title: String
    let value: Int
    let caption: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: systemImage)
                        .font(.title2)
                        .foregroundStyle(tint)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                Text(String(value))
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                Text(title)
                    .font(.headline)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 128, alignment: .topLeading)
            .card()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Ouvrir « \(title) »")
    }
}

/// Ligne d'état (pastille verte ou orange suivie d'un libellé).
struct DashboardStatusRow: View {
    let isOK: Bool
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDot(isOK: isOK)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

/// Ligne « libellé : valeur » du résumé des réglages.
struct DashboardInfoRow: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.callout)
                .lineLimit(2)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Ligne de document du tableau de bord : ouverture dans la visionneuse ou affichage dans la bibliothèque.
@MainActor
struct DashboardDocumentRow: View {
    let document: LibraryDocument
    /// Extrait du texte reconnu (résultats de recherche), ou nil.
    let detail: String?
    let onOpen: () -> Void
    let onReveal: () -> Void

    private var infoLine: String {
        var parts: [String] = [document.createdAt.shortFrench]
        parts.append(document.pageCount == 1 ? "1 page" : "\(document.pageCount) pages")
        if !document.category.isEmpty { parts.append(document.category) }
        if document.isArchived { parts.append("Archivé") }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: document.pdfPaths.isEmpty ? "photo" : "doc.richtext")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(document.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(infoLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .italic()
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Button("Ouvrir", action: onOpen)
                .disabled(!document.hasFilesOnDisk)
                .help("Ouvre le document dans la visionneuse, avec recherche dans le texte")
            Button {
                onReveal()
            } label: {
                Image(systemName: "arrow.right.circle")
            }
            .help("Afficher dans la bibliothèque")
        }
    }
}

/// Ligne résumant une numérisation de l'historique.
struct DashboardHistoryRow: View {
    let entry: ScanHistoryEntry

    private var iconName: String {
        switch entry.outcome {
        case .saved: return "checkmark.circle.fill"
        case .cancelled: return "xmark.circle"
        case .failed: return "exclamationmark.triangle.fill"
        }
    }

    private var iconColor: Color {
        switch entry.outcome {
        case .saved: return Color.green
        case .cancelled: return Color.secondary
        case .failed: return Color.orange
        }
    }

    private var summary: String {
        var parts: [String] = [entry.outcome.label]
        if !entry.documentTitle.isEmpty { parts.append(entry.documentTitle) }
        if entry.pageCount > 0 {
            parts.append(entry.pageCount == 1 ? "1 page" : "\(entry.pageCount) pages")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
            Text(summary)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(entry.date.shortFrench)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
