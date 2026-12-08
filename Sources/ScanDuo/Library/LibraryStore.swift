import Foundation
import AppKit
import PDFKit

enum LibraryError: LocalizedError {
    case emptyName
    case documentNotFound
    case nameAlreadyUsed(String)
    case fileOperation(String)

    var errorDescription: String? {
        switch self {
        case .emptyName: return "Le nom ne peut pas être vide."
        case .documentNotFound: return "Ce document n'existe plus dans la bibliothèque."
        case .nameAlreadyUsed(let name): return "Un fichier nommé « \(name) » existe déjà dans le dossier de destination."
        case .fileOperation(let message): return message
        }
    }
}

/// Bibliothèque documentaire : documents, dossiers de classement, catégories, mots-clés et historique.
///
/// L'index est enregistré dans ~/Library/Application Support/ScanDuo/library.json.
/// Les dossiers de la bibliothèque sont des classements internes à l'application :
/// déplacer un document d'un dossier à l'autre ne déplace pas les fichiers sur le disque.
@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var documents: [LibraryDocument] = []
    @Published private(set) var folders: [LibraryFolder] = []
    @Published private(set) var history: [ScanHistoryEntry] = []
    @Published private(set) var categories: [String] = LibraryIndex.defaultCategories

    private let indexURL: URL
    private var saveWorkItem: DispatchWorkItem?

    init(indexURL: URL? = nil) {
        self.indexURL = indexURL ?? DefaultLocations.applicationSupport.appendingPathComponent("library.json")
        load()
    }

    // MARK: - Persistance

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let index = try? decoder.decode(LibraryIndex.self, from: data) else {
            // Index illisible : on le met de côté plutôt que de l'écraser.
            let backup = indexURL.deletingLastPathComponent()
                .appendingPathComponent("library-illisible-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: indexURL, to: backup)
            return
        }
        documents = index.documents
        folders = index.folders
        history = index.history
        categories = index.categories
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.saveNow() }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    /// Écrit immédiatement l'index sur le disque.
    func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        var index = LibraryIndex()
        index.documents = documents
        index.folders = folders
        index.history = history
        index.categories = categories
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(index) else { return }
        try? FileManager.default.createDirectory(at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: indexURL, options: .atomic)
    }

    // MARK: - Documents

    func document(withID id: UUID) -> LibraryDocument? {
        documents.first { $0.id == id }
    }

    func add(_ document: LibraryDocument) {
        documents.append(document)
        registerCategory(document.category)
        scheduleSave()
    }

    /// Remplace les métadonnées d'un document (catégorie, mots-clés, notes, dossier…).
    func update(_ document: LibraryDocument) {
        guard let index = documents.firstIndex(where: { $0.id == document.id }) else { return }
        documents[index] = document
        registerCategory(document.category)
        scheduleSave()
    }

    func setCategory(_ category: String, for ids: Set<UUID>) {
        let trimmed = category.trimmingCharacters(in: .whitespacesAndNewlines)
        for index in documents.indices where ids.contains(documents[index].id) {
            documents[index].category = trimmed
        }
        registerCategory(trimmed)
        scheduleSave()
    }

    func setKeywords(_ keywords: [String], for id: UUID) {
        guard let index = documents.firstIndex(where: { $0.id == id }) else { return }
        documents[index].keywords = LibraryStore.normalizedKeywords(keywords)
        scheduleSave()
    }

    func setArchived(_ archived: Bool, for ids: Set<UUID>) {
        for index in documents.indices where ids.contains(documents[index].id) {
            documents[index].isArchived = archived
        }
        scheduleSave()
    }

    func move(_ ids: Set<UUID>, toFolder folderID: UUID?) {
        for index in documents.indices where ids.contains(documents[index].id) {
            documents[index].folderID = folderID
        }
        scheduleSave()
    }

    /// Renomme un document : le PDF et les JPG associés sont renommés sur le disque,
    /// en conservant la numérotation individuelle des pages.
    func rename(_ id: UUID, to newTitle: String) throws {
        let cleanTitle = FileNaming.sanitize(newTitle)
        guard !cleanTitle.isEmpty else { throw LibraryError.emptyName }
        guard let index = documents.firstIndex(where: { $0.id == id }) else { throw LibraryError.documentNotFound }
        var document = documents[index]
        let oldTitle = document.title
        guard cleanTitle != oldTitle else { return }

        let fileManager = FileManager.default

        // Prépare tous les renommages avant d'en exécuter un seul.
        func target(for path: String) -> URL {
            let url = URL(fileURLWithPath: path)
            let name = url.lastPathComponent
            let newName: String
            if name.hasPrefix(oldTitle) {
                newName = cleanTitle + name.dropFirst(oldTitle.count)
            } else {
                newName = cleanTitle + "." + url.pathExtension
            }
            return url.deletingLastPathComponent().appendingPathComponent(newName)
        }

        let moves: [(from: URL, to: URL)] = document.allFileURLs.map { (from: $0, to: target(for: $0.path)) }
        for move in moves where move.from.path != move.to.path {
            if fileManager.fileExists(atPath: move.to.path) {
                throw LibraryError.nameAlreadyUsed(move.to.lastPathComponent)
            }
        }

        var done: [(from: URL, to: URL)] = []
        do {
            for move in moves where fileManager.fileExists(atPath: move.from.path) && move.from.path != move.to.path {
                try fileManager.moveItem(at: move.from, to: move.to)
                done.append(move)
            }
        } catch {
            // Annule les renommages déjà effectués pour ne pas laisser un document à moitié renommé.
            for move in done.reversed() {
                try? fileManager.moveItem(at: move.to, to: move.from)
            }
            throw LibraryError.fileOperation("Renommage impossible : \(error.localizedDescription)")
        }

        document.pdfPaths = document.pdfPaths.map { target(for: $0).path }
        document.jpgPaths = document.jpgPaths.map { target(for: $0).path }
        document.title = cleanTitle
        documents[index] = document
        scheduleSave()
    }

    /// Supprime des documents de la bibliothèque. Les fichiers sont placés dans la corbeille si demandé.
    func delete(_ ids: Set<UUID>, moveFilesToTrash: Bool) {
        if moveFilesToTrash {
            for document in documents where ids.contains(document.id) {
                for url in document.allFileURLs where FileManager.default.fileExists(atPath: url.path) {
                    try? FileManager.default.trashItem(at: url, resultingItemURL: nil)
                }
            }
        }
        documents.removeAll { ids.contains($0.id) }
        scheduleSave()
    }

    /// Ajoute à la bibliothèque des PDF existants (sans les déplacer). Le texte des PDF est indexé pour la recherche.
    @discardableResult
    func importPDFs(_ urls: [URL], folderID: UUID? = nil) -> [LibraryDocument] {
        var imported: [LibraryDocument] = []
        let knownPaths = Set(documents.flatMap { $0.pdfPaths })
        for url in urls where url.pathExtension.lowercased() == "pdf" && !knownPaths.contains(url.path) {
            var document = LibraryDocument(title: url.deletingPathExtension().lastPathComponent)
            document.pdfPaths = [url.path]
            document.folderID = folderID
            if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
               let created = attributes[.creationDate] as? Date {
                document.createdAt = created
            }
            if let pdf = PDFDocument(url: url) {
                document.pageCount = pdf.pageCount
                document.ocrText = pdf.string ?? ""
            }
            documents.append(document)
            imported.append(document)
        }
        if !imported.isEmpty { scheduleSave() }
        return imported
    }

    // MARK: - Catégories et mots-clés

    private func registerCategory(_ category: String) {
        let trimmed = category.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !categories.contains(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) else { return }
        categories.append(trimmed)
        categories.sort { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func addCategory(_ category: String) {
        registerCategory(category)
        scheduleSave()
    }

    func removeCategory(_ category: String) {
        categories.removeAll { $0 == category }
        scheduleSave()
    }

    /// Tous les mots-clés utilisés dans la bibliothèque, triés.
    var allKeywords: [String] {
        Array(Set(documents.flatMap { $0.keywords })).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Nettoie une liste de mots-clés : espaces retirés, doublons supprimés.
    static func normalizedKeywords(_ keywords: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for keyword in keywords {
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    /// Découpe une saisie « facture, edf ; 2026 » en mots-clés.
    static func parseKeywords(_ text: String) -> [String] {
        normalizedKeywords(text.components(separatedBy: CharacterSet(charactersIn: ",;\n")))
    }

    // MARK: - Dossiers

    func folder(withID id: UUID?) -> LibraryFolder? {
        guard let id else { return nil }
        return folders.first { $0.id == id }
    }

    func children(of parentID: UUID?) -> [LibraryFolder] {
        folders.filter { $0.parentID == parentID }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Identifiants d'un dossier et de tous ses sous-dossiers.
    func descendantIDs(of folderID: UUID) -> Set<UUID> {
        var result: Set<UUID> = [folderID]
        var queue = [folderID]
        while let current = queue.popLast() {
            for child in folders where child.parentID == current && !result.contains(child.id) {
                result.insert(child.id)
                queue.append(child.id)
            }
        }
        return result
    }

    /// Chemin lisible d'un dossier, par exemple « Maison › Factures › 2026 ».
    func path(of folderID: UUID?) -> String {
        var names: [String] = []
        var current = folder(withID: folderID)
        var guardCount = 0
        while let folder = current, guardCount < 50 {
            names.insert(folder.name, at: 0)
            current = self.folder(withID: folder.parentID)
            guardCount += 1
        }
        return names.joined(separator: " › ")
    }

    @discardableResult
    func createFolder(name: String, parentID: UUID?) -> LibraryFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let folder = LibraryFolder(name: trimmed, parentID: parentID)
        folders.append(folder)
        scheduleSave()
        return folder
    }

    func renameFolder(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let index = folders.firstIndex(where: { $0.id == id }) else { return }
        folders[index].name = trimmed
        scheduleSave()
    }

    /// Déplace un dossier dans un autre (refusé si la destination est l'un de ses sous-dossiers).
    func moveFolder(_ id: UUID, toParent parentID: UUID?) {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return }
        if let parentID, descendantIDs(of: id).contains(parentID) { return }
        folders[index].parentID = parentID
        scheduleSave()
    }

    /// Supprime un dossier et ses sous-dossiers. Les documents qu'ils contenaient remontent dans le dossier parent.
    func deleteFolder(_ id: UUID) {
        guard let folder = folder(withID: id) else { return }
        let removed = descendantIDs(of: id)
        for index in documents.indices {
            if let folderID = documents[index].folderID, removed.contains(folderID) {
                documents[index].folderID = folder.parentID
            }
        }
        folders.removeAll { removed.contains($0.id) }
        scheduleSave()
    }

    /// Documents d'un dossier (hors archives), sous-dossiers compris si demandé.
    func documentsInFolder(_ folderID: UUID, includingSubfolders: Bool) -> [LibraryDocument] {
        let ids: Set<UUID> = includingSubfolders ? descendantIDs(of: folderID) : [folderID]
        return documents.filter { document in
            guard let documentFolder = document.folderID else { return false }
            return ids.contains(documentFolder) && !document.isArchived
        }
    }

    func documentCount(inFolder folderID: UUID) -> Int {
        documentsInFolder(folderID, includingSubfolders: true).count
    }

    // MARK: - Listes et recherche

    var activeDocuments: [LibraryDocument] { documents.filter { !$0.isArchived } }
    var archivedDocuments: [LibraryDocument] { documents.filter { $0.isArchived } }

    /// Recherche dans les titres, catégories, mots-clés, notes et texte reconnu (OCR).
    /// Tous les mots de la requête doivent être présents ; la casse et les accents sont ignorés.
    func search(_ query: String, in candidates: [LibraryDocument]? = nil) -> [LibraryDocument] {
        let terms = LibraryStore.searchTerms(query)
        let source = candidates ?? documents
        guard !terms.isEmpty else { return source }
        return source.filter { document in
            let haystack = LibraryStore.fold(
                [document.title, document.category, document.keywords.joined(separator: " "), document.notes, document.ocrText]
                    .joined(separator: "\n")
            )
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    /// Extrait du texte reconnu autour de la première occurrence de la requête.
    func snippet(for query: String, in document: LibraryDocument, radius: Int = 60) -> String? {
        guard let term = LibraryStore.searchTerms(query).first, !document.ocrText.isEmpty else { return nil }
        let text = document.ocrText
        guard let range = text.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { return nil }
        let start = text.index(range.lowerBound, offsetBy: -radius, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(range.upperBound, offsetBy: radius, limitedBy: text.endIndex) ?? text.endIndex
        let excerpt = text[start..<end].replacingOccurrences(of: "\n", with: " ")
        return (start > text.startIndex ? "…" : "") + excerpt + (end < text.endIndex ? "…" : "")
    }

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "fr_FR"))
    }

    static func searchTerms(_ query: String) -> [String] {
        fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    // MARK: - Historique

    func addHistory(_ entry: ScanHistoryEntry) {
        history.insert(entry, at: 0)
        if history.count > 2000 { history.removeLast(history.count - 2000) }
        scheduleSave()
    }

    func removeHistory(_ ids: Set<UUID>) {
        history.removeAll { ids.contains($0.id) }
        scheduleSave()
    }

    func clearHistory() {
        history.removeAll()
        scheduleSave()
    }
}
