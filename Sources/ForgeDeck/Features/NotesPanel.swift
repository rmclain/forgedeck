import AppKit
import Carbon.HIToolbox
import ForgeDeckKit
import SwiftUI

// Issue Notes: a small panel that floats above every app, for writing down issues while you try a product or talk it
// through on a call. Each note becomes an item in the product's Issues list at once. It goes to the product you last
// pressed Play on (or the one you pick in the panel). ⌃⌥⌘I opens it from any app; it never takes focus from the app
// you are reviewing until you click into it.

/// A note the panel added, so it can list and undo what it added this session.
struct NoteEntry: Identifiable, Hashable {
    var id: UUID { issueID }
    var issueID: UUID
    var productID: UUID
    var title: String
    var at: Date
}

extension AppModel {
    /// Products the panel can add to: real ones, not archived.
    var notesProducts: [Product] { activeProducts.filter { !$0.isDemo } }

    /// Where notes go: the product picked or last played, else the one on screen, else the first.
    var notesProduct: Product? {
        // Snapshot mode only has demo products; it draws the panel for one.
        if let id = notesProductID, let product = product(id), !product.isDemo || Runtime.isSnapshot { return product }
        if let current = currentProduct, !current.isDemo { return current }
        return notesProducts.first
    }

    /// Opens the panel for a product (or where notes already go), with the cursor in its field.
    func openNotesPanel(for product: Product? = nil) {
        if let product, !product.isDemo { notesProductID = product.id; notesRemoteSlug = nil }
        guard notesProduct != nil || notesRemoteSlug != nil else {
            return show("Add a product first. Notes become items in a product's Issues list.", isError: true)
        }
        notesFocus += 1
        NotesPanelController.shared.show(model: self)
    }

    func toggleNotesPanel() {
        if NotesPanelController.shared.isVisible { NotesPanelController.shared.hide() } else { openNotesPanel() }
    }

    /// The remote Mac's product notes go to, when one is picked in the panel.
    var notesRemoteProduct: RemoteProduct? {
        guard remoteHost != nil, let slug = notesRemoteSlug else { return nil }
        return remoteProducts.first { $0.slug == slug } ?? RemoteProduct(slug: slug, name: slug, openIssues: 0, plans: [])
    }

    /// Adds a note as an issue of the panel's product. False when there is nothing to add.
    @discardableResult
    func addNote(_ text: String) -> Bool {
        guard let product = notesProduct, let issue = ProductIssues.make(from: text) else { return false }
        update(product.id) { $0.issues = [issue] + ($0.issues ?? []) }
        notesAdded.insert(NoteEntry(issueID: issue.id, productID: product.id, title: issue.title, at: .now), at: 0)
        record("issue.add", product: product, detail: "from=notes")
        return true
    }

    /// Takes back a note the panel added, while it is still open in the list.
    func undoNote(_ entry: NoteEntry) {
        notesAdded.removeAll { $0.id == entry.id }
        guard let product = product(entry.productID), let issue = product.issues?.first(where: { $0.id == entry.issueID }) else { return }
        update(product.id) { $0.issues?.removeAll { $0.id == issue.id } }
        record("issue.delete", product: product, detail: "from=notes")
    }

    /// Shows the panel's product's Issues tab in the main window.
    func showNotesInApp() {
        guard let product = notesProduct else { return }
        route = .product(product.id)
        productTab = .issues
        NSApp.activate()
        for window in NSApp.windows where window.canBecomeMain { window.makeKeyAndOrderFront(nil) }
    }
}

// MARK: The panel window

/// Owns the floating panel. One per app.
final class NotesPanelController: NSObject, NSWindowDelegate {
    static let shared = NotesPanelController()
    private var panel: NSPanel?
    private var hotKey: GlobalHotKey?

    var isVisible: Bool { panel?.isVisible == true }
    /// The panel's window, for the screenshot.
    var window: NSWindow? { panel }

    /// ⌃⌥⌘I from any app. Not in tests or snapshots, which must not take a key from the person's Mac.
    func registerHotKey(model: AppModel) {
        guard hotKey == nil, !Runtime.isAutomated else { return }
        hotKey = GlobalHotKey(keyCode: UInt32(kVK_ANSI_I), modifiers: UInt32(cmdKey | optionKey | controlKey)) { [weak model] in
            model?.toggleNotesPanel()
        }
    }

    func show(model: AppModel) {
        let panel = self.panel ?? make(model: model)
        self.panel = panel
        // A non-activating panel takes the keyboard without bringing ForgeDeck forward over the app being reviewed.
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    func hide() { panel?.orderOut(nil) }

    private func make(model: AppModel) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 380),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel, .utilityWindow],
                            backing: .buffered, defer: false)
        panel.title = "Issue Notes"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 300, height: 240)
        panel.delegate = self
        // The header has its own close button; the title bar's would sit on top of it.
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(type)?.isHidden = true }
        let root = NotesPanelView()
            .environment(model)
            .tint(Ink.accent)
            .focusEffectDisabled()
        panel.contentView = NSHostingView(rootView: root)
        if !panel.setFrameUsingName("IssueNotesPanel"), let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 340 - Space.xxl, y: screen.maxY - Space.xxl))
        }
        panel.setFrameAutosaveName("IssueNotesPanel")
        return panel
    }
}

/// A system-wide keyboard shortcut through Carbon's hot key API, which needs no Accessibility permission.
final class GlobalHotKey {
    private static var actions: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var handler: EventHandlerRef?
    private var ref: EventHotKeyRef?
    private let id: UInt32

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        id = Self.nextID
        Self.nextID += 1
        if Self.handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), hotKeyPressed, 1, &spec, nil, &Self.handler)
        }
        let status = RegisterEventHotKey(keyCode, modifiers, EventHotKeyID(signature: OSType(0x4644_4B59), id: id),
                                         GetApplicationEventTarget(), 0, &ref)
        guard status == noErr else { return nil }
        Self.actions[id] = action
    }

    isolated deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.actions[id] = nil
    }

    static func fire(_ id: UInt32) { actions[id]?() }
}

/// Carbon calls this on the main thread when a registered key is pressed.
private nonisolated func hotKeyPressed(_ next: EventHandlerCallRef?, _ event: EventRef?, _ data: UnsafeMutableRawPointer?) -> OSStatus {
    var key = EventHotKeyID()
    let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                   MemoryLayout<EventHotKeyID>.size, nil, &key)
    guard status == noErr else { return status }
    let id = key.id
    Task { @MainActor in GlobalHotKey.fire(id) }
    return noErr
}

// MARK: The panel's content

struct NotesPanelView: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var sending = false
    @FocusState private var focused: Bool

    var body: some View {
        if let remote = model.notesRemoteProduct { remoteBody(remote) } else { localBody }
    }

    @ViewBuilder private var localBody: some View {
        let product = model.notesProduct
        let added = model.notesAdded.filter { $0.productID == product?.id }
        VStack(alignment: .leading, spacing: 0) {
            header(product?.name)
            VStack(alignment: .leading, spacing: Space.sm) {
                TextField("What did you notice?", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(KitType.body.font)
                    .foregroundStyle(Ink.text)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit(add)
                    .padding(Space.sm)
                    .background(Ink.field, in: RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous))
                    .accessibilityLabel("New issue for \(product?.name ?? "the product")")
                HStack(spacing: Space.sm) {
                    Text("Return adds it · ⌥Return for a new line").kitType(.meta, Ink.text3)
                    Spacer(minLength: Space.sm)
                    Button("Add") { add() }
                        .buttonStyle(.kit(.primary, compact: true))
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || product == nil)
                }
            }
            .padding(Space.md)
            .hairlineBelow()
            if added.isEmpty {
                Text("Each note becomes an item in \(product.map { "\($0.name)'s" } ?? "the product's") Issues list as soon as you add it. The first line is its title.")
                    .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                    .padding(Space.md)
                Spacer(minLength: 0)
            } else {
                Text("Added (\(added.count))").kitType(.labelStrong, Ink.text2)
                    .padding(.horizontal, Space.md).padding(.top, Space.md).padding(.bottom, Space.xs)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(added) { entry in row(entry) }
                    }
                    .padding(.horizontal, Space.sm)
                }
            }
            footer(product)
        }
        .frame(minWidth: 300, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity, alignment: .top)
        .background(Ink.window)
        // The title bar is transparent and empty; the header takes its place.
        .ignoresSafeArea()
        .onAppear { focused = true; refreshRemoteIfNeeded() }
        .onChange(of: model.notesFocus) { focused = true }
    }

    /// Notes for a product on the paired Mac: each is sent at once over SSH; the other Mac lists it as it arrives.
    private func remoteBody(_ remote: RemoteProduct) -> some View {
        let host = model.remoteHost?.hostName ?? "the other Mac"
        let sent = model.remoteNotes.filter { $0.slug == remote.slug }
        return VStack(alignment: .leading, spacing: 0) {
            header("\(remote.name) · \(host)")
            VStack(alignment: .leading, spacing: Space.sm) {
                TextField("What did you notice?", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(KitType.body.font)
                    .foregroundStyle(Ink.text)
                    .lineLimit(1...6)
                    .focused($focused)
                    .onSubmit(add)
                    .padding(Space.sm)
                    .background(Ink.field, in: RoundedRectangle(cornerRadius: Metric.controlRadius, style: .continuous))
                    .accessibilityLabel("New issue for \(remote.name) on \(host)")
                HStack(spacing: Space.sm) {
                    Text(sending ? "Sending to \(host)…" : "Return sends it to \(host)").kitType(.meta, Ink.text3)
                    Spacer(minLength: Space.sm)
                    Button("Send") { add() }
                        .buttonStyle(.kit(.primary, compact: true))
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                }
            }
            .padding(Space.md)
            .hairlineBelow()
            if sent.isEmpty {
                Text("Each note becomes an item in \(remote.name)'s Issues list on \(host), the Mac that runs its plans. The first line is its title.")
                    .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                    .padding(Space.md)
                Spacer(minLength: 0)
            } else {
                Text("Sent (\(sent.count))").kitType(.labelStrong, Ink.text2)
                    .padding(.horizontal, Space.md).padding(.top, Space.md).padding(.bottom, Space.xs)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(sent) { entry in
                            HStack(spacing: Space.sm) {
                                Icon(.check, size: 11).foregroundStyle(Ink.ok)
                                Text(entry.title).kitType(.label).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                                Text(RelativeTime.compact(entry.at, now: max(model.now, entry.at))).kitType(.meta, Ink.text3)
                            }
                            .padding(.horizontal, Space.xs)
                            .frame(minHeight: Metric.rowHeight)
                        }
                    }
                    .padding(.horizontal, Space.sm)
                }
            }
            HStack(spacing: Space.sm) {
                Text("\(remote.openIssues) open on \(host)").kitType(.meta, Ink.text3).lineLimit(1)
                Spacer(minLength: Space.sm)
                Button("Remote Plans") { model.showRemotePlans() }.buttonStyle(.kit(.link))
            }
            .padding(.horizontal, Space.md)
            .frame(height: 36)
            .hairlineAbove()
        }
        .frame(minWidth: 300, maxWidth: .infinity, minHeight: 240, maxHeight: .infinity, alignment: .top)
        .background(Ink.window)
        .ignoresSafeArea()
        .onAppear { focused = true; refreshRemoteIfNeeded() }
        .onChange(of: model.notesFocus) { focused = true }
    }

    private func refreshRemoteIfNeeded() {
        guard model.remoteHost != nil, model.remoteProducts.isEmpty, !model.remoteBusy else { return }
        Task { await model.refreshRemote() }
    }

    private func header(_ title: String?) -> some View {
        HStack(spacing: Space.sm) {
            Icon(.notePad, size: 13).foregroundStyle(Ink.accent)
            Text("Notes for").kitType(.labelMedium, Ink.text2)
            Menu {
                ForEach(model.notesProducts) { item in
                    Button(item.name) { model.notesProductID = item.id; model.notesRemoteSlug = nil; model.notesFocus += 1 }
                }
                if let host = model.remoteHost {
                    Section("On \(host.hostName)") {
                        ForEach(model.remoteProducts) { item in
                            Button(item.name) { model.notesRemoteSlug = item.slug; model.notesFocus += 1 }
                        }
                        if model.remoteProducts.isEmpty { Button("Check \(host.hostName)") { Task { await model.refreshRemote() } } }
                    }
                }
            } label: {
                HStack(spacing: Space.xs) {
                    Text(title ?? "No product").kitType(.section).lineLimit(1)
                    Icon(.chevronUpDown, size: 10).foregroundStyle(Ink.text3)
                }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .fixedSize()
            .help("The product these notes go to")
            .accessibilityLabel("Product: \(title ?? "none"). Choose another")
            Spacer(minLength: 0)
            IconButton(.xmark, label: "Close (⌃⌥⌘I)", kind: .toolbar) { NotesPanelController.shared.hide() }
        }
        .padding(.leading, Space.md).padding(.trailing, Space.sm)
        .frame(height: 44)
        .hairlineBelow()
    }

    private func row(_ entry: NoteEntry) -> some View {
        HStack(spacing: Space.sm) {
            Icon(.check, size: 11).foregroundStyle(Ink.ok)
            Text(entry.title).kitType(.label).lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
            Text(RelativeTime.compact(entry.at, now: max(model.now, entry.at))).kitType(.meta, Ink.text3)
            IconButton(.trash, label: "Take back \u{201C}\(entry.title)\u{201D}", kind: .toolbar) { model.undoNote(entry) }
        }
        .padding(.horizontal, Space.xs)
        .frame(minHeight: Metric.rowHeight)
    }

    private func footer(_ product: Product?) -> some View {
        HStack(spacing: Space.sm) {
            if let product {
                let open = ProductIssues.openCount(product)
                Text("\(open) open in \(product.name)").kitType(.meta, Ink.text3).lineLimit(1)
            }
            Spacer(minLength: Space.sm)
            Button("Open Issues") { model.showNotesInApp() }.buttonStyle(.kit(.link)).disabled(product == nil)
        }
        .padding(.horizontal, Space.md)
        .frame(height: 36)
        .hairlineAbove()
    }

    private func add() {
        if let remote = model.notesRemoteProduct {
            let text = draft
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !sending else { return }
            sending = true
            Task {
                if await model.addRemoteIssue(text, slug: remote.slug) { draft = "" }
                sending = false
                focused = true
            }
            return
        }
        guard model.addNote(draft) else { return }
        draft = ""
        focused = true
    }
}
