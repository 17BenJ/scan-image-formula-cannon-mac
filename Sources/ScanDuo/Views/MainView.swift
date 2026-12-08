import SwiftUI
import AppKit

/// Fenêtre principale : barre latérale, tableau de bord et bibliothèque de documents.
@MainActor
struct MainView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var library: LibraryStore
    @EnvironmentObject var scanner: ScannerManager
    @EnvironmentObject var settings: SettingsStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 210, ideal: 240, max: 320)
        } detail: {
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.windowBackground)
        }
        .searchable(text: $appState.searchText, placement: .toolbar, prompt: "Rechercher dans les documents")
        .toolbar { toolbarContent }
        .overlay { ScanProgressOverlay() }
        .background(WindowAccessor { window in
            appState.windows.mainWindow = window
        })
        .onAppear {
            appState.windows.openMainWindow = { openWindow(id: "main") }
        }
        .onChange(of: appState.searchText) { text in
            // La recherche porte sur la rubrique affichée ; depuis une rubrique sans liste, elle ouvre « Mes documents ».
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            switch appState.sidebarSelection {
            case .documents, .archives, .folder:
                break
            default:
                appState.sidebarSelection = .documents
            }
        }
    }

    // MARK: - Barre latérale

    /// Liste des rubriques, puis pied fixe (nouveau dossier, état du scanner).
    /// Le pied est placé sous la liste dans une pile verticale : attaché à la liste par `safeAreaInset`,
    /// il imposait à la fenêtre une hauteur minimale supérieure à celle des écrans de portable.
    private var sidebar: some View {
        VStack(spacing: 0) {
            sidebarList
            Divider()
            sidebarFooter
        }
    }

    private var sidebarList: some View {
        List(selection: $appState.sidebarSelection) {
            Section("Bibliothèque") {
                Label("Tableau de bord", systemImage: "square.grid.2x2")
                    .tag(SidebarItem.dashboard)
                Label("Mes documents", systemImage: "doc.on.doc")
                    .badge(library.activeDocuments.count)
                    .tag(SidebarItem.documents)
                Label("Mes archives", systemImage: "archivebox")
                    .badge(library.archivedDocuments.count)
                    .tag(SidebarItem.archives)
                Label("Historique des numérisations", systemImage: "clock.arrow.circlepath")
                    .tag(SidebarItem.history)
            }

            Section("Mes dossiers") {
                Label("Tous les dossiers", systemImage: "folder.badge.gearshape")
                    .tag(SidebarItem.folders)
                ForEach(DocumentActions.folderTree(in: library)) { node in
                    Label(node.folder.name, systemImage: "folder")
                        .padding(.leading, CGFloat(node.depth) * 14)
                        .badge(library.documentCount(inFolder: node.folder.id))
                        .tag(SidebarItem.folder(node.folder.id))
                        .contextMenu { folderMenu(for: node.folder) }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var sidebarFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                createFolder(parentID: nil)
            } label: {
                Label("Nouveau dossier", systemImage: "folder.badge.plus")
            }
            .buttonStyle(.borderless)

            Divider()
            ScannerStatusLine()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func folderMenu(for folder: LibraryFolder) -> some View {
        Button("Nouveau sous-dossier…") {
            createFolder(parentID: folder.id)
        }
        Button("Renommer…") {
            if let name = Dialogs.prompt("Renommer le dossier", "Nouveau nom du dossier « \(folder.name) » :",
                                         defaultValue: folder.name, confirmTitle: "Renommer") {
                library.renameFolder(folder.id, to: name)
            }
        }
        Divider()
        Button("Supprimer le dossier…", role: .destructive) {
            let confirmed = Dialogs.confirm(
                "Supprimer le dossier « \(folder.name) » ?",
                "Ses sous-dossiers seront supprimés également. Les documents qu'ils contiennent ne sont pas supprimés : ils sont replacés dans le dossier parent ou, à défaut, restent dans « Mes documents » sans dossier.",
                confirmTitle: "Supprimer le dossier",
                destructive: true
            )
            guard confirmed else { return }
            if case .folder(let selected) = appState.sidebarSelection,
               selected == folder.id || library.descendantIDs(of: folder.id).contains(selected) {
                appState.sidebarSelection = .folders
            }
            library.deleteFolder(folder.id)
        }
    }

    private func createFolder(parentID: UUID?) {
        let parentName = library.folder(withID: parentID)?.name
        let message = parentName.map { "Nom du sous-dossier à créer dans « \($0) » :" } ?? "Nom du dossier à créer :"
        guard let name = Dialogs.prompt("Nouveau dossier", message, confirmTitle: "Créer") else { return }
        if let folder = library.createFolder(name: name, parentID: parentID) {
            appState.sidebarSelection = .folder(folder.id)
        } else {
            Dialogs.error("Dossier non créé", "Le nom du dossier ne peut pas être vide.")
        }
    }

    // MARK: - Contenu

    @ViewBuilder
    private var detail: some View {
        switch appState.sidebarSelection ?? .dashboard {
        case .dashboard:
            DashboardView()
        case .documents:
            DocumentListView(scope: .active)
        case .archives:
            DocumentListView(scope: .archived)
        case .folders:
            FoldersOverviewView()
        case .folder(let id):
            DocumentListView(scope: .folder(id))
                .id(id)
        case .history:
            HistoryView()
        }
    }

    // MARK: - Barre d'outils

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if appState.session != nil {
                Button {
                    appState.windows.showEditor()
                } label: {
                    Label("Reprendre l'édition", systemImage: "rectangle.and.pencil.and.ellipsis")
                }
                .labelStyle(.titleAndIcon)
                .help("Rouvre la fenêtre de prévisualisation du document numérisé non encore enregistré")
            }

            Button {
                appState.windows.showSettings()
            } label: {
                Label("Réglages du scanner", systemImage: "slider.horizontal.3")
            }
            .labelStyle(.titleAndIcon)
            .help("Ouvre la fenêtre de réglages : entrée, sortie PDF et sortie JPG")

            Button {
                appState.startScan()
            } label: {
                Label("Numériser", systemImage: "scanner")
            }
            .labelStyle(.titleAndIcon)
            .buttonStyle(.borderedProminent)
            .disabled(appState.isBusy)
            .help("Numérise les feuilles placées dans le chargeur avec les réglages mémorisés")
        }
    }
}

// MARK: - État du scanner (barre latérale)

/// Ligne d'état compacte : scanner prêt ou action à mener.
@MainActor
struct ScannerStatusLine: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var scanner: ScannerManager
    @EnvironmentObject var settings: SettingsStore

    var body: some View {
        let status = ScannerStatus.current(scanner: scanner, selected: appState.selectedDevice)
        Button {
            appState.windows.showSettings()
        } label: {
            HStack(alignment: .top, spacing: 8) {
                StatusDot(isOK: status.isReady)
                VStack(alignment: .leading, spacing: 2) {
                    Text(status.title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                    Text(status.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Ouvrir les réglages du scanner")
    }
}

/// Résumé de l'état du scanner, partagé entre la barre latérale, le tableau de bord et les réglages.
struct ScannerStatus {
    var isReady: Bool
    var title: String
    var detail: String

    @MainActor
    static func current(scanner: ScannerManager, selected: ScannerDevice?) -> ScannerStatus {
        let environment = scanner.environment
        if let selected {
            if selected.kind == .twain, selected.name.localizedCaseInsensitiveContains("DR-C225") {
                if environment.canonScannerConnected {
                    return ScannerStatus(isReady: true, title: "Scanner prêt",
                                         detail: "Canon DR-C225 II branché — pilote TWAIN « \(selected.name) »")
                }
                return ScannerStatus(isReady: false, title: "Scanner non détecté",
                                     detail: "Le pilote Canon est installé, mais le scanner n'est pas visible en USB. Branchez-le et ouvrez son bac.")
            }
            return ScannerStatus(isReady: true, title: "Scanner sélectionné",
                                 detail: "\(selected.name) (\(selected.kindLabel))")
        }
        if !environment.canonDriverInstalled {
            return ScannerStatus(isReady: false, title: "Pilote Canon absent",
                                 detail: "Installez le « TWAIN Driver for Mac » du DR-C225 II depuis le site Canon.")
        }
        if !environment.rosettaAvailable {
            return ScannerStatus(isReady: false, title: "Rosetta 2 requis",
                                 detail: "Le pilote Canon est un logiciel Intel : installez Rosetta 2.")
        }
        if !environment.bridgePresent {
            return ScannerStatus(isReady: false, title: "Module TWAIN absent",
                                 detail: "Réinstallez ScanDuo : le module TwainBridge est introuvable.")
        }
        if scanner.isRefreshing {
            return ScannerStatus(isReady: false, title: "Recherche du scanner…", detail: "Interrogation des pilotes installés.")
        }
        return ScannerStatus(isReady: false, title: "Aucun scanner trouvé",
                             detail: "Branchez le scanner puis actualisez la liste dans les réglages.")
    }
}

// MARK: - Progression de la numérisation

/// Voile affiché pendant la numérisation et le traitement des pages, avec un bouton d'annulation.
@MainActor
struct ScanProgressOverlay: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var scanner: ScannerManager

    var body: some View {
        if scanner.isScanning || appState.isProcessing {
            ZStack {
                Color.black.opacity(0.28)
                    .ignoresSafeArea()
                VStack(spacing: 14) {
                    ProgressView()
                        .controlSize(.large)
                    Text(appState.isProcessing ? "Traitement des pages…" : "Numérisation en cours")
                        .font(.title3.weight(.semibold))
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(minHeight: 18)
                    if scanner.isScanning {
                        Button("Annuler la numérisation", role: .cancel) {
                            scanner.cancelScan()
                        }
                        .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(28)
                .frame(width: 360)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .shadow(color: .black.opacity(0.2), radius: 24, y: 8)
            }
            .transition(.opacity)
        }
    }

    private var message: String {
        if appState.isProcessing {
            return "Corrections et détection des pages blanches"
        }
        return scanner.statusMessage.isEmpty ? "Connexion au scanner…" : scanner.statusMessage
    }
}

// MARK: - Accès à la fenêtre AppKit

/// Donne accès à la fenêtre AppKit qui héberge une vue SwiftUI.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in
            if let window = view?.window { onWindow(window) }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in
            if let window = nsView?.window { onWindow(window) }
        }
    }
}
