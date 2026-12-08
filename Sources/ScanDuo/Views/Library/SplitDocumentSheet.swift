import SwiftUI

/// Feuille de séparation d'un PDF : une page par fichier, ou plages de pages choisies.
@MainActor
struct SplitDocumentSheet: View {
    /// Façon de découper le PDF.
    enum Mode: String, CaseIterable, Identifiable {
        case everyPage
        case ranges

        var id: String { rawValue }

        var label: String {
            switch self {
            case .everyPage: return "Une page par fichier"
            case .ranges: return "Plages de pages"
            }
        }
    }

    let document: LibraryDocument
    /// Passée explicitement pour ne pas dépendre de l'environnement de la feuille.
    let library: LibraryStore
    /// Appelé après une séparation réussie, avec les documents créés.
    let onDone: ([LibraryDocument]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .everyPage
    @State private var rangesText = ""
    @State private var pageCount = 0

    init(document: LibraryDocument, library: LibraryStore, onDone: @escaping ([LibraryDocument]) -> Void) {
        self.document = document
        self.library = library
        self.onDone = onDone
    }

    /// Plages à extraire, ou nil si la saisie n'est pas valide.
    private var resolvedRanges: [ClosedRange<Int>]? {
        guard pageCount >= 2 else { return nil }
        switch mode {
        case .everyPage:
            return (1...pageCount).map { $0...$0 }
        case .ranges:
            return PDFTools.parseRanges(rangesText, pageCount: pageCount)
        }
    }

    private var subtitle: String {
        pageCount > 0 ? "« \(document.title) » — \(pageCount) pages" : "« \(document.title) »"
    }

    private var resultSummary: String {
        if pageCount < 2 {
            return "Ce PDF ne peut pas être séparé : il est introuvable ou ne contient qu'une seule page."
        }
        guard let ranges = resolvedRanges else {
            let trimmed = rangesText.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return "Indiquez les plages de pages à extraire."
            }
            return "Saisie non valide : utilisez des numéros de page compris entre 1 et \(pageCount)."
        }
        if ranges.count == 1 {
            return "Résultat : 1 nouveau fichier PDF."
        }
        return "Résultat : \(ranges.count) nouveaux fichiers PDF."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionHeader(title: "Séparer le PDF", systemImage: "scissors", subtitle: subtitle)
            Picker("Découpage", selection: $mode) {
                ForEach(Mode.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if mode == .ranges {
                rangesEditor
            }
            Text(resultSummary)
                .font(.callout)
                .foregroundStyle(resolvedRanges == nil ? Color.orange : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text("Chaque partie est enregistrée à côté du PDF d'origine, sous un nom du type « \(document.title)_partie_01.pdf », puis ajoutée à la bibliothèque. Le document d'origine est conservé.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            buttonBar
        }
        .padding(20)
        .frame(width: 480)
        .onAppear { loadPageCount() }
    }

    private var rangesEditor: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Exemple : 1-3, 4, 5-8", text: $rangesText)
                .textFieldStyle(.roundedBorder)
                .onSubmit { perform() }
            Text("Une plage par fichier, séparées par des virgules. « 1-3, 4, 5-8 » crée trois fichiers.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttonBar: some View {
        HStack {
            Spacer()
            Button("Annuler") { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Séparer") { perform() }
                .keyboardShortcut(.defaultAction)
                .disabled(resolvedRanges == nil)
        }
    }

    private func loadPageCount() {
        if let pdf = DocumentActions.existingPDFs(of: document).first {
            pageCount = PDFTools.pageCount(of: pdf)
        } else {
            pageCount = 0
        }
    }

    private func perform() {
        guard let ranges = resolvedRanges else { return }
        // En cas d'échec, DocumentActions affiche lui-même l'erreur et renvoie une liste vide.
        let created = DocumentActions.split(document, ranges: ranges, library: library)
        guard !created.isEmpty else { return }
        dismiss()
        onDone(created)
    }
}
