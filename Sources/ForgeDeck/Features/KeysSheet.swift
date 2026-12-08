import ForgeDeckKit
import SwiftUI

/// Export this install's Keychain secrets into a passphrase-sealed keys file, or import one from another install.
struct KeysSheet: View {
    @Environment(AppModel.self) private var model
    let mode: KeysMode
    @State private var passphrase = ""
    @State private var confirm = ""
    @State private var replace = false
    @State private var error: String?
    @State private var working = false
    /// What importing would do, once the passphrase opened the file.
    @State private var preview: [(item: KeyBundle.Item, action: KeyBundle.Action)]?

    var body: some View {
        SheetPanel(width: 560) {
            switch mode {
            case .export: exportBody
            case .importFile(let url): importBody(url)
            }
        }
    }

    // MARK: Export

    @ViewBuilder private var exportBody: some View {
        let (variables, connections) = model.exportableKeys
        SheetHeader(icon: .key, title: "Export Keys",
                    message: "Seals the Keychain values of \(what(variables.count, connections.count)) into one file, encrypted with a passphrase you choose. Import it into \(Brand.name) on another Mac, or keep it as a backup. \(Brand.name) asks for Touch ID or your password before it reads them.")
        VStack(alignment: .leading, spacing: Space.md) {
            let names = variables.map(\.key) + connections.map(\.displayName)
            if !names.isEmpty {
                Text(names.prefix(12).joined(separator: ", ") + (names.count > 12 ? " and \(names.count - 12) more" : ""))
                    .kitType(.monoSmall, Ink.text2).fixedSize(horizontal: false, vertical: true)
            }
            LabeledField(label: "Passphrase", hint: "At least \(KeyBundle.minimumPassphrase) characters. A few unrelated words work well. \(Brand.name) can't recover it, so store it in your password manager, apart from the file.") {
                KitField(placeholder: "four unrelated words", text: $passphrase, icon: .key, secure: true)
            }
            LabeledField(label: "Passphrase again") {
                KitField(placeholder: "", text: $confirm, icon: .key, secure: true)
            }
            if let error { ErrorState(title: "Not exported", detail: error) }
        }
        .padding(.horizontal, Space.xl)
        SheetFooter(note: "Only names and counts go in the activity log, never values.") {
            Button("Cancel") { model.sheet = nil }.buttonStyle(.kit(.secondary)).keyboardShortcut(.cancelAction)
            Button(working ? "Exporting…" : "Export…") {
                if let problem = KeyBundle.passphraseProblem(passphrase, confirm: confirm) { error = problem; return }
                working = true
                Task {
                    let result = await model.exportKeys(passphrase: passphrase)
                    working = false
                    error = result
                    if result == nil { model.sheet = nil }
                }
            }
            .buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction)
            .disabled(working || passphrase.isEmpty || (variables.isEmpty && connections.isEmpty))
        }
    }

    // MARK: Import

    @ViewBuilder private func importBody(_ url: URL) -> some View {
        let count = (try? Data(contentsOf: url)).flatMap(KeyBundle.count)
        SheetHeader(icon: .key, title: "Import Keys",
                    message: "\(url.lastPathComponent)\(count.map { " holds \($0) key\($0 == 1 ? "" : "s")" } ?? " is not a keys file"). Each value goes into this Mac's Keychain, on the variable or connection with the same name and product. Missing ones are added.")
        VStack(alignment: .leading, spacing: Space.md) {
            LabeledField(label: "Passphrase", hint: "The one chosen when the file was exported.") {
                KitField(placeholder: "", text: $passphrase, icon: .key, secure: true)
            }
            Toggle("Replace values already set here", isOn: $replace)
                .toggleStyle(.checkbox).kitType(.label, Ink.text2)
                .onChange(of: replace) { if preview != nil { open(url) } }
            if let preview {
                VStack(alignment: .leading, spacing: Space.xs) {
                    ForEach(Array(preview.enumerated()), id: \.offset) { _, entry in
                        HStack(spacing: Space.sm) {
                            Text(entry.item.name).kitType(.monoSmall, Ink.text).lineLimit(1)
                            Spacer(minLength: Space.sm)
                            let (words, tone) = describe(entry.action)
                            Text(words).kitType(.meta, Ink.tone(tone)).lineLimit(1)
                        }
                    }
                }
                .padding(Space.md).background(Ink.panel2, in: RoundedRectangle(cornerRadius: Metric.rowRadius))
            }
            if let error { ErrorState(title: "Not imported", detail: error) }
        }
        .padding(.horizontal, Space.xl)
        SheetFooter(note: preview == nil ? "Nothing is written until you press Import." : "") {
            Button("Cancel") { model.sheet = nil }.buttonStyle(.kit(.secondary)).keyboardShortcut(.cancelAction)
            if preview == nil {
                Button("Open") { open(url) }
                    .buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction).disabled(passphrase.isEmpty || count == nil)
            } else {
                Button("Import") {
                    error = model.importKeys(url, passphrase: passphrase, replace: replace)
                    if error == nil { model.sheet = nil }
                }
                .buttonStyle(.kit(.primary)).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func what(_ secrets: Int, _ connections: Int) -> String {
        var parts: [String] = []
        if secrets > 0 || connections == 0 { parts.append("\(secrets) secret\(secrets == 1 ? "" : "s")") }
        if connections > 0 { parts.append("\(connections) connection\(connections == 1 ? "" : "s")") }
        return parts.joined(separator: " and ")
    }

    private func open(_ url: URL) {
        let result = model.previewKeys(url, passphrase: passphrase, replace: replace)
        error = result.error
        preview = result.error == nil ? result.plan : nil
    }

    private func describe(_ action: KeyBundle.Action) -> (String, Tone) {
        switch action {
        case .fill: ("Fill in", .ok)
        case .addVariable, .addConnection: ("Add", .accent)
        case .keep: ("Already set, kept", .muted)
        case .noPlace(let why): ("Skip: \(why)", .warn)
        }
    }
}
