import SwiftUI
import AppKit

/// Fenêtre unique de réglages du scanner, en trois colonnes visibles simultanément :
/// à gauche l'entrée (numérisation), au centre la sortie PDF, à droite la sortie JPG.
/// Chaque modification est mémorisée immédiatement.
@MainActor
struct ScanSettingsView: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var scanner: ScannerManager

    /// Noms du prochain document, recalculés à chaque changement de réglage.
    @State private var nextNaming = DocumentNaming(title: "", jpgBaseName: "")
    /// Noms des deux premières images du prochain document (aperçu).
    @State private var nextJPGNames: [String] = []
    @State private var showDiagnostic = false
    @State private var diagnosticText = ""
    @State private var diagnosticRunning = false

    /// Réglages dont dépendent les prochains noms de fichiers.
    private struct NamingKey: Equatable {
        var pdf: PDFSettings
        var jpg: JPGSettings
    }

    private var namingKey: NamingKey {
        NamingKey(pdf: settings.pdf, jpg: settings.jpg)
    }

    private var noOutputEnabled: Bool {
        !settings.pdf.enabled && !settings.jpg.enabled
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                InputColumn(onDiagnose: runDiagnostic, diagnosticRunning: diagnosticRunning)
                PDFColumn(nextDocumentName: nextNaming.title, onCounterReset: refreshNextName)
                JPGColumn(nextNaming: nextNaming, nextFileNames: nextJPGNames)
            }
            .padding(14)

            Divider()
            footer
        }
        .frame(minWidth: 1040, minHeight: 640)
        .background(Theme.windowBackground)
        .overlay { ScanProgressOverlay() }
        .onAppear(perform: refreshNextName)
        .onChange(of: namingKey) { _ in refreshNextName() }
        .onChange(of: appState.lastSavedDocumentID) { _ in refreshNextName() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            refreshNextName()
        }
        .sheet(isPresented: $showDiagnostic) {
            DiagnosticSheet(text: diagnosticText)
        }
    }

    // MARK: - Pied de fenêtre

    private var footer: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 3) {
                Toggle(isOn: $settings.editAfterScan) {
                    Text("Édition après numérisation")
                        .font(.body.weight(.semibold))
                }
                .toggleStyle(.switch)
                Text(settings.editAfterScan
                     ? "Activée et mémorisée : la fenêtre de prévisualisation s'ouvre après chaque numérisation."
                     : "Désactivée : le PDF et les JPG sont enregistrés directement après la numérisation.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            VStack(alignment: .trailing, spacing: 3) {
                if noOutputEnabled {
                    Label("Activez au moins une sortie : PDF ou JPG.", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.orange)
                } else {
                    Text("Prochain document")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(nextFilesSummary)
                        .font(.callout.monospaced())
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: 420, alignment: .trailing)

            Button {
                appState.startScan()
            } label: {
                Label("Numériser", systemImage: "scanner")
                    .frame(minWidth: 120)
            }
            .controlSize(.large)
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(appState.isBusy || noOutputEnabled || appState.selectedDevice == nil)
            .help(appState.selectedDevice == nil
                  ? "Aucun scanner disponible : consultez l'état du scanner dans la colonne de gauche"
                  : "Numérise les feuilles placées dans le chargeur")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var nextFilesSummary: String {
        guard !nextNaming.title.isEmpty else { return "" }
        var parts: [String] = []
        if settings.pdf.enabled {
            parts.append(settings.pdf.multipage
                ? FileNaming.pdfFileName(title: nextNaming.title)
                : (FileNaming.pageFileNames(base: nextNaming.title, count: 1, numbering: settings.jpg.pageNumbering,
                                            fileExtension: "pdf", existingIn: settings.pdf.folderURL).first ?? ""))
        }
        if settings.jpg.enabled, let first = nextJPGNames.first {
            parts.append(first + "…")
        }
        return parts.joined(separator: "  +  ")
    }

    /// Recalcule les noms du prochain document d'après les réglages et les fichiers déjà présents.
    private func refreshNextName() {
        let naming = settings.nextNaming()
        nextNaming = naming
        let folder = settings.jpg.subfolderPerDocument
            ? settings.jpg.folderURL.appendingPathComponent(FileNaming.sanitize(naming.jpgBaseName), isDirectory: true)
            : settings.jpg.folderURL
        nextJPGNames = FileNaming.pageFileNames(base: naming.jpgBaseName, count: 2,
                                                numbering: settings.jpg.pageNumbering,
                                                fileExtension: "jpg", existingIn: folder)
    }

    // MARK: - Diagnostic

    private func runDiagnostic() {
        guard !diagnosticRunning, !appState.isBusy else { return }
        diagnosticRunning = true
        Task {
            let report = await scanner.diagnosticReport(for: appState.selectedDevice)
            diagnosticText = report
            diagnosticRunning = false
            showDiagnostic = true
        }
    }
}

// MARK: - Colonne de gauche : entrée

@MainActor
private struct InputColumn: View {
    @EnvironmentObject var appState: AppState
    @EnvironmentObject var settings: SettingsStore
    @EnvironmentObject var scanner: ScannerManager

    let onDiagnose: () -> Void
    let diagnosticRunning: Bool

    private var scannerSelection: Binding<String> {
        Binding(
            get: { appState.selectedDevice?.id ?? "" },
            set: { settings.input.scannerID = $0.isEmpty ? nil : $0 }
        )
    }

    var body: some View {
        SettingsColumn(title: "Entrée", subtitle: "Numérisation", systemImage: "scanner") {
            SettingRow(label: "Scanner") {
                HStack(spacing: 6) {
                    Picker("Scanner", selection: scannerSelection) {
                        if scanner.devices.isEmpty {
                            Text("Aucun scanner disponible").tag("")
                        }
                        ForEach(scanner.devices) { device in
                            Text("\(device.name) — \(device.kindLabel)").tag(device.id)
                        }
                    }
                    .labelsHidden()
                    .disabled(scanner.devices.isEmpty)

                    Button {
                        Task { await scanner.refreshDevices() }
                    } label: {
                        if scanner.isRefreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(scanner.isRefreshing || appState.isBusy)
                    .help("Actualiser la liste des scanners")
                }
            }

            ScannerChecklist()

            Button(action: onDiagnose) {
                if diagnosticRunning {
                    Label("Diagnostic en cours…", systemImage: "stethoscope")
                } else {
                    Label("Diagnostic du scanner…", systemImage: "stethoscope")
                }
            }
            .disabled(diagnosticRunning || appState.isBusy)
            .help("Interroge le pilote du scanner et affiche un rapport détaillé")

            Divider()

            ScannerButtonRow(button: scanner.button)

            Divider()

            scanOptions
            blankPageOptions
        }
    }

    @ViewBuilder
    private var scanOptions: some View {
        Toggle("Recto verso", isOn: $settings.input.duplex)
            .toggleStyle(.switch)
            .help("Numérise les deux faces de chaque feuille en un seul passage")

        SettingRow(label: "Format du papier") {
            Picker("Format du papier", selection: $settings.input.paperSize) {
                ForEach(PaperSize.allCases) { size in
                    Text(size.label).tag(size)
                }
            }
            .labelsHidden()
        }

        SettingRow(label: "Résolution") {
            Picker("Résolution", selection: $settings.input.dpi) {
                ForEach(InputSettings.dpiChoices, id: \.self) { dpi in
                    Text("\(dpi) ppp").tag(dpi)
                }
            }
            .labelsHidden()
        }

        SettingRow(label: "Mode couleur") {
            Picker("Mode couleur", selection: $settings.input.colorMode) {
                ForEach(ColorMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            .labelsHidden()
        }

        SettingRow(label: "Luminosité") {
            ValueSlider(value: $settings.input.brightness, range: -100...100, neutral: 0) { signed($0) }
        }

        SettingRow(label: "Contraste") {
            ValueSlider(value: $settings.input.contrast, range: -100...100, neutral: 0) { signed($0) }
        }

        Toggle("Redressement automatique", isOn: $settings.input.autoDeskew)
            .toggleStyle(.switch)
            .help("Demande au pilote du scanner de redresser les feuilles passées de travers")

        Divider()

        VStack(alignment: .leading, spacing: 4) {
            Toggle("Fenêtre de réglages du pilote Canon", isOn: $settings.input.showDriverUI)
                .toggleStyle(.switch)
            Text(settings.input.showDriverUI
                 ? "À chaque numérisation, la fenêtre du pilote Canon s'ouvre : choisissez-y vos réglages (recto verso, format…) puis lancez la numérisation depuis cette fenêtre. Les pages reviennent ensuite dans ScanDuo."
                 : "Désactivée : ScanDuo règle lui-même le scanner. Activez-la si le pilote n'applique pas un réglage (recto verso, par exemple).")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var blankPageOptions: some View {
        Divider()

        Toggle("Ignorer les pages blanches", isOn: $settings.input.skipBlankPages)
            .toggleStyle(.switch)

        SettingRow(label: "Sensibilité de la détection",
                   help: "Faible : seules les pages parfaitement vides sont ignorées. Élevée : les pages presque vides (traces, transparence du verso) le sont aussi.") {
            ValueSlider(value: $settings.input.blankSensitivity, range: 0...100) { "\(Int($0.rounded())) %" }
                .disabled(!settings.input.skipBlankPages)
        }
    }

    private func signed(_ value: Double) -> String {
        let rounded = Int(value.rounded())
        return rounded > 0 ? "+\(rounded)" : "\(rounded)"
    }
}

/// Option « bouton Start du scanner » et état de l'écoute.
@MainActor
private struct ScannerButtonRow: View {
    @EnvironmentObject var settings: SettingsStore
    @ObservedObject var button: ScannerButtonWatcher

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Numériser avec le bouton Start du scanner", isOn: $settings.input.startWithScannerButton)
                .toggleStyle(.switch)
                .help("Un appui sur le bouton Start du scanner lance la numérisation avec les réglages de cette fenêtre, comme le bouton « Numériser »")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: statusIcon)
                    .foregroundStyle(statusColor)
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var statusIcon: String {
        switch button.state {
        case .listening: return "dot.radiowaves.left.and.right"
        case .unavailable: return "exclamationmark.triangle.fill"
        case .disabled: return "minus.circle"
        default: return "hourglass"
        }
    }

    private var statusColor: Color {
        switch button.state {
        case .listening: return .green
        case .unavailable: return .orange
        default: return .secondary
        }
    }

    private var statusText: String {
        switch button.state {
        case .disabled:
            return "Désactivé : le bouton Start du scanner est sans effet dans ScanDuo."
        case .waitingForScanner:
            return "En attente : le scanner n'est pas branché ou pas allumé."
        case .starting:
            return "Connexion au panneau de commande du scanner…"
        case .paused:
            return "Écoute suspendue pendant que le scanner travaille."
        case .listening:
            let presses = button.pressCount
            return presses == 0
                ? "À l'écoute : placez vos feuilles puis appuyez sur Start, ScanDuo numérise avec ces réglages."
                : "À l'écoute — \(presses) appui\(presses > 1 ? "s" : "") reçu\(presses > 1 ? "s" : "") depuis le lancement."
        case .unavailable(let reason):
            return reason
        }
    }
}

/// Liste de contrôle : tout ce qu'il faut pour que le Canon DR-C225 II soit utilisable.
@MainActor
private struct ScannerChecklist: View {
    @EnvironmentObject var scanner: ScannerManager

    private static let canonDownloadPage = "https://asia.canon/en/support/0100992131"
    private static let rosettaCommand = "softwareupdate --install-rosetta --agree-to-license"

    var body: some View {
        let environment = scanner.environment
        let twainSource = scanner.devices.first { $0.kind == .twain }

        VStack(alignment: .leading, spacing: 7) {
            row(ok: environment.canonScannerConnected,
                text: environment.canonScannerConnected
                    ? "Scanner branché en USB\(environment.connectedScannerName.map { " (\($0))" } ?? "")"
                    : "Scanner Canon non détecté en USB — branchez-le et ouvrez son bac")

            row(ok: environment.canonDriverInstalled,
                text: environment.canonDriverInstalled
                    ? "Pilote TWAIN Canon installé"
                    : "Pilote TWAIN Canon absent")
            if !environment.canonDriverInstalled {
                Button("Ouvrir la page de téléchargement Canon") {
                    if let url = URL(string: Self.canonDownloadPage) {
                        NSWorkspace.shared.open(url)
                    }
                }
                .buttonStyle(.link)
                .padding(.leading, 26)
                .help("Téléchargez « TWAIN Driver for Mac » (DR-C225 / DR-C225 II), installez-le puis redémarrez le Mac")
            }

            if environment.isAppleSilicon {
                row(ok: environment.rosettaAvailable,
                    text: environment.rosettaAvailable
                        ? "Rosetta 2 installé (le pilote Canon est un logiciel Intel)"
                        : "Rosetta 2 absent — nécessaire au pilote Canon (logiciel Intel)")
                if !environment.rosettaAvailable {
                    Button("Copier la commande d'installation pour le Terminal") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.rosettaCommand, forType: .string)
                    }
                    .buttonStyle(.link)
                    .padding(.leading, 26)
                    .help(Self.rosettaCommand)
                }
            }

            row(ok: environment.bridgePresent,
                text: environment.bridgePresent
                    ? "Module TWAIN de ScanDuo présent"
                    : "Module TWAIN de ScanDuo introuvable — réinstallez l'application")

            row(ok: twainSource != nil,
                text: twainSource.map { "Pilote reconnu : « \($0.name) »" }
                    ?? "Aucun pilote TWAIN reconnu pour l'instant")
        }
        .font(.callout)
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.045)))
    }

    private func row(ok: Bool, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            StatusDot(isOK: ok)
                .frame(width: 18)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Colonne centrale : sortie PDF

@MainActor
private struct PDFColumn: View {
    @EnvironmentObject var settings: SettingsStore

    let nextDocumentName: String
    let onCounterReset: () -> Void

    var body: some View {
        SettingsColumn(title: "Sortie PDF", subtitle: "Document", systemImage: "doc.richtext") {
            Toggle("Générer un PDF", isOn: $settings.pdf.enabled)
                .toggleStyle(.switch)
                .font(.body.weight(.medium))

            Group {
                SettingRow(label: "Mode") {
                    Picker("Mode", selection: $settings.pdf.multipage) {
                        Text("Un PDF multipage").tag(true)
                        Text("Un PDF par page").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }

                SettingRow(label: "Compression") {
                    Picker("Compression", selection: $settings.pdf.compression) {
                        ForEach(PDFCompression.allCases) { compression in
                            Text(compression.label).tag(compression)
                        }
                    }
                    .labelsHidden()
                }

                SettingRow(label: "Qualité",
                           help: settings.pdf.compression == .jpeg
                               ? "Qualité des images intégrées au PDF. 75 % convient à la plupart des documents."
                               : "Sans objet : la compression sans perte conserve l'image d'origine.") {
                    ValueSlider(value: $settings.pdf.quality, range: 10...100) { "\(Int($0.rounded())) %" }
                        .disabled(settings.pdf.compression != .jpeg)
                }

                SettingRow(label: "Résolution du PDF") {
                    Picker("Résolution du PDF", selection: $settings.pdf.maxDPI) {
                        ForEach(PDFSettings.dpiChoices, id: \.self) { dpi in
                            Text(dpi == 0 ? "Identique à la numérisation" : "Limitée à \(dpi) ppp").tag(dpi)
                        }
                    }
                    .labelsHidden()
                }

                Divider()

                Toggle("Reconnaissance de texte (OCR)", isOn: $settings.pdf.ocrEnabled)
                    .toggleStyle(.switch)
                    .help("Rend le PDF interrogeable : le texte reconnu peut être recherché, sélectionné et copié")

                SettingRow(label: "Langue du document") {
                    Picker("Langue du document", selection: $settings.pdf.ocrLanguage) {
                        ForEach(OCRLanguage.allCases) { language in
                            Text(language.label).tag(language)
                        }
                    }
                    .labelsHidden()
                    .disabled(!settings.pdf.ocrEnabled)
                }

                Divider()

                SettingRow(label: "Nom du fichier") {
                    TextField("Document", text: $settings.pdf.baseName)
                        .textFieldStyle(.roundedBorder)

                    Toggle("Ajouter un numéro de document", isOn: $settings.pdf.addNumber)
                        .help("Activé : un numéro qui augmente à chaque document est ajouté après le nom. Désactivé : le nom est utilisé tel quel.")

                    if settings.pdf.addNumber {
                        HStack(spacing: 8) {
                            Text("Séparateur")
                                .foregroundStyle(.secondary)
                            TextField("_", text: $settings.pdf.numberSeparator)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 70)
                            Stepper(value: $settings.pdf.numberDigits, in: 1...6) {
                                Text("\(settings.pdf.numberDigits) chiffre\(settings.pdf.numberDigits > 1 ? "s" : "")")
                            }
                        }
                    }

                    HStack(spacing: 6) {
                        Text("Prochain fichier :")
                            .foregroundStyle(.secondary)
                        Text(FileNaming.pdfFileName(title: nextDocumentName))
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.callout)

                    if settings.pdf.addNumber {
                        Button("Reprendre la numérotation d'après les fichiers présents") {
                            let confirmed = Dialogs.confirm(
                                "Reprendre la numérotation ?",
                                "Le numéro mémorisé pour « \(settings.pdf.baseName) » sera oublié. Le prochain numéro suivra le plus grand numéro encore présent dans les dossiers de destination ; aucun fichier existant ne sera écrasé.",
                                confirmTitle: "Reprendre la numérotation"
                            )
                            if confirmed {
                                settings.resetCounter(base: settings.pdf.baseName)
                                onCounterReset()
                            }
                        }
                        .buttonStyle(.link)
                        .font(.caption)
                    } else {
                        Text("Sans numéro, le nom est utilisé tel quel. Si un fichier porte déjà ce nom, ScanDuo vous demande d'en choisir un autre : rien n'est jamais écrasé.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                FolderRow(label: "Dossier de destination", path: $settings.pdf.folderPath,
                          panelTitle: "Dossier de destination des PDF")
            }
            .disabled(!settings.pdf.enabled)
        }
    }
}

// MARK: - Colonne de droite : sortie JPG

@MainActor
private struct JPGColumn: View {
    @EnvironmentObject var settings: SettingsStore

    let nextNaming: DocumentNaming
    /// Noms des deux premières images du prochain document.
    let nextFileNames: [String]

    /// true lorsque le nom des images contient le numéro du document.
    private var nameHasDocumentNumber: Bool { nextNaming.jpgHasNumber }

    private var namingHelp: String {
        if !settings.jpg.addPageNumber {
            return "Sans numéro de page, la première image porte exactement le nom choisi. Deux fichiers ne pouvant pas porter le même nom, les pages suivantes reçoivent leur rang (2, 3…)."
        }
        if nameHasDocumentNumber {
            return "Chaque document a son propre numéro : les pages sont numérotées à partir de 1."
        }
        return "Sans numéro de document, la numérotation des pages continue après les images de même nom déjà présentes dans le dossier."
    }

    var body: some View {
        SettingsColumn(title: "Sortie JPG", subtitle: "Une image par page", systemImage: "photo.on.rectangle") {
            Toggle("Générer les images JPG", isOn: $settings.jpg.enabled)
                .toggleStyle(.switch)
                .font(.body.weight(.medium))

            Group {
                SettingRow(label: "Qualité") {
                    ValueSlider(value: $settings.jpg.quality, range: 10...100) { "\(Int($0.rounded())) %" }
                }

                SettingRow(label: "Résolution des images") {
                    Picker("Résolution des images", selection: $settings.jpg.dpi) {
                        ForEach(JPGSettings.dpiChoices, id: \.self) { dpi in
                            Text(dpi == 0 ? "Identique à la numérisation" : "\(dpi) ppp").tag(dpi)
                        }
                    }
                    .labelsHidden()
                }

                SettingRow(label: "Compression") {
                    Toggle("Encodage progressif", isOn: $settings.jpg.progressive)
                        .help("L'image s'affiche par passes successives ; les fichiers sont souvent un peu plus légers")
                    Toggle("Convertir en niveaux de gris", isOn: $settings.jpg.grayscale)
                        .help("Produit des JPG en niveaux de gris, même si la numérisation est en couleur")
                }

                Divider()

                SettingRow(label: "Nom des images") {
                    Picker("Nom des images", selection: $settings.jpg.sameNameAsDocument) {
                        Text("Même nom que le PDF").tag(true)
                        Text("Nom personnalisé").tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()

                    if !settings.jpg.sameNameAsDocument {
                        TextField("Image", text: $settings.jpg.baseName)
                            .textFieldStyle(.roundedBorder)
                        Toggle("Ajouter le numéro du document", isOn: $settings.jpg.addDocumentNumber)
                            .help("Ajoute après le nom le même numéro que celui du document, au format réglé dans la colonne PDF")
                    }
                }

                SettingRow(label: "Numéro de page", help: namingHelp) {
                    Toggle("Ajouter un numéro de page", isOn: $settings.jpg.addPageNumber)
                    if settings.jpg.addPageNumber {
                        HStack(spacing: 8) {
                            Text("Séparateur")
                                .foregroundStyle(.secondary)
                            TextField("aucun", text: $settings.jpg.pageSeparator)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 110)
                            Stepper(value: $settings.jpg.pageDigits, in: 1...6) {
                                Text("\(settings.jpg.pageDigits) chiffre\(settings.jpg.pageDigits > 1 ? "s" : "")")
                            }
                        }
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Prochaines images :")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        ForEach(nextFileNames, id: \.self) { name in
                            Text(name)
                        }
                    }
                    .font(.callout.monospaced())
                    .lineLimit(1)
                    .truncationMode(.middle)
                }

                Divider()

                FolderRow(label: "Dossier de destination", path: $settings.jpg.folderPath,
                          panelTitle: "Dossier de destination des JPG")

                Toggle("Un sous-dossier par document", isOn: $settings.jpg.subfolderPerDocument)
                    .help("Range les images de chaque document dans un sous-dossier portant son nom")
            }
            .disabled(!settings.jpg.enabled)
        }
    }
}

// MARK: - Éléments partagés des colonnes

/// Colonne de réglages : en-tête fixe et contenu défilant.
private struct SettingsColumn<Content: View>: View {
    let title: String
    let subtitle: String
    let systemImage: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeader(title: title, systemImage: systemImage, subtitle: subtitle)
                .padding(.horizontal, Theme.cardPadding)
                .padding(.top, 14)
                .padding(.bottom, 10)
            Divider()
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 13) {
                    content()
                }
                .padding(Theme.cardPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                .fill(Theme.cardBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                .strokeBorder(Theme.separator.opacity(0.6), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
    }
}

/// Curseur accompagné de sa valeur et, si une valeur neutre existe, d'un bouton pour y revenir.
struct ValueSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var neutral: Double?
    let format: (Double) -> String

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: $value, in: range, step: 1)
            Text(format(value))
                .font(.callout.monospacedDigit())
                .frame(width: 50, alignment: .trailing)
            if let neutral {
                Button {
                    value = neutral
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                }
                .buttonStyle(.borderless)
                .disabled(value == neutral)
                .help("Revenir à la valeur neutre")
            }
        }
    }
}

/// Choix d'un dossier de destination.
@MainActor
private struct FolderRow: View {
    let label: String
    @Binding var path: String
    let panelTitle: String

    var body: some View {
        SettingRow(label: label) {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(Color.accentColor)
                Text(displayPath)
                    .font(.callout)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .help(path)
                Spacer(minLength: 0)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.045)))

            HStack(spacing: 8) {
                Button("Choisir…") {
                    if let url = Dialogs.chooseFolder(title: panelTitle, startingAt: path) {
                        path = url.path
                    }
                }
                Button("Afficher dans le Finder") {
                    let url = URL(fileURLWithPath: path, isDirectory: true)
                    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
    }

    /// Chemin abrégé : « ~/Documents/ScanDuo/PDF ».
    private var displayPath: String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

// MARK: - Rapport de diagnostic

@MainActor
private struct DiagnosticSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Diagnostic du scanner", systemImage: "stethoscope",
                          subtitle: "Ce rapport décrit l'installation et les capacités annoncées par le pilote.")
            ScrollView([.vertical, .horizontal]) {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.045)))

            HStack {
                Button(copied ? "Copié" : "Copier le rapport") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = true
                }
                Button("Enregistrer…") {
                    save()
                }
                Spacer()
                Button("Fermer") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 760, height: 560)
    }

    private func save() {
        let panel = NSSavePanel()
        panel.title = "Enregistrer le rapport de diagnostic"
        panel.nameFieldStringValue = "Diagnostic ScanDuo.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            Dialogs.error("Rapport non enregistré", error.localizedDescription)
        }
    }
}
