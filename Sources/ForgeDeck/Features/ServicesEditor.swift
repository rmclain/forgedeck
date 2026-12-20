import AppKit
import ForgeDeckKit
import SwiftUI

/// A plain text editor over a services.md file. A missing file opens with the commented samples; nothing is written
/// until Save.
struct ServicesEditor: View {
    let url: URL
    let template: String
    /// The shared file is private to this account; a project file is an ordinary file in its repository.
    let privateFile: Bool
    var height: CGFloat = 320

    @State private var text = ""
    @State private var saved = ""
    @State private var exists = false
    @State private var loadedURL: URL?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            TextEditor(text: $text)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(Space.xs)
                .frame(minHeight: height)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
            if ServicesFile.looksLikeItHoldsASecret(text) {
                Label("This looks like it holds a key or password. Write the key's name here and store its value in Secrets; agents see it masked.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Text(status).foregroundStyle(.secondary).font(.callout)
                Spacer()
                if exists { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) } }
                Button("Revert") { text = saved }.disabled(text == saved)
                Button(exists ? "Save" : "Create File") { save() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(exists && text == saved)
            }
        }
        .onAppear(perform: load)
        .onChange(of: url) { load() }
    }

    private var status: String {
        if !exists { return "Not created yet. The samples are comments, so agents see nothing until you add an entry." }
        if text != saved { return "Unsaved changes" }
        let visible = ServicesFile.visible(text)
        return visible.isEmpty ? "Saved. Only comments so far, so agents see nothing yet." : "Saved. Agents see it from their next session."
    }

    private func load() {
        guard loadedURL != url else { return }
        loadedURL = url
        if let current = ServicesFile.read(url) {
            exists = true
            text = current
            saved = current
        } else {
            exists = false
            text = template
            saved = template
        }
        error = nil
    }

    private func save() {
        do {
            try ServicesFile.save(text, to: url, privateFile: privateFile)
            saved = text
            exists = true
            error = nil
        } catch {
            self.error = "Couldn't save \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }
}

/// The project's own services file, on its MCP tab.
struct ProjectServicesCard: View {
    let product: Product
    let checkoutPath: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "Services", subtitle: "Tools only \(product.name) uses for audio, video, images, and more, in \(ServicesFile.relativePath). Shared ones are in Settings › Services. Agents read both when a session starts.") {
                EmptyView()
            }
            .padding(Space.lg)
            ServicesEditor(url: ServicesFile.productFile(checkoutPath: checkoutPath), template: ServicesFile.projectTemplate(product),
                           privateFile: false, height: 200)
                .padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
        }
        .card()
    }
}
