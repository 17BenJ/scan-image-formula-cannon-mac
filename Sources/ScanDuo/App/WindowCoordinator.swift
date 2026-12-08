import AppKit
import SwiftUI

/// Gère les fenêtres secondaires : réglages du scanner (trois colonnes) et prévisualisation/édition.
///
/// Ces fenêtres sont pilotées directement par AppKit afin de pouvoir s'ouvrir automatiquement
/// depuis n'importe quel point de l'application, notamment à la fin d'une numérisation.
@MainActor
final class WindowCoordinator: NSObject, NSWindowDelegate {
    weak var appState: AppState?

    /// Fenêtre principale (créée par SwiftUI), renseignée à son apparition.
    weak var mainWindow: NSWindow?
    /// Rouvre la fenêtre principale lorsqu'elle a été fermée.
    var openMainWindow: (() -> Void)?

    private var settingsWindow: NSWindow?
    private var editorWindow: NSWindow?
    /// true pendant une fermeture programmée de l'éditeur (pas de confirmation à demander).
    private var closingEditorSilently = false

    // MARK: - Réglages du scanner

    func showSettings() {
        guard let appState else { return }
        if settingsWindow == nil {
            let view = ScanSettingsView().injecting(appState)
            let window = makeWindow(title: "Réglages du scanner", size: NSSize(width: 1180, height: 760),
                                    minSize: NSSize(width: 1040, height: 640), autosaveName: "ScanDuo.Reglages", content: view)
            settingsWindow = window
        }
        present(settingsWindow)
    }

    // MARK: - Prévisualisation et édition

    func showEditor() {
        guard let appState else { return }
        if editorWindow == nil {
            let view = EditorRootView().injecting(appState)
            let window = makeWindow(title: "Prévisualisation et édition", size: NSSize(width: 1240, height: 820),
                                    minSize: NSSize(width: 900, height: 600), autosaveName: "ScanDuo.Edition", content: view)
            editorWindow = window
        }
        present(editorWindow)
    }

    /// Ferme la fenêtre d'édition sans demander de confirmation.
    func closeEditor() {
        guard let editorWindow, editorWindow.isVisible else { return }
        closingEditorSilently = true
        editorWindow.close()
        closingEditorSilently = false
    }

    // MARK: - Fenêtre principale

    func showMainWindow() {
        if let mainWindow, mainWindow.isVisible || mainWindow.isMiniaturized {
            present(mainWindow)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            openMainWindow?()
        }
    }

    /// Fenêtre à laquelle rattacher une feuille ou une boîte de dialogue liée à l'édition.
    var editorWindowIfVisible: NSWindow? {
        guard let editorWindow, editorWindow.isVisible else { return nil }
        return editorWindow
    }

    // MARK: - Construction

    private func makeWindow<Content: View>(title: String, size: NSSize, minSize: NSSize,
                                           autosaveName: String, content: Content) -> NSWindow {
        let controller = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: controller)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(size)
        window.minSize = minSize
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        // Mémorise la taille et la position de la fenêtre d'un lancement à l'autre.
        window.setFrameAutosaveName(autosaveName)
        return window
    }

    private func present(_ window: NSWindow?) {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: - NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard sender === editorWindow, !closingEditorSilently, let appState, let session = appState.session else {
            return true
        }
        guard !appState.isBusy else {
            NSSound.beep()
            return false
        }
        let pages = session.pages.count
        let confirmed = Dialogs.confirm(
            "Fermer sans enregistrer ?",
            "Le document « \(session.title) » (\(pages) page\(pages > 1 ? "s" : "")) n'a pas été enregistré. Les pages numérisées seront perdues.",
            confirmTitle: "Fermer sans enregistrer",
            cancelTitle: "Continuer l'édition",
            destructive: true
        )
        if confirmed {
            closingEditorSilently = true
            appState.discardSession()
            closingEditorSilently = false
        }
        // discardSession ferme déjà la fenêtre.
        return false
    }
}

extension View {
    /// Fournit à une hiérarchie de vues tous les objets partagés de l'application.
    @MainActor
    func injecting(_ appState: AppState) -> some View {
        self
            .environmentObject(appState)
            .environmentObject(appState.settings)
            .environmentObject(appState.library)
            .environmentObject(appState.scanner)
    }
}
