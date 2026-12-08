import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Contenu de la fenêtre « Prévisualisation et édition », ouverte automatiquement après chaque numérisation.
@MainActor
struct EditorRootView: View {
    @EnvironmentObject var appState: AppState

    var body: some View {
        Group {
            if let session = appState.session {
                EditorView(session: session)
                    .id(session.id)
            } else {
                EmptyStateView(systemImage: "doc.viewfinder",
                               title: "Aucun document en cours d'édition",
                               message: "Cette fenêtre s'ouvre automatiquement après chaque numérisation pour vérifier, corriger et nommer le document avant son enregistrement.")
            }
        }
        .frame(minWidth: 900, minHeight: 600)
        .background(Theme.windowBackground)
        .overlay { ScanProgressOverlay() }
    }
}

/// Édition d'un document numérisé avant l'enregistrement : vignettes, aperçu, noms des fichiers,
/// rotation, suppression, réorganisation et rescannage d'une page.
@MainActor
struct EditorView: View {
    @ObservedObject var session: ScanSession

    @EnvironmentObject var appState: AppState
    @EnvironmentObject var settings: SettingsStore

    @State private var selection: Set<UUID> = []
    /// Page affichée dans l'aperçu (dernière page cliquée).
    @State private var focusedID: UUID?
    @State private var draggingID: UUID?
    @State private var rescanTarget: RescanTarget?

    private struct RescanTarget: Identifiable {
        let id: UUID
    }

    // MARK: - Données dérivées

    private var focusedPage: ScannedPage? {
        if let focusedID, let page = session.page(withID: focusedID) { return page }
        return session.pages.first
    }

    private var selectedPagesInOrder: [ScannedPage] {
        session.pages.filter { selection.contains($0.id) }
    }

    /// Page unique sélectionnée (nécessaire pour rescanner ou déplacer).
    private var singleSelectedPage: ScannedPage? {
        let pages = selectedPagesInOrder
        return pages.count == 1 ? pages[0] : nil
    }

    private var cleanTitle: String { FileNaming.sanitize(session.title) }
    private var cleanJPGName: String { FileNaming.sanitize(session.jpgBaseName) }

    /// Fichiers qui seront créés. Pendant l'enregistrement, la liste établie au départ est conservée :
    /// les fichiers en cours d'écriture ne doivent pas être pris pour des fichiers déjà présents.
    private var plannedFiles: (pdf: [URL], jpg: [URL]) {
        appState.exportPlan ?? ExportService.plannedFiles(for: appState.exportRequest(for: session))
    }

    private var nothingEnabled: Bool { !settings.pdf.enabled && !settings.jpg.enabled }

    /// Raison qui empêche l'enregistrement, ou nil si tout est en ordre.
    private func blockingReason(planned: (pdf: [URL], jpg: [URL])) -> String? {
        // Pendant l'enregistrement, les fichiers trouvés sur le disque sont ceux que l'on est en train d'écrire.
        if appState.isExporting { return nil }
        if session.pages.isEmpty { return "Le document ne contient aucune page." }
        if nothingEnabled { return "Les sorties PDF et JPG sont désactivées dans les réglages du scanner." }
        if cleanTitle.isEmpty { return "Le titre du document ne peut pas être vide." }
        if settings.jpg.enabled, cleanJPGName.isEmpty { return "Le nom des images ne peut pas être vide." }
        let fileManager = FileManager.default
        if let existing = (planned.pdf + planned.jpg).first(where: { fileManager.fileExists(atPath: $0.path) }) {
            return "Un fichier « \(existing.lastPathComponent) » existe déjà dans le dossier de destination : choisissez un autre nom pour ne rien écraser."
        }
        return nil
    }

    // MARK: - Vue

    var body: some View {
        let planned = plannedFiles
        let reason = blockingReason(planned: planned)

        VStack(spacing: 0) {
            namesHeader(planned: planned, blockingReason: reason)
            Divider()
            if !appState.scanNotices.isEmpty {
                noticesBanner
                Divider()
            }
            pageToolbar
            Divider()
            HSplitView {
                thumbnailPane(jpgNames: planned.jpg.map(\.lastPathComponent))
                    .frame(minWidth: 300, idealWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                previewPane
                    .frame(minWidth: 470, idealWidth: 620, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer(blockingReason: reason)
        }
        .onAppear {
            if focusedID == nil, let first = session.pages.first {
                focusedID = first.id
                selection = [first.id]
            }
        }
        .onChange(of: session.pages.map(\.id)) { ids in
            // Après une suppression, la sélection ne garde que les pages encore présentes.
            let present = Set(ids)
            selection = selection.intersection(present)
            if let focusedID, !present.contains(focusedID) {
                self.focusedID = selection.first ?? ids.first
            }
        }
        .sheet(item: $rescanTarget) { target in
            RescanSheet(session: session, pageID: target.id) { replaceNext in
                Task { await appState.rescanPage(target.id, alsoReplaceNextPage: replaceNext) }
            }
        }
    }

    // MARK: - Noms des fichiers

    private func namesHeader(planned: (pdf: [URL], jpg: [URL]), blockingReason: String?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Titre du document (PDF)", systemImage: "doc.richtext")
                        .font(.subheadline.weight(.medium))
                    HStack(spacing: 4) {
                        TextField("Titre du document", text: $session.title)
                            .textFieldStyle(.roundedBorder)
                            .font(.title3)
                        Text(".pdf")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity)

                Toggle(isOn: $session.jpgNameLinked) {
                    Image(systemName: "link")
                }
                .toggleStyle(.button)
                .help(session.jpgNameLinked
                      ? "Noms liés : modifier le titre du document met à jour le nom des images. Cliquez pour choisir un autre nom pour les images."
                      : "Noms indépendants. Cliquez pour que le nom des images suive de nouveau le titre du document.")
                .padding(.bottom, 2)

                VStack(alignment: .leading, spacing: 5) {
                    Label("Nom des images (JPG)", systemImage: "photo.on.rectangle")
                        .font(.subheadline.weight(.medium))
                    HStack(spacing: 4) {
                        TextField("Nom des images", text: $session.jpgBaseName)
                            .textFieldStyle(.roundedBorder)
                            .font(.title3)
                            .disabled(session.jpgNameLinked)
                        Text(pageSuffixExample(planned: planned))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .frame(maxWidth: .infinity)
            }

            VStack(alignment: .leading, spacing: 3) {
                if settings.pdf.enabled {
                    fileLine(icon: "doc.richtext", text: fileRangeText(planned.pdf), folder: settings.pdf.folderPath)
                }
                if settings.jpg.enabled {
                    fileLine(icon: "photo.on.rectangle", text: fileRangeText(planned.jpg),
                             folder: ExportService.jpgFolder(for: appState.exportRequest(for: session)).path)
                }
                if let blockingReason {
                    Label(blockingReason, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let note = numberingNote(planned: planned) {
                    Label(note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .disabled(appState.isBusy)
    }

    /// Ce qui suit le nom dans le fichier de la première image : « _Page_001.jpg », « 5.jpg » ou « .jpg ».
    private func pageSuffixExample(planned: (pdf: [URL], jpg: [URL])) -> String {
        guard let first = planned.jpg.first?.lastPathComponent, first.hasPrefix(cleanJPGName) else { return ".jpg" }
        return String(first.dropFirst(cleanJPGName.count))
    }

    /// Explique une numérotation qui ne commence pas à 1, ou des images sans numéro de page.
    private func numberingNote(planned: (pdf: [URL], jpg: [URL])) -> String? {
        guard settings.jpg.enabled, !cleanJPGName.isEmpty else { return nil }
        if !settings.jpg.addPageNumber {
            return planned.jpg.count > 1
                ? "Sans numéro de page, seule la première image porte exactement ce nom : les suivantes reçoivent leur rang (2, 3…)."
                : nil
        }
        let first = FileNaming.pageStem(base: cleanJPGName, index: 0, numbering: settings.jpg.pageNumbering) + ".jpg"
        guard let actual = planned.jpg.first?.lastPathComponent, actual != first else { return nil }
        return "Des images portant ce nom existent déjà dans le dossier : la numérotation des pages continue à leur suite."
    }

    private func fileRangeText(_ urls: [URL]) -> String {
        guard let first = urls.first else { return "" }
        guard urls.count > 1, let last = urls.last else { return first.lastPathComponent }
        return "\(first.lastPathComponent)  →  \(last.lastPathComponent)  (\(urls.count) fichiers)"
    }

    private func fileLine(icon: String, text: String, folder: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(text)
                .font(.callout.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Text("dans \((folder as NSString).abbreviatingWithTildeInPath)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
        }
    }

    // MARK: - Avertissements de la numérisation

    private var noticesBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(appState.scanNotices.enumerated()), id: \.offset) { _, notice in
                    Text(notice)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            Button {
                appState.scanNotices = []
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .help("Masquer ces messages")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.10))
    }

    // MARK: - Barre d'actions sur les pages

    /// La barre affiche les libellés complets quand la fenêtre est assez large ; sinon les actions
    /// de rotation et de déplacement passent en icônes seules. « Rescanner cette page » garde toujours son libellé.
    private var pageToolbar: some View {
        ViewThatFits(in: .horizontal) {
            pageToolbarRow(compact: false)
            pageToolbarRow(compact: true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .disabled(appState.isBusy)
    }

    private func pageToolbarRow(compact: Bool) -> some View {
        HStack(spacing: compact ? 8 : 10) {
            Group {
                Button {
                    rotateSelection(clockwise: false)
                } label: {
                    Label("Pivoter à gauche", systemImage: "rotate.left")
                }
                .keyboardShortcut("l", modifiers: .command)
                .help("Pivoter à gauche (⌘L)")
                .disabled(selection.isEmpty)

                Button {
                    rotateSelection(clockwise: true)
                } label: {
                    Label("Pivoter à droite", systemImage: "rotate.right")
                }
                .keyboardShortcut("r", modifiers: .command)
                .help("Pivoter à droite (⌘R)")
                .disabled(selection.isEmpty)

                Button {
                    shiftSelection(by: -1)
                } label: {
                    Label("Avancer", systemImage: "arrow.left")
                }
                .help("Avancer : déplace la page d'un cran vers le début du document")
                .disabled(!canShift(by: -1))

                Button {
                    shiftSelection(by: 1)
                } label: {
                    Label("Reculer", systemImage: "arrow.right")
                }
                .help("Reculer : déplace la page d'un cran vers la fin du document")
                .disabled(!canShift(by: 1))
            }
            .toolbarLabels(iconOnly: compact)
            .fixedSize()

            Button(role: .destructive) {
                deleteSelection()
            } label: {
                Label("Supprimer", systemImage: "trash")
            }
            .keyboardShortcut(.delete, modifiers: .command)
            .help("Supprimer les pages sélectionnées (⌘⌫)")
            .disabled(selection.isEmpty)
            .labelStyle(.titleAndIcon)
            .fixedSize()

            Divider()
                .frame(height: 18)

            Button {
                if let page = singleSelectedPage {
                    rescanTarget = RescanTarget(id: page.id)
                }
            } label: {
                Label("Rescanner cette page", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(singleSelectedPage == nil)
            .help(singleSelectedPage == nil
                  ? "Sélectionnez une seule page pour la rescanner"
                  : "Numérise de nouveau cette seule page et remplace son image, sans modifier les autres pages")
            .labelStyle(.titleAndIcon)
            .fixedSize()

            Button {
                Task { await appState.appendPages() }
            } label: {
                Label("Ajouter des pages", systemImage: "plus.rectangle.on.rectangle")
            }
            .help("Numérise les feuilles placées dans le chargeur et les ajoute à la fin du document")
            .labelStyle(.titleAndIcon)
            .fixedSize()

            Spacer(minLength: 8)

            Image(systemName: "square.grid.3x3")
                .foregroundStyle(.secondary)
            Slider(value: $settings.thumbnailSize, in: 100...320)
                .frame(width: compact ? 90 : 120)
                .help("Taille des vignettes")
            Image(systemName: "square.grid.2x2")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Vignettes

    private func thumbnailPane(jpgNames: [String]) -> some View {
        Group {
            if session.pages.isEmpty {
                EmptyStateView(systemImage: "doc.badge.plus",
                               title: "Le document ne contient plus aucune page",
                               message: "Placez des feuilles dans le chargeur puis cliquez sur « Ajouter des pages », ou fermez la fenêtre pour abandonner ce document.")
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: settings.thumbnailSize + 16,
                                                           maximum: settings.thumbnailSize + 48), spacing: 12)],
                              spacing: 12) {
                        ForEach(Array(session.pages.enumerated()), id: \.element.id) { index, page in
                            thumbnail(for: page, number: index + 1,
                                      fileName: index < jpgNames.count ? jpgNames[index] : nil)
                        }
                    }
                    .padding(14)
                }
                .background(
                    Color.clear
                        .contentShape(Rectangle())
                        .onTapGesture { selection = [] }
                )
            }
        }
        .background(Theme.cardBackground)
    }

    private func thumbnail(for page: ScannedPage, number: Int, fileName: String?) -> some View {
        let pageID = page.id
        return PageThumbnailCell(
            page: page,
            number: number,
            fileName: settings.jpg.enabled && !cleanJPGName.isEmpty ? fileName : nil,
            isSelected: selection.contains(pageID),
            isFocused: focusedPage?.id == pageID,
            size: settings.thumbnailSize
        )
        .opacity(draggingID == pageID ? 0.45 : 1)
        .onTapGesture { select(pageID) }
        .onDrag {
            draggingID = pageID
            return NSItemProvider(object: pageID.uuidString as NSString)
        }
        .onDrop(of: [UTType.text], delegate: PageDropDelegate(
            onEnter: {
                guard let draggingID, draggingID != pageID else { return }
                withAnimation(.easeInOut(duration: 0.18)) {
                    session.movePage(draggingID, onto: pageID)
                }
            },
            onDrop: { draggingID = nil }
        ))
        .contextMenu {
            Button("Rescanner cette page…") {
                selection = [pageID]
                focusedID = pageID
                rescanTarget = RescanTarget(id: pageID)
            }
            Divider()
            Button("Pivoter à gauche") { page.rotate(clockwise: false) }
            Button("Pivoter à droite") { page.rotate(clockwise: true) }
            Divider()
            Button("Placer au début") {
                if let first = session.pages.first, first.id != pageID {
                    session.movePage(pageID, before: first.id)
                }
            }
            Button("Placer à la fin") { session.movePageToEnd(pageID) }
            Divider()
            Button("Supprimer la page…", role: .destructive) {
                selection = [pageID]
                deleteSelection()
            }
        }
    }

    // MARK: - Aperçu

    private var previewPane: some View {
        Group {
            if let page = focusedPage, let index = session.index(of: page.id) {
                PagePreviewView(page: page, caption: "Page \(index + 1) sur \(session.pages.count)")
                    .id(page.id)
            } else {
                EmptyStateView(systemImage: "photo", title: "Aucune page à afficher",
                               message: "Sélectionnez une page pour l'afficher en grand.")
            }
        }
    }

    // MARK: - Pied de fenêtre

    private func footer(blockingReason: String?) -> some View {
        HStack(spacing: 14) {
            if appState.isExporting {
                ProgressView(value: appState.exportProgress)
                    .frame(width: 180)
                Text(appState.exportMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            Button("Fermer sans enregistrer") {
                closeWithoutSaving()
            }
            .disabled(appState.isBusy)

            Button {
                save()
            } label: {
                Label(saveTitle, systemImage: "square.and.arrow.down")
                    .frame(minWidth: 150)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .disabled(appState.isBusy || blockingReason != nil)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var saveTitle: String {
        switch (settings.pdf.enabled, settings.jpg.enabled) {
        case (true, true): return "Enregistrer le PDF et les JPG"
        case (true, false): return "Enregistrer le PDF"
        case (false, true): return "Enregistrer les JPG"
        case (false, false): return "Enregistrer"
        }
    }

    private var summary: String {
        let count = session.pages.count
        let input = session.inputSettings
        var parts = ["\(count) page\(count > 1 ? "s" : "")", "\(input.dpi) ppp", input.colorMode.shortLabel,
                     input.duplex ? "Recto verso" : "Recto seul", session.device.name]
        if selection.count > 1 {
            parts.insert("\(selection.count) sélectionnées", at: 1)
        }
        return parts.joined(separator: "  ·  ")
    }

    // MARK: - Actions

    private func select(_ id: UUID) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if selection.contains(id) {
                selection.remove(id)
            } else {
                selection.insert(id)
                focusedID = id
            }
        } else if flags.contains(.shift), let anchor = focusedID,
                  let from = session.index(of: anchor), let to = session.index(of: id) {
            let range = min(from, to)...max(from, to)
            selection.formUnion(session.pages[range].map(\.id))
        } else {
            selection = [id]
            focusedID = id
        }
    }

    private func rotateSelection(clockwise: Bool) {
        for page in selectedPagesInOrder {
            page.rotate(clockwise: clockwise)
        }
    }

    private func canShift(by offset: Int) -> Bool {
        guard let page = singleSelectedPage, let index = session.index(of: page.id) else { return false }
        let target = index + offset
        return target >= 0 && target < session.pages.count
    }

    private func shiftSelection(by offset: Int) {
        guard let page = singleSelectedPage else { return }
        withAnimation(.easeInOut(duration: 0.18)) {
            session.shiftPage(page.id, by: offset)
        }
    }

    private func deleteSelection() {
        let pages = selectedPagesInOrder
        guard !pages.isEmpty else { return }
        let title: String
        if pages.count == 1, let index = session.index(of: pages[0].id) {
            title = "Supprimer la page \(index + 1) ?"
        } else {
            title = "Supprimer \(pages.count) pages ?"
        }
        let confirmed = Dialogs.confirm(title,
                                        "Les pages supprimées ne figureront ni dans le PDF ni dans les JPG. Cette action est définitive.",
                                        confirmTitle: "Supprimer", destructive: true)
        guard confirmed else { return }
        session.removePages(Set(pages.map(\.id)))
    }

    private func save() {
        Task {
            let saved = await appState.saveSession()
            if saved, let documentID = appState.lastSavedDocumentID {
                appState.reveal(documentID: documentID)
            }
        }
    }

    private func closeWithoutSaving() {
        let pages = session.pages.count
        let confirmed = Dialogs.confirm(
            "Fermer sans enregistrer ?",
            "Le document « \(session.title) » (\(pages) page\(pages > 1 ? "s" : "")) n'a pas été enregistré. Les pages numérisées seront perdues.",
            confirmTitle: "Fermer sans enregistrer",
            cancelTitle: "Continuer l'édition",
            destructive: true
        )
        if confirmed {
            appState.discardSession()
        }
    }
}

// MARK: - Glisser-déposer

/// Réorganisation des vignettes par glisser-déposer : la page glissée prend la place de la page survolée.
private struct PageDropDelegate: DropDelegate {
    let onEnter: () -> Void
    let onDrop: () -> Void

    func dropEntered(info: DropInfo) {
        onEnter()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        onDrop()
        return true
    }
}

// MARK: - Vignette

@MainActor
private struct PageThumbnailCell: View {
    @ObservedObject var page: ScannedPage
    let number: Int
    let fileName: String?
    let isSelected: Bool
    let isFocused: Bool
    let size: Double

    var body: some View {
        VStack(spacing: 6) {
            ZStack {
                if let thumbnail = page.thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .shadow(color: .black.opacity(0.22), radius: 3, y: 1)
                } else {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.primary.opacity(0.06))
                        .overlay(Image(systemName: "photo").foregroundStyle(.tertiary))
                }
            }
            .frame(width: size, height: size * 1.3)

            Text("Page \(number)")
                .font(.callout.weight(.medium))
            if let fileName {
                Text(fileName)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: size + 8)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.16) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isSelected ? Color.accentColor : (isFocused ? Theme.separator : Color.clear),
                              lineWidth: isSelected ? 2 : 1)
        )
        .contentShape(Rectangle())
        .help(fileName ?? "Page \(number)")
    }
}

// MARK: - Aperçu en grand avec zoom

@MainActor
private struct PagePreviewView: View {
    @ObservedObject var page: ScannedPage
    let caption: String

    @State private var image: NSImage?
    /// Zoom relatif à l'ajustement à la fenêtre (1 = page entière visible).
    @State private var zoom: Double = 1
    @State private var pinchStartZoom: Double?

    private struct ImageKey: Equatable {
        let url: URL
        let revision: Int
    }

    private static let zoomRange: ClosedRange<Double> = 0.5...8

    var body: some View {
        GeometryReader { proxy in
            let pixelSize = page.displayPixelSize
            let available = CGSize(width: max(proxy.size.width - 40, 60), height: max(proxy.size.height - 96, 60))
            let fitScale = min(available.width / max(pixelSize.width, 1), available.height / max(pixelSize.height, 1))
            let displaySize = CGSize(width: pixelSize.width * fitScale * zoom, height: pixelSize.height * fitScale * zoom)

            VStack(spacing: 0) {
                ScrollView([.horizontal, .vertical]) {
                    ZStack {
                        if let image {
                            Image(nsImage: image)
                                .resizable()
                                .interpolation(.high)
                        } else {
                            Rectangle()
                                .fill(Color.primary.opacity(0.05))
                                .overlay(ProgressView())
                        }
                    }
                    .frame(width: displaySize.width, height: displaySize.height)
                    .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                    .padding(20)
                    .frame(minWidth: proxy.size.width, minHeight: max(proxy.size.height - 46, 60))
                }
                .gesture(
                    MagnificationGesture()
                        .onChanged { value in
                            let start = pinchStartZoom ?? zoom
                            pinchStartZoom = start
                            zoom = clamped(start * Double(value))
                        }
                        .onEnded { _ in pinchStartZoom = nil }
                )

                Divider()
                HStack(spacing: 10) {
                    Text(caption)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .fixedSize()
                    // Seule information qui se raccourcit quand la place manque.
                    Text("\(page.pixelWidth) × \(page.pixelHeight) px · \(page.dpi) ppp")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Group {
                        Button {
                            zoom = clamped(zoom / 1.25)
                        } label: {
                            Image(systemName: "minus.magnifyingglass")
                        }
                        .help("Zoom arrière")
                        Text("\(Int((fitScale * zoom * 100).rounded())) %")
                            .font(.callout.monospacedDigit())
                            .frame(width: 54)
                        Button {
                            zoom = clamped(zoom * 1.25)
                        } label: {
                            Image(systemName: "plus.magnifyingglass")
                        }
                        .help("Zoom avant")
                        Button("Ajuster") {
                            zoom = 1
                        }
                        .help("Affiche la page entière")
                        Button("Taille réelle") {
                            zoom = clamped(1 / max(fitScale, 0.01))
                        }
                        .help("Un point de l'image par point de l'écran")
                    }
                    .fixedSize()
                }
                .padding(.horizontal, 14)
                .frame(height: 45)
                .background(.bar)
            }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
        .task(id: ImageKey(url: page.imageURL, revision: page.revision)) {
            await loadImage()
        }
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
    }

    private func loadImage() async {
        let url = page.imageURL
        let rotation = page.rotation
        // La vignette sert d'aperçu immédiat pendant le chargement de l'image en grande taille.
        if image == nil { image = page.thumbnail }
        let loaded = await Task.detached(priority: .userInitiated) {
            ImageProcessing.thumbnailImage(at: url, maxPixelSize: 3000, quarterTurns: rotation)
        }.value
        guard !Task.isCancelled else { return }
        if let loaded {
            image = NSImage(cgImage: loaded, size: NSSize(width: loaded.width, height: loaded.height))
        }
    }
}

// MARK: - Libellés de la barre d'actions

private extension View {
    /// Icône seule (le libellé reste lu par VoiceOver et affiché en infobulle) ou icône et texte.
    @ViewBuilder
    func toolbarLabels(iconOnly: Bool) -> some View {
        if iconOnly {
            labelStyle(.iconOnly)
        } else {
            labelStyle(.titleAndIcon)
        }
    }
}

// MARK: - Rescanner une page

/// Feuille de confirmation avant de rescanner une seule page.
@MainActor
struct RescanSheet: View {
    @ObservedObject var session: ScanSession
    let pageID: UUID
    let onConfirm: (_ alsoReplaceNextPage: Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var replaceNextPage = false

    private var pageIndex: Int? { session.index(of: pageID) }

    private var canReplaceNext: Bool {
        guard let pageIndex else { return false }
        return session.inputSettings.duplex && pageIndex + 1 < session.pages.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let pageIndex, let page = session.page(withID: pageID) {
                HStack(alignment: .top, spacing: 16) {
                    ZStack {
                        if let thumbnail = page.thumbnail {
                            Image(nsImage: thumbnail)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .shadow(color: .black.opacity(0.25), radius: 4, y: 1)
                        }
                    }
                    .frame(width: 130, height: 180)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Rescanner la page \(pageIndex + 1)")
                            .font(.title2.weight(.semibold))
                        Text("Replacez dans le chargeur du scanner uniquement la feuille concernée, la face à numériser placée comme un recto, puis cliquez sur « Rescanner ».")
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Seule cette page est numérisée : son image est remplacée, les autres pages et leur ordre ne changent pas.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Label(settingsSummary, systemImage: "slider.horizontal.3")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .help("Réglages de la numérisation initiale, réutilisés pour cette page")

                        if canReplaceNext {
                            Toggle("Remplacer aussi la page \(pageIndex + 2) par le verso de la feuille", isOn: $replaceNextPage)
                                .help("La feuille est numérisée en recto verso : le recto remplace la page \(pageIndex + 1), le verso la page \(pageIndex + 2)")
                        }
                    }
                }
            } else {
                Text("Cette page n'existe plus.")
            }

            HStack {
                Spacer()
                Button("Annuler", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button {
                    let replaceNext = replaceNextPage && canReplaceNext
                    dismiss()
                    onConfirm(replaceNext)
                } label: {
                    Label("Rescanner", systemImage: "arrow.triangle.2.circlepath")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(pageIndex == nil)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var settingsSummary: String {
        let input = session.inputSettings
        return "Réglages d'origine conservés : \(input.dpi) ppp · \(input.colorMode.shortLabel) · \(input.paperSize.label)"
    }
}
