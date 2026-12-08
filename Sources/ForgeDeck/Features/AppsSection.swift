import AppKit
import ForgeDeckKit
import SwiftUI

extension AppModel {
    /// Installs an app with its Homebrew cask in a terminal, where a cask that needs the Mac password can ask for it.
    /// An app without a cask opens its download page.
    func installApp(_ app: MCPApp) {
        guard let command = app.installCommand else {
            if let page = app.download ?? Optional(app.homepage) { openLink(page) }
            record("app.download", detail: "app=\(app.id)")
            return show("\(app.name)'s download page is open. Press Check Again in the Toolbox after installing it.")
        }
        guard Homebrew.isInstalled, let brew = ExecutableLocator.find("brew") else { return installHomebrew() }
        guard let launch = TerminalLaunch.command([brew.path] + command.dropFirst(), kind: .command, title: "Install \(app.name)", in: NSHomeDirectory()) else { return }
        let session = terminals.open(launch, productID: nil, checkoutID: nil)
        installingTools.insert(app.id)
        session.onExit = { _ in
            self.installingTools.remove(app.id)
            self.toolsVersion += 1
            self.show(self.installedApps.contains(app.id)
                      ? "\(app.name) is installed." + (app.server == nil ? "" : " Its MCP server is offered in the MCP tab of the products it fits.")
                      : "\(app.name) did not install. The terminal shows why.", isError: !self.installedApps.contains(app.id))
        }
        record("app.install", detail: "app=\(app.id) cask=\(app.cask ?? "")")
        show("Installing \(app.name) in a terminal. Homebrew may ask for your Mac password.")
    }

    /// Runs an app's one-time MCP setup (an add-on install) in a terminal.
    func setUpAppMCP(_ app: MCPApp) {
        guard let command = app.setupCommand, let program = command.first else { return }
        guard ExecutableLocator.find(program) != nil else {
            return show("\(app.name)'s MCP setup needs \(program). Install uv under Agent essentials first.", isError: true)
        }
        guard let launch = TerminalLaunch.command(command, kind: .command, title: "\(app.name) MCP setup", in: NSHomeDirectory()) else { return }
        _ = terminals.open(launch, productID: nil, checkoutID: nil)
        record("app.mcp.setup", detail: "app=\(app.id)")
        if let setup = app.setup { show(setup) }
    }

    func openApp(_ app: MCPApp) {
        guard let path = MCPApps.location(app) else { return }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: NSWorkspace.OpenConfiguration())
    }

    /// For each app, the products here it would help, from their folders and stack. Demo products are left out.
    func appFits() -> [String: [String]] {
        let products = portfolio.products.filter { !$0.isDemo }
        if let cached = appFitsCache, cached.products == products { return cached.fits }
        var fits: [String: [String]] = [:]
        for product in products {
            let signals = MCPSuggestions.signals(folders: product.checkouts.map(\.path), stack: product.stack + product.tags)
            for app in MCPApps.catalog where MCPApps.fits(app, signals) && !app.fits.contains(.any) {
                fits[app.id, default: []].append(product.name)
            }
        }
        appFitsCache = (products, fits)
        return fits
    }
}

/// Apps that agents drive through MCP, or that host agents: what is installed, what fits the products here, and a
/// one-click install.
struct AppsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let _ = model.toolsVersion
        let installed = model.installedApps
        let fits = model.appFits()
        // Apps that fit a product here and are missing come first, then the rest in catalog order.
        let ordered = MCPApps.catalog.enumerated().sorted { a, b in
            let ra = rank(a.element, installed: installed, fits: fits), rb = rank(b.element, installed: installed, fits: fits)
            return ra != rb ? ra < rb : a.offset < b.offset
        }.map(\.element)
        VStack(alignment: .leading, spacing: Space.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Apps for agents").kitType(.cardTitle)
                Text("Desktop apps an agent can drive through MCP, like Blender, Firefox, Figma, and Godot, and apps that run agents. Installed ones add their MCP server to the MCP tab of the products they fit. \(installed.count) of \(MCPApps.catalog.count) installed.")
                    .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: Space.md, alignment: .top)], spacing: Space.md) {
                ForEach(ordered) { app in card(app, installed: installed.contains(app.id), fitsFor: fits[app.id] ?? []) }
            }
        }
    }

    private func rank(_ app: MCPApp, installed: Set<String>, fits: [String: [String]]) -> Int {
        if installed.contains(app.id) { return 2 }
        return fits[app.id]?.isEmpty == false ? 0 : 1
    }

    private func card(_ app: MCPApp, installed: Bool, fitsFor: [String]) -> some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(spacing: Space.sm) {
                    Text(app.name).kitType(.bodyStrong).lineLimit(1).fixedSize()
                    StatusPill(installed ? "Installed" : "Not installed", tone: installed ? .ok : .muted).fixedSize()
                    if app.server != nil { TagBadge("MCP", tone: .accent).fixedSize() }
                    Spacer(minLength: Space.xs)
                    IconButton(.external, label: "Open \(app.homepage)") { model.openLink(app.homepage) }
                }
                Text(app.summary).kitType(.label, Ink.text).fixedSize(horizontal: false, vertical: true)
                if !installed, !fitsFor.isEmpty {
                    Text("Suggested for \(fitsFor.prefix(3).joined(separator: ", "))\(fitsFor.count > 3 ? " and \(fitsFor.count - 3) more" : "")")
                        .kitType(.meta, Ink.accent).fixedSize(horizontal: false, vertical: true)
                }
                if let server = app.server {
                    Text("\(app.category.title) · MCP server: \(server.title)").kitType(.meta, Ink.text3).lineLimit(1)
                        .help("\(server.why). Runs \(server.target)")
                } else {
                    Text(app.category.title).kitType(.meta, Ink.text3)
                }
                if installed, let setup = app.setup {
                    Text(setup).kitType(.meta, Ink.text2).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Space.xs) {
                    if installed {
                        Button("Open") { model.openApp(app) }.buttonStyle(.kit(.secondary, compact: true))
                        if app.setupCommand != nil {
                            Button("Set Up MCP") { model.setUpAppMCP(app) }.buttonStyle(.kit(.secondary, compact: true))
                                .help(ShellQuote.join(app.setupCommand ?? []) + ", in a terminal")
                        }
                    } else if model.installingTools.contains(app.id) {
                        HStack(spacing: Space.xs) {
                            ProgressView().controlSize(.small)
                            Text("Installing in a terminal…").kitType(.label, Ink.text2)
                        }
                        .accessibilityElement(children: .combine)
                    } else if let command = app.installCommand {
                        Button("Install with Homebrew") { model.installApp(app) }.buttonStyle(.kit(.secondary, compact: true))
                            .help(ShellQuote.join(command) + ", in a terminal")
                    } else {
                        Button("Get \(app.name)…") { model.installApp(app) }.buttonStyle(.kit(.secondary, compact: true))
                            .help("Opens \(app.download ?? app.homepage)")
                    }
                }
            }
        }
    }
}
