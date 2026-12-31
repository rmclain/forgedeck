import Foundation
import ForgeDeckKit

// SiteForge runs local websites in Docker. ForgeDeck shows the site that runs a product's folder,
// and has SiteForge run a folder in place (it links to it and never moves it).

extension AppModel {
    func siteForgeClient() -> SiteForgeClient? {
        SiteForge.executable(appURL: launcher.opener.applicationURL(bundleID: SiteForge.bundleID)).map { SiteForgeClient(executable: $0) }
    }

    /// Reads SiteForge's sites. Snapshots and the self-test never run the real SiteForge.
    func refreshSiteForge() async {
        guard !Runtime.isAutomated else { return }
        guard let client = siteForgeClient() else {
            siteForgeInstalled = false
            if !siteForgeSites.isEmpty { siteForgeSites = [] }
            return
        }
        siteForgeInstalled = true
        // nil: a SiteForge too old to list its sites without passwords. Its output is dropped.
        let sites = (try? await client.sites()) ?? nil
        if siteForgeSites != (sites ?? []) { siteForgeSites = sites ?? [] }
    }

    /// Demo products never meet SiteForge, except in snapshots, which draw the card with made-up sites.
    private func siteForgeApplies(_ product: Product) -> Bool { !product.isDemo || Runtime.isSnapshot }

    func siteForgeSite(for product: Product) -> SiteForgeSite? {
        siteForgeApplies(product) ? SiteForge.site(for: product, in: siteForgeSites) : nil
    }

    /// Whether SiteForge can be asked to run this product's folder.
    func canRunInSiteForge(_ product: Product) -> Bool {
        siteForgeInstalled && siteForgeApplies(product) && product.primaryCheckout != nil && siteForgeSite(for: product) == nil
    }

    /// Has SiteForge make a site that runs the product's primary checkout where it is, then starts it.
    func runInSiteForge(_ product: Product) {
        guard !product.isDemo, let checkout = product.primaryCheckout else { return }
        guard let client = siteForgeClient() else {
            return show("Install SiteForge to run \(product.name) as a local site: \(SiteForge.homepage)", isError: true)
        }
        guard !siteForgeBusy.contains(product.id) else { return }
        siteForgeBusy.insert(product.id)
        show("SiteForge is setting up \(product.name)…")
        Task {
            defer { siteForgeBusy.remove(product.id) }
            do {
                let made = try await client.link(folder: checkout.path, name: product.name)
                guard made.ok, let site = made.site else {
                    record("siteforge.link", product: product, detail: "checkout=\(checkout.name)", outcome: "failed")
                    return show(made.message, isError: true)
                }
                record("siteforge.link", product: product, detail: "site=\(site.id) checkout=\(checkout.name)")
                await refreshSiteForge()
                await startNow(site, product: product, client: client)
            } catch {
                show(String(describing: error), isError: true)
            }
        }
    }

    /// Starts the product's SiteForge site and waits until it is up.
    func startSite(_ product: Product) {
        guard !product.isDemo, let site = siteForgeSite(for: product), let client = siteForgeClient(), !siteForgeBusy.contains(product.id) else { return }
        siteForgeBusy.insert(product.id)
        Task {
            defer { siteForgeBusy.remove(product.id) }
            await startNow(site, product: product, client: client)
        }
    }

    private func startNow(_ site: SiteForgeSite, product: Product, client: SiteForgeClient) async {
        show("Starting \(site.name) in SiteForge. The first start downloads images and installs the app, which can take minutes…")
        do {
            let started = try await client.start(site.id)
            record("siteforge.start", product: product, detail: "site=\(site.id)", outcome: started.ok ? "ok" : "failed")
            await refreshSiteForge()
            show(started.ok ? "\(site.name) is running at \(site.url)" : started.message, isError: !started.ok)
        } catch {
            show(String(describing: error), isError: true)
        }
    }

    func openSite(_ product: Product) {
        guard !product.isDemo, let site = siteForgeSite(for: product) else { return }
        do {
            openLink(try URLPolicy.validate(site.url).absoluteString)
        } catch {
            show("\(site.url): \(error)", isError: true)
        }
    }

    func openSiteForge() {
        guard let app = launcher.opener.applicationURL(bundleID: SiteForge.bundleID) else {
            return openLink(SiteForge.homepage)
        }
        Task {
            do { try await launcher.opener.open([], withApplicationAt: app) } catch { show("SiteForge did not open: \(error.localizedDescription)", isError: true) }
        }
    }
}
