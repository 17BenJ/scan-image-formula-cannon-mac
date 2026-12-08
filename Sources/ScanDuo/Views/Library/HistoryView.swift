import SwiftUI

/// Filtre de l'historique selon l'issue de la numérisation.
enum HistoryFilter: String, CaseIterable, Identifiable {
    case all
    case saved
    case cancelled
    case failed

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return "Toutes"
        case .saved: return "Enregistrées"
        case .cancelled: return "Annulées"
        case .failed: return "Échecs"
        }
    }

    func matches(_ entry: ScanHistoryEntry) -> Bool {
        switch self {
        case .all: return true
        case .saved: return entry.outcome == .saved
        case .cancelled: return entry.outcome == .cancelled
        case .failed: return entry.outcome == .failed
        }
    }
}

/// « Historique des numérisations » : journal de toutes les numérisations, réussies ou non.
@MainActor
struct HistoryView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var library: LibraryStore

    @State private var selection: Set<UUID> = []
    @State private var outcomeFilter: HistoryFilter = .all

    init() {}

    private var visibleEntries: [ScanHistoryEntry] {
        library.history.filter { outcomeFilter.matches($0) }
    }

    var body: some View {
        let entries = visibleEntries
        VStack(spacing: 0) {
            headerBar(visibleCount: entries.count)
            Divider()
            if library.history.isEmpty {
                EmptyStateView(systemImage: "clock.arrow.circlepath", title: "Aucune numérisation",
                               message: "Chaque numérisation — enregistrée, annulée ou en échec — est consignée ici avec sa date, le scanner utilisé et ses réglages.")
            } else if entries.isEmpty {
                EmptyStateView(systemImage: "line.3.horizontal.decrease.circle", title: "Aucune entrée à afficher",
                               message: emptyFilterMessage)
            } else {
                entryList(entries)
            }
        }
        .onChange(of: library.history.count) { _ in
            let known = Set(library.history.map { $0.id })
            let pruned = selection.intersection(known)
            if pruned != selection { selection = pruned }
        }
    }

    private var emptyFilterMessage: String {
        "Aucune numérisation ne correspond au filtre « \(outcomeFilter.label) »."
    }

    // MARK: - En-tête

    private func headerBar(visibleCount: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("Historique des numérisations")
                    .font(.title2.weight(.semibold))
                    .lineLimit(1)
                Text(countLabel(visibleCount))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Picker("Filtre", selection: $outcomeFilter) {
                ForEach(HistoryFilter.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            Button {
                removeSelection()
            } label: {
                Label("Supprimer la sélection", systemImage: "minus.circle")
            }
            .disabled(selection.isEmpty)
            .help("Retire les entrées sélectionnées de l'historique (les documents ne sont pas supprimés)")
            Button(role: .destructive) {
                clearHistory()
            } label: {
                Label("Effacer l'historique…", systemImage: "trash")
            }
            .disabled(library.history.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func countLabel(_ visibleCount: Int) -> String {
        let total = library.history.count
        if total == 0 { return "Aucune numérisation" }
        let totalLabel = total == 1 ? "1 numérisation" : "\(total) numérisations"
        if visibleCount == total { return totalLabel }
        return "\(visibleCount) affichée\(visibleCount > 1 ? "s" : "") sur \(totalLabel)"
    }

    // MARK: - Liste

    private func entryList(_ entries: [ScanHistoryEntry]) -> some View {
        List(selection: $selection) {
            ForEach(entries) { entry in
                HistoryRowView(entry: entry,
                               documentExists: documentExists(for: entry),
                               onReveal: { reveal(entry) })
                    .tag(entry.id)
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: UUID.self) { ids in
            contextMenuItems(for: ids)
        } primaryAction: { ids in
            if let id = ids.first, let entry = library.history.first(where: { $0.id == id }) {
                reveal(entry)
            }
        }
    }

    @ViewBuilder
    private func contextMenuItems(for ids: Set<UUID>) -> some View {
        if ids.count == 1, let id = ids.first, let entry = library.history.first(where: { $0.id == id }) {
            Button("Afficher le document") {
                reveal(entry)
            }
            .disabled(!documentExists(for: entry))
            Divider()
        }
        if !ids.isEmpty {
            Button(ids.count == 1 ? "Supprimer cette entrée" : "Supprimer ces \(ids.count) entrées") {
                library.removeHistory(ids)
                selection.subtract(ids)
            }
        }
    }

    // MARK: - Actions

    private func documentExists(for entry: ScanHistoryEntry) -> Bool {
        guard let documentID = entry.documentID else { return false }
        return library.document(withID: documentID) != nil
    }

    private func reveal(_ entry: ScanHistoryEntry) {
        guard let documentID = entry.documentID, library.document(withID: documentID) != nil else { return }
        appState.reveal(documentID: documentID)
    }

    private func removeSelection() {
        guard !selection.isEmpty else { return }
        library.removeHistory(selection)
        selection = []
    }

    private func clearHistory() {
        let confirmed = Dialogs.confirm("Effacer tout l'historique des numérisations ?",
                                        "Les \(library.history.count) entrées du journal seront supprimées. Les documents et leurs fichiers ne sont pas touchés.",
                                        confirmTitle: "Effacer", destructive: true)
        guard confirmed else { return }
        library.clearHistory()
        selection = []
    }
}

/// Ligne de l'historique : issue, date, scanner, réglages et document produit.
@MainActor
struct HistoryRowView: View {
    let entry: ScanHistoryEntry
    /// true si le document produit figure encore dans la bibliothèque.
    let documentExists: Bool
    let onReveal: () -> Void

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

    private var headline: String {
        if !entry.documentTitle.isEmpty { return entry.documentTitle }
        switch entry.outcome {
        case .saved: return "Document enregistré"
        case .cancelled: return "Numérisation annulée"
        case .failed: return "Numérisation en échec"
        }
    }

    private var settingsLine: String {
        var parts: [String] = []
        if !entry.scannerName.isEmpty { parts.append(entry.scannerName) }
        if entry.pageCount > 0 {
            parts.append(entry.pageCount == 1 ? "1 page" : "\(entry.pageCount) pages")
        }
        parts.append(entry.duplex ? "Recto verso" : "Recto seul")
        if entry.dpi > 0 { parts.append("\(entry.dpi) ppp") }
        if !entry.colorMode.isEmpty { parts.append(entry.colorMode) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: iconName)
                .font(.title3)
                .foregroundStyle(iconColor)
                .frame(width: 26)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                titleLine
                Text(settingsLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !entry.message.isEmpty {
                    Text(entry.message)
                        .font(.caption)
                        .foregroundStyle(entry.outcome == .failed ? Color.orange : Color.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 4) {
                Text(entry.date.shortFrench)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if entry.documentID != nil {
                    revealButton
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var titleLine: some View {
        HStack(spacing: 6) {
            Text(headline)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .truncationMode(.middle)
            Text(entry.outcome.label)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Capsule().fill(iconColor.opacity(0.16)))
                .foregroundStyle(iconColor)
        }
    }

    private var revealButton: some View {
        Button("Afficher le document") {
            onReveal()
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .disabled(!documentExists)
        .help(documentExists
              ? "Affiche le document dans la bibliothèque"
              : "Ce document ne figure plus dans la bibliothèque")
    }
}
