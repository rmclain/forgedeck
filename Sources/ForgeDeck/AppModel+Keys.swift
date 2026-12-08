import AppKit
import ForgeDeckKit
import UniformTypeIdentifiers

/// What the keys sheet does: seal this install's secrets into a file, or open a file from another install.
enum KeysMode: Hashable {
    case export
    case importFile(URL)

    var id: String {
        switch self {
        case .export: "export"
        case .importFile(let url): "import-\(url.path)"
        }
    }
}

// Moving Keychain secrets between installs of ForgeDeck, sealed with a passphrase.
extension AppModel {
    var exportableKeys: (variables: [VariableDefinition], connections: [Connection]) { KeyBundle.exportable(portfolio) }

    /// Asks for the keys file to import, then opens the passphrase sheet for it.
    func chooseKeysFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: KeyBundle.fileExtension) ?? .json, .json]
        panel.message = "Choose a \(Brand.name) keys file (.\(KeyBundle.fileExtension))."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        sheet = .keys(.importFile(url))
    }

    /// Reads every Keychain secret after the person proves it's them, seals them with the passphrase, and saves the
    /// file where they choose, readable only by them. Returns an error to show, or nil when done or cancelled.
    func exportKeys(passphrase: String, to chosen: URL? = nil) async -> String? {
        if let problem = KeyBundle.passphraseProblem(passphrase) { return problem }
        let (variables, connections) = exportableKeys
        guard !variables.isEmpty || !connections.isEmpty else { return "There are no Keychain secrets to export." }
        guard let url = chosen ?? savePanel() else { return nil }
        if !Runtime.isAutomated {
            guard await DeviceOwnerAuthorizer().confirm(reason: "export \(variables.count + connections.count) secrets into a keys file") else {
                record("keys.export", detail: "count=\(variables.count + connections.count)", outcome: "denied")
                return "Authentication was cancelled. Nothing was exported."
            }
        }
        var items: [KeyBundle.Item] = []
        var unreadable: [String] = []
        for variable in variables {
            guard let credential = variable.credential, let value = try? await credentials.value(for: credential) else {
                unreadable.append(variable.key)
                continue
            }
            items.append(KeyBundle.item(variable, value: value, in: portfolio))
        }
        for connection in connections {
            guard let credential = connection.credential, let value = try? await credentials.value(for: credential) else {
                unreadable.append(connection.displayName)
                continue
            }
            items.append(KeyBundle.Item(connection: connection, value: value))
        }
        do {
            let data = try KeyBundle.seal(items, passphrase: passphrase)
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            return "Could not write the keys file: \(error)"
        }
        record("keys.export", detail: "count=\(items.count) unreadable=\(unreadable.count)")
        show("Exported \(items.count) key\(items.count == 1 ? "" : "s"), sealed with your passphrase."
             + (unreadable.isEmpty ? "" : " Left out \(unreadable.count) the Keychain wouldn't read: \(unreadable.joined(separator: ", ")).")
             + " Keep the passphrase apart from the file.")
        return nil
    }

    private func savePanel() -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(Brand.name) keys.\(KeyBundle.fileExtension)"
        panel.message = "Sealed with your passphrase. Without it the file is unreadable, and \(Brand.name) cannot recover it."
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// What importing would do, without writing anything. nil with an error when the file can't be opened.
    func previewKeys(_ url: URL, passphrase: String, replace: Bool) -> (plan: [(item: KeyBundle.Item, action: KeyBundle.Action)], error: String?) {
        do {
            let items = try KeyBundle.open(Data(contentsOf: url), passphrase: passphrase)
            return (KeyBundle.plan(items, into: portfolio, replace: replace) { keychain.exists($0.locator) }, nil)
        } catch let failure as KeyBundle.Failure {
            return ([], failure.description)
        } catch {
            return ([], "Could not read the file: \(error.localizedDescription)")
        }
    }

    /// Writes each value into this Mac's Keychain where the plan says, adding variables and connections that are missing.
    @discardableResult
    func importKeys(_ url: URL, passphrase: String, replace: Bool) -> String? {
        let preview = previewKeys(url, passphrase: passphrase, replace: replace)
        if let error = preview.error {
            record("keys.import", outcome: "failed")
            return error
        }
        var filled = 0, added = 0, kept = 0, failed: [String] = []
        var nowhere: [String] = []
        for (item, action) in preview.plan {
            do {
                switch action {
                case .fill(let credential):
                    try keychain.write(item.value, locator: credential.locator)
                    filled += 1
                case .addVariable(let variable):
                    guard let locator = variable.credential?.locator else { continue }
                    try keychain.write(item.value, locator: locator)
                    portfolio.variables.append(variable)
                    added += 1
                case .addConnection(let connection):
                    guard let locator = connection.credential?.locator else { continue }
                    try keychain.write(item.value, locator: locator)
                    portfolio.connections.append(connection)
                    added += 1
                case .keep: kept += 1
                case .noPlace(let why): nowhere.append("\(item.name) (\(why))")
                }
            } catch {
                failed.append(item.name)
            }
        }
        save()
        record("keys.import", detail: "filled=\(filled) added=\(added) kept=\(kept) skipped=\(nowhere.count) failed=\(failed.count)")
        var parts = ["Imported \(filled + added) key\(filled + added == 1 ? "" : "s")"]
        if added > 0 { parts.append("\(added) new") }
        if kept > 0 { parts.append("kept \(kept) already set here") }
        if !nowhere.isEmpty { parts.append("skipped \(nowhere.count): " + nowhere.joined(separator: "; ")) }
        if !failed.isEmpty { parts.append("the Keychain refused \(failed.joined(separator: ", "))") }
        show(parts.joined(separator: ", ") + ".", isError: !failed.isEmpty)
        return nil
    }
}
