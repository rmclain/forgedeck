import SwiftUI
import ForgeDeckKit

/// The SiteForge site that runs the product's folder, or the offer to run it there.
struct SiteForgeCard: View {
    @Environment(AppModel.self) private var model
    let product: Product

    var body: some View {
        let site = model.siteForgeSite(for: product)
        let busy = model.siteForgeBusy.contains(product.id)
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "Local Site", subtitle: site.map { $0.runsInPlace ? "SiteForge runs this folder in place" : "SiteForge runs a clone of its repository" } ?? "Run it in SiteForge") {
                Button("SiteForge") { model.openSiteForge() }.buttonStyle(.kit(.link)).help("Open SiteForge")
            }
            .padding(Space.lg)
            VStack(alignment: .leading, spacing: Space.sm) {
                if let site {
                    HStack(spacing: Space.sm) {
                        StatusPill(busy ? "Starting" : site.isRunning ? "Running" : "Stopped", tone: busy ? .accent : site.isRunning ? .ok : .muted)
                        Text(site.url).kitType(.mono).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer(minLength: Space.sm)
                        if !site.isRunning {
                            Button(busy ? "Starting…" : "Start") { model.startSite(product) }.buttonStyle(.kit(.secondary, compact: true)).disabled(busy)
                        }
                        Button("Open Site") { model.openSite(product) }.buttonStyle(.kit(.secondary, compact: true)).disabled(!site.isRunning)
                    }
                    KeyValueRow(key: "Stack", value: site.stack)
                    KeyValueRow(key: "Code", value: abbreviate(site.codeFolder), mono: true)
                } else if let checkout = product.primaryCheckout {
                    Text("SiteForge links to \(abbreviate(checkout.path)) and runs it in Docker with HTTPS on a .localhost address. Nothing is moved or copied; the containers install packages in the folder itself.")
                        .kitType(.label, Ink.text2).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button(busy ? "Setting Up…" : "Run in SiteForge") { model.runInSiteForge(product) }
                            .buttonStyle(.kit(.secondary)).disabled(busy)
                    }
                }
            }
            .padding(.horizontal, Space.lg).padding(.bottom, Space.lg)
        }
        .card()
    }
}
