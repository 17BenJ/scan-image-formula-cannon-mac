import SwiftUI
import AppKit

/// « Mes dossiers » : arborescence des dossiers de classement, création, renommage, déplacement et suppression.
@MainActor
struct FoldersOverviewView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var library: LibraryStore

    @State private var selection: UUID?

    init() {}

    private var nodes: [FolderNode] {
        DocumentActions.folderTree(in: library)
    }

    private var selectedFolder: LibraryFolder? {
        guard let selection else { return nil }
        return library.folder(withID: selection)
    }

    /// Documents (hors archives) qui ne sont classés dans aucun dossier.
    private var unfiledCount: Int {
        library.activeDocuments.filter { $0.folderID == nil }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            if library.folders.isEmpty {
                emptyState
            } else {
                folderList
                Divider()
                footer
            }
        }
        .onChange(of: library.folders.count) { _ in
            if let selection, library.folder(withID: selection) == nil {
                self.selection = nil
            }
        }
    }

    // MARK: - En-tête

    private var headerBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Mes dossiers")
                    .font(.title2.weight(.semibold))
                Text(countLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button {
                if let folder = selectedFolder { open(folder) }
            } label: {
                Label("Ouvrir", systemImage: "arrow.right.circle")
            }
            .disabled(selectedFolder == nil)
            .help("Affiche les documents du dossier sélectionné")
            Button {
                if let folder = selectedFolder { createFolder(parentID: folder.id) }
            } label: {
                Label("Nouveau sous-dossier…", systemImage: "folder.badge.plus")
            }
            .disabled(selectedFolder == nil)
            Button {
                createFolder(parentID: nil)
            } label: {
                Label("Nouveau dossier…", systemImage: "plus")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var countLabel: String {
        let count = library.folders.count
        switch count {
        case 0: return "Aucun dossier"
        case 1: return "1 dossier"
        default: return "\(count) dossiers et sous-dossiers"
        }
    }

    private var emptyState: some View {
        VStack(spacing: 4) {
            EmptyStateView(systemImage: "folder.badge.plus", title: "Aucun dossier",
                           message: "Créez des dossiers et des sous-dossiers pour classer vos documents. Le classement est propre à ScanDuo : les fichiers PDF et JPG ne sont pas déplacés sur le disque.")
                .frame(maxHeight: 280)
            Button {
                createFolder(parentID: nil)
            } label: {
                Label("Nouveau dossier…", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            Spacer()
        }
    }

    // MARK: - Liste

    private var folderList: some View {
        List(selection: $selection) {
            ForEach(nodes) { node in
                row(node)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: UUID.self) { ids in
            contextMenuItems(for: ids)
        } primaryAction: { ids in
            if let id = ids.first {
                appState.sidebarSelection = .folder(id)
            }
        }
    }

    private func row(_ node: FolderNode) -> some View {
        let documents = library.documentCount(inFolder: node.id)
        let subfolders = library.children(of: node.id).count
        return HStack(spacing: 8) {
            Image(systemName: "folder.fill")
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text(node.folder.name)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                Text(rowCaption(documents: documents, subfolders: subfolders))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Ouvrir") {
                open(node.folder)
            }
            .buttonStyle(.borderless)
            Menu {
                folderMenuItems(for: node.folder)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Actions sur ce dossier")
        }
        .padding(.leading, CGFloat(node.depth) * 22)
        .padding(.vertical, 3)
        .contentShape(Rectangle())
        .tag(node.id)
    }

    private func rowCaption(documents: Int, subfolders: Int) -> String {
        var parts: [String] = []
        switch documents {
        case 0: parts.append("Aucun document")
        case 1: parts.append("1 document")
        default: parts.append("\(documents) documents")
        }
        if subfolders == 1 {
            parts.append("1 sous-dossier")
        } else if subfolders > 1 {
            parts.append("\(subfolders) sous-dossiers")
        }
        return parts.joined(separator: " · ")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .foregroundStyle(.secondary)
            Text(footerText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            Button("Afficher Mes documents") {
                appState.sidebarSelection = .documents
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var footerText: String {
        let count = unfiledCount
        let unfiled: String
        switch count {
        case 0: unfiled = "Tous les documents sont classés dans un dossier."
        case 1: unfiled = "1 document n'est classé dans aucun dossier."
        default: unfiled = "\(count) documents ne sont classés dans aucun dossier."
        }
        return unfiled + " Pour classer un document : « Mes documents », puis « Dossier de classement »."
    }

    // MARK: - Menus

    @ViewBuilder
    private func contextMenuItems(for ids: Set<UUID>) -> some View {
        if let id = ids.first, let folder = library.folder(withID: id) {
            folderMenuItems(for: folder)
        } else {
            Button("Nouveau dossier…") {
                createFolder(parentID: nil)
            }
        }
    }

    @ViewBuilder
    private func folderMenuItems(for folder: LibraryFolder) -> some View {
        Button("Ouvrir") {
            open(folder)
        }
        Divider()
        Button("Nouveau sous-dossier…") {
            createFolder(parentID: folder.id)
        }
        Button("Renommer…") {
            rename(folder)
        }
        Menu("Déplacer vers") {
            moveMenuItems(for: folder)
        }
        Divider()
        Button("Supprimer…", role: .destructive) {
            delete(folder)
        }
    }

    /// Destinations possibles : le niveau principal et tous les dossiers hors de la branche déplacée.
    @ViewBuilder
    private func moveMenuItems(for folder: LibraryFolder) -> some View {
        Button("Niveau principal") {
            library.moveFolder(folder.id, toParent: nil)
        }
        .disabled(folder.parentID == nil)
        let destinations = DocumentActions.folderTree(in: library, excluding: [folder.id])
        if !destinations.isEmpty {
            Divider()
            ForEach(destinations) { destination in
                Button(destination.indentedName) {
                    move(folder, into: destination.folder)
                }
                .disabled(destination.id == folder.parentID)
            }
        }
    }

    // MARK: - Actions

    private func open(_ folder: LibraryFolder) {
        appState.sidebarSelection = .folder(folder.id)
    }

    private func siblingExists(named name: String, parentID: UUID?, ignoring ignoredID: UUID?) -> Bool {
        library.children(of: parentID).contains { sibling in
            sibling.id != ignoredID && sibling.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    private func createFolder(parentID: UUID?) {
        let isSubfolder = parentID != nil
        let parentPath = library.path(of: parentID)
        let message = isSubfolder ? "Nom du sous-dossier à créer dans « \(parentPath) » :" : "Nom du dossier :"
        guard let name = Dialogs.prompt(isSubfolder ? "Nouveau sous-dossier" : "Nouveau dossier", message,
                                        confirmTitle: "Créer") else { return }
        guard !siblingExists(named: name, parentID: parentID, ignoring: nil) else {
            Dialogs.error("Nom déjà utilisé", "Un dossier nommé « \(name) » existe déjà à cet emplacement.")
            return
        }
        if let created = library.createFolder(name: name, parentID: parentID) {
            selection = created.id
        }
    }

    private func rename(_ folder: LibraryFolder) {
        guard let name = Dialogs.prompt("Renommer le dossier", "Nouveau nom de « \(folder.name) » :",
                                        defaultValue: folder.name, confirmTitle: "Renommer") else { return }
        guard name != folder.name else { return }
        guard !siblingExists(named: name, parentID: folder.parentID, ignoring: folder.id) else {
            Dialogs.error("Nom déjà utilisé", "Un dossier nommé « \(name) » existe déjà à cet emplacement.")
            return
        }
        library.renameFolder(folder.id, to: name)
    }

    private func move(_ folder: LibraryFolder, into destination: LibraryFolder) {
        guard !siblingExists(named: folder.name, parentID: destination.id, ignoring: folder.id) else {
            Dialogs.error("Déplacement impossible",
                          "« \(destination.name) » contient déjà un dossier nommé « \(folder.name) ».")
            return
        }
        library.moveFolder(folder.id, toParent: destination.id)
    }

    private func delete(_ folder: LibraryFolder) {
        let subfolders = library.descendantIDs(of: folder.id).count - 1
        let documents = library.documentCount(inFolder: folder.id)
        var message = "Aucun document ni fichier n'est supprimé."
        if documents > 0 {
            let destination = folder.parentID == nil
                ? "ne seront plus classés dans aucun dossier"
                : "seront reclassés dans « \(library.path(of: folder.parentID)) »"
            message = "Aucun document ni fichier n'est supprimé : les documents de ce dossier \(destination)."
        }
        if subfolders == 1 {
            message += " Son sous-dossier sera également supprimé."
        } else if subfolders > 1 {
            message += " Ses \(subfolders) sous-dossiers seront également supprimés."
        }
        guard Dialogs.confirm("Supprimer le dossier « \(folder.name) » ?", message,
                              confirmTitle: "Supprimer", destructive: true) else { return }
        library.deleteFolder(folder.id)
        if selection == folder.id { selection = nil }
    }
}
