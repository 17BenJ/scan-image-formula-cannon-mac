import AppKit

/// Boîtes de dialogue standard de macOS (alertes, confirmations, saisie d'un nom, choix de dossier).
@MainActor
enum Dialogs {
    static func error(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    static func info(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// Demande une confirmation. Renvoie true si l'utilisateur confirme.
    static func confirm(_ title: String, _ message: String, confirmTitle: String,
                        cancelTitle: String = "Annuler", destructive: Bool = false) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = destructive ? .critical : .informational
        alert.messageText = title
        alert.informativeText = message
        let confirmButton = alert.addButton(withTitle: confirmTitle)
        if destructive { confirmButton.hasDestructiveAction = true }
        alert.addButton(withTitle: cancelTitle)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Demande la saisie d'un texte (nom de dossier, nouveau titre…). Renvoie nil si l'utilisateur annule.
    static func prompt(_ title: String, _ message: String, defaultValue: String = "",
                       confirmTitle: String = "OK") -> String? {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = defaultValue
        field.lineBreakMode = .byTruncatingTail
        alert.accessoryView = field
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: "Annuler")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let value = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Fait choisir un dossier. Renvoie nil si l'utilisateur annule.
    static func chooseFolder(title: String, startingAt path: String? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "Choisir"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let path {
            // Remonte au premier dossier existant.
            var url = URL(fileURLWithPath: path, isDirectory: true)
            while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
                url.deleteLastPathComponent()
            }
            panel.directoryURL = url
        }
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Fait choisir un ou plusieurs fichiers PDF.
    static func choosePDFs(title: String) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.prompt = "Importer"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.pdf]
        return panel.runModal() == .OK ? panel.urls : []
    }
}
