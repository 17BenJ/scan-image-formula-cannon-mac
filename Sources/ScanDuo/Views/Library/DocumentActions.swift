import AppKit
import PDFKit

/// Dossier de la bibliothèque accompagné de sa profondeur dans l'arborescence.
struct FolderNode: Identifiable {
    let folder: LibraryFolder
    let depth: Int

    var id: UUID { folder.id }

    /// Nom précédé d'un retrait proportionnel à la profondeur (pour les menus).
    var indentedName: String {
        String(repeating: "\u{00A0}\u{00A0}\u{00A0}\u{00A0}", count: depth) + folder.name
    }
}

/// Actions sur les documents de la bibliothèque : ouverture, export, partage, fusion, séparation, suppression.
@MainActor
enum DocumentActions {

    // MARK: - Fichiers

    /// Fichiers du document encore présents sur le disque.
    static func existingFiles(of document: LibraryDocument) -> [URL] {
        document.allFileURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func existingPDFs(of document: LibraryDocument) -> [URL] {
        document.pdfURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func existingJPGs(of document: LibraryDocument) -> [URL] {
        document.jpgURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Fichier à afficher : le premier PDF présent, sinon la première image présente.
    static func previewFile(of document: LibraryDocument) -> URL? {
        existingPDFs(of: document).first ?? existingJPGs(of: document).first
    }

    // MARK: - Arborescence des dossiers

    /// Arborescence complète, aplatie dans l'ordre d'affichage.
    static func folderTree(in library: LibraryStore, excluding excluded: Set<UUID> = []) -> [FolderNode] {
        var nodes: [FolderNode] = []
        func visit(_ parentID: UUID?, depth: Int) {
            guard depth < 50 else { return }
            for folder in library.children(of: parentID) where !excluded.contains(folder.id) {
                nodes.append(FolderNode(folder: folder, depth: depth))
                visit(folder.id, depth: depth + 1)
            }
        }
        visit(nil, depth: 0)
        return nodes
    }

    // MARK: - Ouverture

    /// Ouvre le document dans Aperçu (ou, à défaut, dans l'application par défaut).
    static func openInPreview(_ document: LibraryDocument) {
        guard let url = previewFile(of: document) else {
            Dialogs.error("Fichier introuvable", "Les fichiers de « \(document.title) » n'existent plus à leur emplacement d'origine.")
            return
        }
        if let preview = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Preview") {
            NSWorkspace.shared.open([url], withApplicationAt: preview,
                                    configuration: NSWorkspace.OpenConfiguration(), completionHandler: nil)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    static func revealInFinder(_ documents: [LibraryDocument]) {
        let urls = documents.flatMap { existingFiles(of: $0) }
        guard !urls.isEmpty else {
            Dialogs.error("Fichiers introuvables", "Aucun fichier de la sélection n'existe encore sur le disque.")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: - Export

    /// Copie les fichiers (PDF et JPG) des documents vers un dossier choisi par l'utilisateur.
    static func export(_ documents: [LibraryDocument]) {
        let files = documents.flatMap { existingFiles(of: $0) }
        guard !files.isEmpty else {
            Dialogs.error("Rien à exporter", "Aucun fichier de la sélection n'existe encore sur le disque.")
            return
        }
        guard let folder = Dialogs.chooseFolder(title: "Exporter vers…") else { return }

        var copied = 0
        var failures: [String] = []
        for file in files {
            let destination = FileNaming.uniqueURL(for: folder.appendingPathComponent(file.lastPathComponent))
            do {
                try FileManager.default.copyItem(at: file, to: destination)
                copied += 1
            } catch {
                failures.append(file.lastPathComponent)
            }
        }
        if failures.isEmpty {
            Dialogs.info("Export terminé",
                         "\(copied) fichier\(copied > 1 ? "s ont été copiés" : " a été copié") dans « \(folder.lastPathComponent) ».")
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } else {
            Dialogs.error("Export incomplet",
                          "\(copied) fichier(s) copié(s). Échec pour : \(failures.joined(separator: ", ")).")
        }
    }

    // MARK: - Partage par e-mail

    /// Prépare un nouveau message dans le client e-mail par défaut, avec les fichiers en pièces jointes.
    static func shareByEmail(_ documents: [LibraryDocument], includeImages: Bool) {
        var files: [URL] = []
        for document in documents {
            let pdfs = existingPDFs(of: document)
            files += pdfs
            if includeImages || pdfs.isEmpty {
                files += existingJPGs(of: document)
            }
        }
        guard !files.isEmpty else {
            Dialogs.error("Rien à partager", "Aucun fichier de la sélection n'existe encore sur le disque.")
            return
        }
        guard let service = NSSharingService(named: .composeEmail) else {
            Dialogs.error("Partage par e-mail indisponible",
                          "Aucun client e-mail n'est configuré sur ce Mac. Configurez Mail (ou une autre application de messagerie) puis réessayez.")
            return
        }
        service.subject = documents.count == 1 ? documents[0].title : "\(documents.count) documents numérisés"
        let items: [Any] = files
        guard service.canPerform(withItems: items) else {
            Dialogs.error("Partage par e-mail indisponible",
                          "Le client e-mail de ce Mac ne peut pas créer de message avec ces pièces jointes.")
            return
        }
        service.perform(withItems: items)
    }

    // MARK: - Catégorie

    /// Demande le nom d'une nouvelle catégorie et l'applique aux documents indiqués.
    static func promptNewCategory(for ids: Set<UUID>, library: LibraryStore) {
        guard let name = Dialogs.prompt("Nouvelle catégorie", "Nom de la catégorie :", confirmTitle: "Créer") else { return }
        library.addCategory(name)
        if !ids.isEmpty {
            library.setCategory(name, for: ids)
        }
    }

    // MARK: - Import

    @discardableResult
    static func importPDFs(into folderID: UUID?, library: LibraryStore) -> [LibraryDocument] {
        let urls = Dialogs.choosePDFs(title: "Importer des PDF dans la bibliothèque")
        guard !urls.isEmpty else { return [] }
        let imported = library.importPDFs(urls, folderID: folderID)
        if imported.isEmpty {
            Dialogs.info("Aucun PDF importé", "Les fichiers choisis figurent déjà dans la bibliothèque.")
        }
        return imported
    }

    // MARK: - Fusion

    /// true si chaque document possède au moins un PDF présent sur le disque.
    static func canMerge(_ documents: [LibraryDocument]) -> Bool {
        documents.count >= 2 && documents.allSatisfy { !existingPDFs(of: $0).isEmpty }
    }

    /// Fusionne les PDF des documents (dans l'ordre fourni) en un nouveau document. Les originaux sont conservés.
    @discardableResult
    static func merge(_ documents: [LibraryDocument], library: LibraryStore, settings: SettingsStore) -> LibraryDocument? {
        guard canMerge(documents), let first = documents.first else {
            Dialogs.error("Fusion impossible", "Sélectionnez au moins deux documents disposant d'un PDF présent sur le disque.")
            return nil
        }
        guard let answer = Dialogs.prompt("Fusionner \(documents.count) documents",
                                          "Nom du document fusionné (les documents d'origine sont conservés) :",
                                          defaultValue: "\(first.title)_fusion", confirmTitle: "Fusionner") else { return nil }
        let title = FileNaming.sanitize(answer)
        guard !title.isEmpty else {
            Dialogs.error("Nom invalide", "Le nom du document fusionné ne peut pas être vide.")
            return nil
        }

        let destination = settings.pdf.folderURL.appendingPathComponent(FileNaming.pdfFileName(title: title))
        let sources = documents.flatMap { existingPDFs(of: $0) }
        do {
            try PDFTools.merge(sources, into: destination)
        } catch {
            Dialogs.error("La fusion a échoué", error.localizedDescription)
            return nil
        }

        var merged = LibraryDocument(title: title)
        merged.pdfPaths = [destination.path]
        merged.pageCount = PDFTools.pageCount(of: destination)
        let texts = documents.map { $0.ocrText }.filter { !$0.isEmpty }
        merged.ocrText = texts.isEmpty ? PDFTools.extractText(from: destination) : texts.joined(separator: "\n\n")
        merged.keywords = LibraryStore.normalizedKeywords(documents.flatMap { $0.keywords })
        if documents.allSatisfy({ $0.category == first.category }) { merged.category = first.category }
        if documents.allSatisfy({ $0.folderID == first.folderID }) { merged.folderID = first.folderID }
        merged.isArchived = documents.allSatisfy { $0.isArchived }
        merged.scannerName = first.scannerName
        merged.dpi = first.dpi
        merged.colorMode = first.colorMode
        merged.notes = "Fusion de : " + documents.map { $0.title }.joined(separator: ", ")
        library.add(merged)
        return merged
    }

    // MARK: - Séparation

    /// true si le document possède un unique PDF d'au moins deux pages.
    static func canSplit(_ document: LibraryDocument) -> Bool {
        let pdfs = existingPDFs(of: document)
        return pdfs.count == 1 && PDFTools.pageCount(of: pdfs[0]) >= 2
    }

    /// Sépare le PDF du document selon les plages indiquées. Chaque partie devient un nouveau document.
    /// Le document d'origine est conservé.
    @discardableResult
    static func split(_ document: LibraryDocument, ranges: [ClosedRange<Int>], library: LibraryStore) -> [LibraryDocument] {
        guard let source = existingPDFs(of: document).first else {
            Dialogs.error("Séparation impossible", "Le PDF de « \(document.title) » est introuvable.")
            return []
        }
        let parts: [URL]
        do {
            parts = try PDFTools.split(source, ranges: ranges, into: source.deletingLastPathComponent(), baseName: document.title)
        } catch {
            Dialogs.error("La séparation a échoué", error.localizedDescription)
            return []
        }

        var created: [LibraryDocument] = []
        for (index, url) in parts.enumerated() {
            var part = LibraryDocument(title: url.deletingPathExtension().lastPathComponent)
            part.pdfPaths = [url.path]
            part.pageCount = PDFTools.pageCount(of: url)
            part.ocrText = PDFTools.extractText(from: url)
            part.category = document.category
            part.keywords = document.keywords
            part.folderID = document.folderID
            part.isArchived = document.isArchived
            part.scannerName = document.scannerName
            part.dpi = document.dpi
            part.colorMode = document.colorMode
            if index < ranges.count {
                let range = ranges[index]
                let pages = range.lowerBound == range.upperBound
                    ? "page \(range.lowerBound)"
                    : "pages \(range.lowerBound) à \(range.upperBound)"
                part.notes = "Extrait de « \(document.title) » (\(pages))."
            }
            library.add(part)
            created.append(part)
        }
        return created
    }

    // MARK: - Suppression

    /// Demande confirmation puis supprime les documents. Renvoie true si la suppression a eu lieu.
    @discardableResult
    static func delete(_ ids: Set<UUID>, library: LibraryStore) -> Bool {
        guard !ids.isEmpty else { return false }
        let alert = NSAlert()
        alert.alertStyle = .critical
        if ids.count == 1, let id = ids.first, let document = library.document(withID: id) {
            alert.messageText = "Supprimer « \(document.title) » ?"
        } else {
            alert.messageText = "Supprimer \(ids.count) documents ?"
        }
        alert.informativeText = "Vous pouvez placer les fichiers (PDF et JPG) dans la corbeille, ou seulement retirer les documents de la bibliothèque en conservant les fichiers sur le disque."
        let trashButton = alert.addButton(withTitle: "Mettre les fichiers à la corbeille")
        trashButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Retirer de la bibliothèque seulement")
        alert.addButton(withTitle: "Annuler")

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            library.delete(ids, moveFilesToTrash: true)
            return true
        case .alertSecondButtonReturn:
            library.delete(ids, moveFilesToTrash: false)
            return true
        default:
            return false
        }
    }
}
