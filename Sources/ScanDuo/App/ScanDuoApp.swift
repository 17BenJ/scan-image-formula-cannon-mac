import SwiftUI
import AppKit

/// Délégué de l'application : possède l'état central et gère la fermeture.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let appState = AppState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Une seule fenêtre principale : pas d'onglets de fenêtres.
        NSWindow.allowsAutomaticWindowTabbing = false
        // Démarre la détection du scanner (USB, pilotes TWAIN, scanners reconnus par macOS).
        appState.scanner.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Libère le scanner : l'écoute du bouton Start s'arrête avec l'application.
        appState.scanner.button.shutdown()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if appState.isBusy {
            Dialogs.info("Opération en cours",
                         "Une numérisation ou un enregistrement est en cours. Attendez la fin de l'opération ou annulez-la avant de quitter ScanDuo.")
            return .terminateCancel
        }
        if let session = appState.session {
            let pages = session.pages.count
            appState.windows.showEditor()
            let quit = Dialogs.confirm(
                "Quitter sans enregistrer ?",
                "Le document « \(session.title) » (\(pages) page\(pages > 1 ? "s" : "")) n'a pas été enregistré. Les pages numérisées seront perdues.",
                confirmTitle: "Quitter sans enregistrer",
                cancelTitle: "Continuer l'édition",
                destructive: true
            )
            guard quit else { return .terminateCancel }
            appState.discardSession()
        }
        appState.library.saveNow()
        return .terminateNow
    }
}

@main
struct ScanDuoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("ScanDuo", id: "main") {
            MainView()
                .injecting(appDelegate.appState)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .defaultSize(width: 1240, height: 800)
        .commands {
            AppCommands(appState: appDelegate.appState)
        }
    }
}

/// Menus de l'application.
struct AppCommands: Commands {
    let appState: AppState

    /// Exécute une action sur le fil principal (les commandes de menu y sont toujours déclenchées).
    private func run(_ work: @escaping @MainActor () -> Void) {
        Task { @MainActor in work() }
    }

    var body: some Commands {
        // Une seule fenêtre principale : « Nouvelle fenêtre » est remplacé par les commandes de numérisation.
        CommandGroup(replacing: .newItem) {
            Button("Numériser un nouveau document") {
                run { appState.startScan() }
            }
            .keyboardShortcut("n", modifiers: .command)

            Button("Importer des PDF dans la bibliothèque…") {
                run {
                    let imported = DocumentActions.importPDFs(into: nil, library: appState.library)
                    if let first = imported.first {
                        appState.reveal(documentID: first.id)
                    }
                }
            }
            .keyboardShortcut("i", modifiers: [.command, .shift])
        }

        CommandGroup(replacing: .appSettings) {
            Button("Réglages du scanner…") {
                run { appState.windows.showSettings() }
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandMenu("Scanner") {
            Button("Numériser") {
                run { appState.startScan() }
            }

            Button("Annuler la numérisation en cours") {
                run { appState.scanner.cancelScan() }
            }
            .keyboardShortcut(".", modifiers: .command)

            Divider()

            Button("Fenêtre de prévisualisation et d'édition") {
                run {
                    if appState.session != nil {
                        appState.windows.showEditor()
                    } else {
                        Dialogs.info("Aucun document en cours d'édition",
                                     "La fenêtre de prévisualisation s'ouvre automatiquement après chaque numérisation.")
                    }
                }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])

            Button("Fenêtre principale") {
                run { appState.windows.showMainWindow() }
            }
            .keyboardShortcut("0", modifiers: .command)

            Divider()

            Button("Actualiser la liste des scanners") {
                run {
                    Task { await appState.scanner.refreshDevices() }
                }
            }
        }
    }
}
