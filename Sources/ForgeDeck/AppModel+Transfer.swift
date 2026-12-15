import ForgeDeckKit
import Foundation

// Transfer to Remote Mac. Sending: a product's right-click menu packs its code folders here and sends them with its
// record to the paired Mac (ProjectTransfer in the kit). Receiving: the paired Mac's ticket, each part's place and
// checks, and the product added once every part is in. This Mac's copy is never changed by sending.

/// A project another Mac is transferring here.
struct IncomingTransfer {
    var id: UUID
    var ticketHash: String
    var macID: UUID
    var macName: String
    var manifest: ProjectTransfer.Manifest
    /// A hidden folder beside the destinations, so moving into place is a rename on the same disk.
    var staging: URL
    /// Each folder part's final place.
    var destinations: [Int: URL]
    var received: Set<Int> = []
    var expires: Date
}

/// The transfer this Mac is sending, for the sidebar.
struct OutgoingTransfer: Equatable {
    var productID: UUID
    var productName: String
    var step: String
}

extension AppModel {
    // MARK: Sending

    /// Lists what would go, then asks to hold to confirm. Right-click a product › Transfer to <host>.
    func confirmTransfer(_ product: Product) {
        guard let link = remoteHost else { return show("Pair the Mac to transfer to first, in Settings › Remote Mac.", isError: true) }
        guard outgoingTransfer == nil else { return show("A transfer is already running. Wait for it to finish.", isError: true) }
        Task {
            let result = await Task.detached { Result { try ProjectTransfer.prepare(product) } }.value
            let prepared: ProjectTransfer.Prepared
            switch result {
            case .success(let value): prepared = value
            case .failure(let error): return show("\(error)", isError: true)
            }
            sheet = .confirm(transferConfirmation(prepared, to: link))
        }
    }

    /// What Transfer to <host> shows before the hold: where it goes, what goes, and what stays here.
    func transferConfirmation(_ prepared: ProjectTransfer.Prepared, to link: RemoteHostLink) -> ConfirmRequest {
        let product = prepared.product
        let size = ByteCountFormatter.string(fromByteCount: prepared.bytes, countStyle: .file)
        var checks: [ConfirmRequest.Check] = [
            .init(label: "To", meta: "\(link.hostName), in its projects folder", ok: true),
            .init(label: prepared.folders.count == 1 ? "Folder" : "Folders",
                  meta: prepared.folders.map { $0.scan.folder.lastPathComponent }.joined(separator: ", ") + " · \(prepared.files) files · \(size)", ok: true),
        ]
        if prepared.skippedFolders > 0 {
            checks.append(.init(label: "Build folders", meta: "Not sent: \(prepared.skippedFolders) (node_modules, …)", ok: true))
        }
        if !prepared.skippedEnvFiles.isEmpty {
            let names = prepared.skippedEnvFiles.prefix(4).joined(separator: ", ") + (prepared.skippedEnvFiles.count > 4 ? ", …" : "")
            checks.append(.init(label: ".env files", meta: "Not sent: \(names)", ok: true))
        }
        for (name, why) in prepared.leftOut { checks.append(.init(label: name, meta: "Not sent: \(why)", ok: false)) }
        return ConfirmRequest(
            title: "Transfer \(product.name) to \(link.hostName)",
            message: "Copies its code folders, with their git history and uncommitted work, and its \(Brand.name) record (plans, issues, actions, "
                + "environments) to \(link.hostName), so you can work on it there. The copy on this Mac stays as it is."
                + (prepared.leftOut.contains { $0.why == "a git worktree" } ? " A git worktree isn't sent; its branches go with the main folder." : ""),
            checks: checks,
            footnote: "Goes over SSH, checked part by part. Secret values aren't copied; you can send them after, with Touch ID. "
                + "\(link.hostName) must let this Mac \(RemoteAccess.run.title.lowercased()).",
            confirmLabel: "Hold to Transfer",
            requiresHold: true,
            icon: .laptop,
            action: { await self.transfer(prepared) })
    }

    func transfer(_ prepared: ProjectTransfer.Prepared) async {
        guard let link = remoteHost else { return }
        guard let token = try? keychain.read(link.tokenLocator) else {
            return show("This Mac's token for \(link.hostName) is missing from the Keychain. Pair again in Settings › Remote Mac.", isError: true)
        }
        let product = prepared.product
        outgoingTransfer = OutgoingTransfer(productID: product.id, productName: product.name, step: "Packing…")
        defer { outgoingTransfer = nil }
        let response = await ProjectTransfer.Sender(runner: remoteClient.runner, client: remoteClient)
            .send(prepared, to: link, token: token, from: thisMacName) { [weak self] line in
                await MainActor.run { self?.outgoingTransfer?.step = line }
            }
        record("remote.transfer", product: product, detail: "host=\(link.alias) folders=\(prepared.folders.count) files=\(prepared.files)",
               outcome: response.ok ? "ok" : "failed")
        guard response.ok else { return show(response.error ?? "\(link.hostName) didn't take it.", isError: true) }
        show(response.message ?? "Transferred \(product.name) to \(link.hostName).")
        await refreshRemote()
        // Its secrets stay here until the person sends them, with their own confirmation and Touch ID.
        if !RemoteSecretSync.select(portfolio, products: [product.slug]).isEmpty { confirmSendSecrets(products: [product.slug]) }
    }

    // MARK: Receiving

    /// A paired Mac asks to transfer a project here: a place for each folder, and a one-time ticket.
    func beginTransfer(_ p: [String: JSONValue], from mac: PairedMac) -> IPCResponse {
        purgeTransfers()
        guard let raw = p["manifest"], let data = try? JSONCoding.encoder(pretty: false).encode(raw),
              let manifest = try? JSONCoding.decoder().decode(ProjectTransfer.Manifest.self, from: data) else {
            return .failure("The transfer request can't be read.")
        }
        if let problem = manifest.problem { return .failure("\(thisMacName) can't take this transfer. \(problem)") }
        if let same = portfolio.products.first(where: { $0.id == manifest.productID || $0.slug == manifest.slug }) {
            return .failure("\(thisMacName) already has \(same.name) (\(same.slug)). Remove it there first, or rename one of them.")
        }
        guard !incomingTransfers.values.contains(where: { $0.manifest.productID == manifest.productID }) else {
            return .failure("\(manifest.name) is already being transferred to \(thisMacName).")
        }
        let parent = URL(fileURLWithPath: defaultProjectParent)
        let packed = manifest.folders.reduce(Int64(0)) { $0 + $1.bytes }
        if let free = (try? parent.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage,
           free < packed * 4 + 512 * 1024 * 1024 {
            return .failure("\(thisMacName) is short of disk space for \(manifest.name).")
        }
        var taken = Set<String>()
        var destinations: [Int: URL] = [:]
        for part in manifest.folders {
            guard let folder = part.folder else { continue }
            let name = ProjectTransfer.freeName(folder) { taken.contains($0) || FileManager.default.fileExists(atPath: parent.appending(path: $0).path) }
            taken.insert(name)
            destinations[part.index] = parent.appending(path: name)
        }
        let id = UUID()
        let staging = parent.appending(path: ".forgedeck-incoming-\(id.uuidString.prefix(8).lowercased())")
        do { try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false) } catch {
            return .failure("\(thisMacName) can't write in \(parent.path).")
        }
        let ticket = RemotePairing.makeToken()
        incomingTransfers[id] = IncomingTransfer(id: id, ticketHash: RemotePairing.hash(ticket), macID: mac.id, macName: mac.name, manifest: manifest,
                                                 staging: staging, destinations: destinations, expires: .now.addingTimeInterval(ProjectTransfer.lifetime))
        record("remote.transfer.begin", detail: "device=\(mac.name) product=\(manifest.slug) folders=\(manifest.folders.count)")
        let paths = manifest.folders.compactMap { destinations[$0.index]?.path }
        return .success("\(thisMacName) will put \(manifest.name) in \(paths.joined(separator: ", ")).",
                        data: .object(["ticket": .string(ticket), "destinations": .array(paths.map { .string($0) })]))
    }

    /// The transfer a `remote receive` header names, after checking the device's token, the ticket, and the time.
    private func incoming(_ p: [String: JSONValue]) -> (IncomingTransfer, ProjectTransfer.Header, ProjectTransfer.Manifest.Part)? {
        guard let header = ProjectTransfer.Header.from(p),
              let mac = RemotePairing.authorize(device: header.device, token: header.token, paired: pairedMacs), mac.level >= .run else { return nil }
        let hash = RemotePairing.hash(header.ticket)
        guard let transfer = incomingTransfers.values.first(where: { $0.ticketHash == hash && $0.macID == mac.id }), transfer.expires > .now,
              let part = transfer.manifest.part(header.part) else { return nil }
        return (transfer, header, part)
    }

    /// `remote.transfer.part`: where this part goes. A part already in is refused.
    func transferPart(_ p: [String: JSONValue]) -> IPCResponse {
        guard let (transfer, header, part) = incoming(p) else {
            record("remote.transfer.part", outcome: "refused")
            return .failure("This transfer isn't known on \(thisMacName), or it expired. Start it again.")
        }
        guard !transfer.received.contains(part.index) else { return .failure("Part \(header.part) is already here.") }
        let isRecord = part.folder == nil
        let file = transfer.staging.appending(path: isRecord ? "record.json" : "part-\(part.index).tgz")
        let into = isRecord ? nil : transfer.staging.appending(path: "part-\(part.index)")
        if let into { try? FileManager.default.removeItem(at: into) }
        let target = ProjectTransfer.Target(file: file.path, unpackInto: into?.path, bytes: part.bytes, sha256: part.sha256)
        return .success(data: JSONValue.fromEncodable(target))
    }

    /// `remote.transfer.part.done`: a part is in. Each folder must have unpacked to exactly the one folder announced;
    /// with every part in, the folders move into place and the product is added.
    func transferPartDone(_ p: [String: JSONValue]) -> IPCResponse {
        guard let (transfer, header, part) = incoming(p) else {
            return .failure("This transfer isn't known on \(thisMacName), or it expired. Start it again.")
        }
        if let folder = part.folder {
            let into = transfer.staging.appending(path: "part-\(part.index)")
            let entries = (try? FileManager.default.contentsOfDirectory(atPath: into.path)) ?? []
            let type = (try? FileManager.default.attributesOfItem(atPath: into.appending(path: folder).path))?[.type] as? FileAttributeType
            guard entries == [folder], type == .typeDirectory else {
                try? FileManager.default.removeItem(at: into)
                return .failure("Part \(header.part) didn't unpack to the folder \(folder) alone. Nothing was kept.")
            }
        } else {
            let file = transfer.staging.appending(path: "record.json")
            guard (try? ProjectTransfer.sha256(of: file)) == part.sha256 else { return .failure("The product's record arrived changed. Send it again.") }
        }
        incomingTransfers[transfer.id]?.received.insert(part.index)
        guard let current = incomingTransfers[transfer.id], current.received == Set(current.manifest.parts.map(\.index)) else {
            return .success("Part \(header.part) of \(transfer.manifest.parts.count) is on \(thisMacName).")
        }
        return finishTransfer(current)
    }

    private func finishTransfer(_ transfer: IncomingTransfer) -> IPCResponse {
        defer {
            incomingTransfers[transfer.id] = nil
            try? FileManager.default.removeItem(at: transfer.staging)
        }
        let manifest = transfer.manifest
        guard let data = try? Data(contentsOf: transfer.staging.appending(path: "record.json")),
              var product = try? JSONCoding.decoder().decode(Product.self, from: data),
              product.id == manifest.productID, product.slug == manifest.slug, !product.isDemo else {
            return .failure("The product's record can't be read. Nothing was added.")
        }
        guard !portfolio.products.contains(where: { $0.id == product.id || $0.slug == product.slug }) else {
            return .failure("\(thisMacName) has \(product.name) now. Nothing was added.")
        }
        let places = Dictionary(uniqueKeysWithValues: manifest.folders.compactMap { part in
            part.checkoutID.flatMap { id in transfer.destinations[part.index].map { (id, ($0, part)) } }
        })
        guard places.values.allSatisfy({ !FileManager.default.fileExists(atPath: $0.0.path) }) else {
            return .failure("A folder appeared where \(product.name) was going. Nothing was added; send it again.")
        }
        product.checkouts = product.checkouts.compactMap { checkout in
            guard let (place, _) = places[checkout.id] else { return nil }
            var moved = checkout
            moved.path = place.path
            moved.bookmark = nil
            return moved
        }
        var check = Portfolio()
        check.products = [product]
        let problems = IntegrityChecker.problems(in: check)
        guard problems.isEmpty, product.checkouts.count == places.count else {
            return .failure("The product's record doesn't fit together (\(problems.first ?? "a folder is missing")). Nothing was added.")
        }
        var moved: [(URL, URL)] = []
        for (place, part) in places.values {
            let from = transfer.staging.appending(path: "part-\(part.index)").appending(path: part.folder ?? "")
            do {
                try FileManager.default.moveItem(at: from, to: place)
                moved.append((place, from))
            } catch {
                for (back, origin) in moved { try? FileManager.default.moveItem(at: back, to: origin) }
                return .failure("\(part.folder ?? "A folder") couldn't be moved into place: \(error.localizedDescription). Nothing was added.")
            }
        }
        portfolio.products.append(product)
        save()
        let paths = places.values.map(\.0.path).sorted()
        record("remote.transfer.receive", product: product, detail: "device=\(transfer.macName) folders=\(paths.count)")
        show("\(transfer.macName) transferred \(product.name) here: \(paths.joined(separator: ", ")).")
        Task { await refreshLocal() }
        return .success("Transferred \(product.name) to \(thisMacName): \(paths.joined(separator: ", ")). The copy on \(transfer.macName) is unchanged.",
                        data: .object(["product": .string(product.slug), "paths": .array(paths.map { .string($0) })]))
    }

    /// Drops transfers past their time, with what they left in staging.
    func purgeTransfers(now: Date = .now) {
        for (id, transfer) in incomingTransfers where transfer.expires <= now {
            try? FileManager.default.removeItem(at: transfer.staging)
            incomingTransfers[id] = nil
        }
    }
}
