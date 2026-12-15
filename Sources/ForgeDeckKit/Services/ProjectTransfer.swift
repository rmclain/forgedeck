import CryptoKit
import Foundation

// Transfer to Remote Mac: copy a product (its code folders and its ForgeDeck record) from this Mac to the paired Mac
// that runs work, so it can be worked on there. This Mac's copy is never changed.
//
// 1. Here: each code folder is listed, skipping folders a build makes again (node_modules, .build, ...) and .env files,
//    then packed with /usr/bin/tar and hashed. The product record travels as its own part, with bookmarks dropped and
//    no secret values (variables live in the Keychain, and are sent separately with Send Secrets).
// 2. `remote.transfer.begin` over `forgedeck remote serve` (Run plans): the other Mac checks the product is new there,
//    picks folders under its projects folder, and answers a one-time ticket it keeps only as a hash, for 30 minutes.
// 3. Each part goes over SSH to the second fixed command, `forgedeck remote receive`, as one header line (device, token,
//    ticket, part) and then the bytes, on stdin. The app there checks the token and the ticket; the command keeps exactly
//    the bytes announced, checks the SHA-256, and unpacks with tar's own guards (no absolute paths, no "..", no writing
//    through a symlink) into a staging folder beside the destination.
// 4. When every part is in, the app there checks each folder, moves it into place, and adds the product.

public enum ProjectTransfer {
    public static let beginMethod = "remote.transfer.begin"
    /// Local IPC on the receiving Mac, from `forgedeck remote receive`: where a part goes, and that it arrived.
    public static let partMethod = "remote.transfer.part"
    public static let partDoneMethod = "remote.transfer.part.done"

    public static let maxPartBytes: Int64 = 4 * 1024 * 1024 * 1024
    public static let maxFolders = 8
    public static let maxRecordBytes: Int64 = 16 * 1024 * 1024
    public static let lifetime: TimeInterval = 30 * 60
    public static let headerLimit = 8 * 1024
    static let tar = URL(fileURLWithPath: "/usr/bin/tar")

    /// Folders a build or a package manager makes again. Left out wherever they are.
    public static let skippedFolders: Set<String> = [
        "node_modules", ".build", "DerivedData", ".next", ".nuxt", ".turbo", ".parcel-cache", ".svelte-kit", ".expo",
        "__pycache__", ".pytest_cache", ".mypy_cache", ".ruff_cache", ".venv", "venv", ".gradle",
    ]
    static let skippedFiles: Set<String> = [".DS_Store"]
    static let templateSuffixes: Set<String> = ["example", "sample", "template", "dist", "defaults", "schema"]

    /// A `.env` file that may hold secrets. `.env.example` and the like are templates and travel.
    public static func isEnvFile(_ name: String) -> Bool {
        guard name == ".env" || name.hasPrefix(".env.") else { return false }
        if name == ".env" { return true }
        return !templateSuffixes.contains(String(name.split(separator: ".").last ?? "").lowercased())
    }

    /// A folder name the receiving Mac will create: one path component, nothing tar or a shell reads specially.
    public static func isSafeFolderName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 255 && name != "." && name != ".." && !name.hasPrefix("-") && !name.hasPrefix(".")
            && !name.contains("/") && !name.contains("\n") && !name.contains("\0")
    }

    // MARK: Scanning

    public struct Scan: Sendable, Equatable {
        public init(folder: URL, entries: [String], files: Int, bytes: Int64, skippedFolders: [String], skippedEnvFiles: [String]) {
            self.folder = folder; self.entries = entries; self.files = files; self.bytes = bytes
            self.skippedFolders = skippedFolders; self.skippedEnvFiles = skippedEnvFiles
        }

        public var folder: URL
        /// Paths relative to the folder's parent, each starting with the folder's name. Folders are listed too, so
        /// empty ones arrive.
        public var entries: [String]
        public var files: Int
        public var bytes: Int64
        /// Left out, relative to the folder.
        public var skippedFolders: [String]
        public var skippedEnvFiles: [String]
    }

    /// Lists what a folder transfer carries. Symbolic links travel as links and are never followed.
    public static func scan(_ folder: URL, includeEnv: Bool = false) throws -> Scan {
        let name = folder.lastPathComponent
        guard isSafeFolderName(name) else { throw TransferError("The folder name \u{201C}\(name)\u{201D} can't be sent as it is.") }
        guard let walker = FileManager.default.enumerator(atPath: folder.path) else { throw TransferError("\(folder.path) can't be read.") }
        var scan = Scan(folder: folder, entries: [name], files: 0, bytes: 0, skippedFolders: [], skippedEnvFiles: [])
        while let relative = walker.nextObject() as? String {
            let base = (relative as NSString).lastPathComponent
            let type = walker.fileAttributes?[.type] as? FileAttributeType
            if type == .typeDirectory {
                if skippedFolders.contains(base) { scan.skippedFolders.append(relative); walker.skipDescendants(); continue }
            } else if type == .typeRegular || type == .typeSymbolicLink {
                if skippedFiles.contains(base) { continue }
                if !includeEnv, isEnvFile(base) { scan.skippedEnvFiles.append(relative); continue }
                scan.files += 1
                if type == .typeRegular { scan.bytes += (walker.fileAttributes?[.size] as? NSNumber)?.int64Value ?? 0 }
            } else {
                continue   // sockets, pipes, devices
            }
            guard !relative.contains("\0"), !relative.contains("\n") else { continue }
            scan.entries.append(name + "/" + relative)
        }
        return scan
    }

    // MARK: The record

    public struct Manifest: Codable, Sendable, Hashable {
        public var productID: UUID
        public var slug: String
        public var name: String
        /// The sending Mac's name, for the message there.
        public var from: String
        public var record: Part
        public var folders: [Part]

        public struct Part: Codable, Sendable, Hashable {
            public var index: Int
            public var bytes: Int64
            public var sha256: String
            /// For a folder: the checkout it was, its folder name, and how many files it holds.
            public var checkoutID: UUID?
            public var folder: String?
            public var files: Int?
            public init(index: Int, bytes: Int64, sha256: String, checkoutID: UUID? = nil, folder: String? = nil, files: Int? = nil) {
                self.index = index; self.bytes = bytes; self.sha256 = sha256; self.checkoutID = checkoutID; self.folder = folder; self.files = files
            }
        }

        public var parts: [Part] { [record] + folders }
        public func part(_ index: Int) -> Part? { parts.first { $0.index == index } }

        /// Why the receiving Mac refuses it, or nil.
        public var problem: String? {
            if folders.isEmpty { return "It carries no code folder." }
            if folders.count > ProjectTransfer.maxFolders { return "It carries more than \(ProjectTransfer.maxFolders) folders." }
            if record.index != 0 || record.bytes <= 0 || record.bytes > ProjectTransfer.maxRecordBytes { return "Its record is missing or too large." }
            if Set(parts.map(\.index)).count != parts.count { return "Two parts share a number." }
            for part in folders {
                guard let folder = part.folder, ProjectTransfer.isSafeFolderName(folder), part.checkoutID != nil else { return "A folder has a name that can't be used." }
                if part.bytes <= 0 || part.bytes > ProjectTransfer.maxPartBytes { return "The folder \(folder) is empty or over 4 GB packed." }
            }
            if parts.contains(where: { $0.sha256.count != 64 || !$0.sha256.allSatisfy(\.isHexDigit) }) { return "A part has no checksum." }
            if slug.isEmpty || Slug.make(slug) != slug { return "The product's CLI name \u{201C}\(slug)\u{201D} can't be used." }
            return nil
        }
    }

    /// The product as it travels: only the folders sent, no bookmarks, nothing that points at this Mac's other products.
    public static func record(_ product: Product, keeping checkouts: [LocalCheckout]) -> Product {
        var copy = product
        let kept = Set(checkouts.map(\.id))
        copy.checkouts = checkouts.map { var checkout = $0; checkout.bookmark = nil; return checkout }
        let fallback = checkouts.first?.id
        for index in copy.recipes.indices where copy.recipes[index].checkoutID.map({ !kept.contains($0) }) ?? false {
            copy.recipes[index].checkoutID = fallback
        }
        for index in copy.profiles.indices where copy.profiles[index].checkoutID.map({ !kept.contains($0) }) ?? false {
            copy.profiles[index].checkoutID = fallback
        }
        copy.installLinks.removeAll { $0.checkoutID.map { !kept.contains($0) } ?? true }
        copy.contextLinks = []
        copy.organizationID = nil
        copy.lastOpenedAt = nil
        return copy
    }

    /// A free folder name under `parent`: the name itself, else name-2, name-3, …
    public static func freeName(_ name: String, taken: (String) -> Bool) -> String {
        if !taken(name) { return name }
        for number in 2...999 where !taken("\(name)-\(number)") { return "\(name)-\(number)" }
        return "\(name)-\(UUID().uuidString.prefix(6).lowercased())"
    }

    // MARK: On the wire

    /// The first line `forgedeck remote receive` reads; the part's bytes follow.
    public struct Header: Codable, Sendable, Hashable {
        public var device: UUID
        public var token: String
        public var ticket: String
        public var part: Int
        public init(device: UUID, token: String, ticket: String, part: Int) { self.device = device; self.token = token; self.ticket = ticket; self.part = part }

        var params: [String: JSONValue] {
            ["device": .string(device.uuidString), "token": .string(token), "ticket": .string(ticket), "part": .int(part)]
        }

        public static func from(_ params: [String: JSONValue]) -> Header? {
            guard let device = params["device"]?.stringValue.flatMap(UUID.init(uuidString:)), let token = params["token"]?.stringValue,
                  let ticket = params["ticket"]?.stringValue, let part = params["part"]?.intValue else { return nil }
            return Header(device: device, token: token, ticket: ticket, part: part)
        }
    }

    /// Where the receiving app wants a part.
    public struct Target: Codable, Sendable, Hashable {
        public var file: String
        /// For a folder part: the empty staging folder to unpack into.
        public var unpackInto: String?
        public var bytes: Int64
        public var sha256: String
        public init(file: String, unpackInto: String?, bytes: Int64, sha256: String) {
            self.file = file; self.unpackInto = unpackInto; self.bytes = bytes; self.sha256 = sha256
        }
    }

    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func archiveArguments(output: URL, parent: URL, list: URL) -> [String] {
        ["-c", "-z", "--no-mac-metadata", "-f", output.path, "-n", "--null", "-C", parent.path, "-T", list.path]
    }

    /// Unpacks with bsdtar's defaults, which refuse absolute paths, "..", and writing through a symlink. Never -P.
    public static func extractArguments(archive: URL, into folder: URL) -> [String] {
        ["-x", "-z", "--no-same-owner", "-f", archive.path, "-C", folder.path]
    }

    // MARK: Receiving (`forgedeck remote receive` on the other Mac)

    /// Reads one part from `input`: the header line, then exactly the bytes the app announced. Checks the SHA-256,
    /// unpacks a folder part, and tells the app. `ipc` reaches the running app.
    public static func receive(_ input: FileHandle, runner: any ProcessRunning,
                               ipc: @Sendable (IPCRequest) async -> IPCResponse?) async -> IPCResponse {
        var buffer = Data()
        var newline: Data.Index?
        while newline == nil {
            guard buffer.count <= headerLimit else { return .failure("The transfer's first line is too long.") }
            guard let chunk = try? input.read(upToCount: 64 * 1024), !chunk.isEmpty else { return .failure("The transfer ended before it began.") }
            buffer.append(chunk)
            newline = buffer.firstIndex(of: 0x0A)
        }
        guard let newline, newline - buffer.startIndex <= headerLimit,
              let header = try? JSONCoding.decoder().decode(Header.self, from: buffer[buffer.startIndex..<newline]) else {
            return .failure("The transfer's first line is not a ForgeDeck transfer header.")
        }
        let rest = buffer[(newline + 1)...]
        guard let answer = await ipc(IPCRequest(method: partMethod, params: header.params, source: "remote-mac")) else {
            return .failure("ForgeDeck isn't running on this Mac. Open it, then try again.")
        }
        guard answer.ok, let data = answer.data, let encoded = try? JSONCoding.encoder(pretty: false).encode(data),
              let target = try? JSONCoding.decoder().decode(Target.self, from: encoded) else { return answer.ok ? .failure("No place for the part.") : answer }
        let file = URL(fileURLWithPath: target.file)
        guard FileManager.default.createFile(atPath: file.path, contents: nil), let out = try? FileHandle(forWritingTo: file) else {
            return .failure("Could not write \(file.lastPathComponent).")
        }
        var hasher = SHA256()
        var count: Int64 = 0
        func keep(_ chunk: Data) -> Bool {
            count += Int64(chunk.count)
            guard count <= target.bytes else { return false }
            hasher.update(data: chunk)
            out.write(chunk)
            return true
        }
        var fits = rest.isEmpty || keep(Data(rest))
        while fits, let chunk = try? input.read(upToCount: 1 << 20), !chunk.isEmpty { fits = keep(chunk) }
        try? out.close()
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard fits, count == target.bytes, digest == target.sha256 else {
            try? FileManager.default.removeItem(at: file)
            return .failure(count == target.bytes ? "Part \(header.part) arrived changed (its checksum differs). Nothing was kept; send it again."
                                                  : "Part \(header.part) arrived with \(count) bytes, not \(target.bytes). Nothing was kept; send it again.")
        }
        if let into = target.unpackInto.map(URL.init(fileURLWithPath:)) {
            do { try FileManager.default.createDirectory(at: into, withIntermediateDirectories: true) } catch {
                return .failure("Could not make \(into.path).")
            }
            let result = try? await runner.run(ProcessRequest(executable: tar, arguments: extractArguments(archive: file, into: into),
                                                              timeout: 3600, maxOutputBytes: 64 * 1024))
            try? FileManager.default.removeItem(at: file)
            guard let result, result.ok else {
                return .failure("Part \(header.part) could not be unpacked: \(result?.stderr.prefix(300) ?? "tar did not run").")
            }
        }
        return await ipc(IPCRequest(method: partDoneMethod, params: header.params, source: "remote-mac"))
            ?? .failure("ForgeDeck quit before the transfer finished.")
    }

    // MARK: Sending

    /// What would go: the folders with what each carries, and the ones left out with why.
    public struct Prepared: Sendable {
        public var product: Product
        public var folders: [(checkout: LocalCheckout, scan: Scan)]
        public var leftOut: [(name: String, why: String)]
        public var files: Int { folders.reduce(0) { $0 + $1.scan.files } }
        public var bytes: Int64 { folders.reduce(0) { $0 + $1.scan.bytes } }
        public var skippedFolders: Int { folders.reduce(0) { $0 + $1.scan.skippedFolders.count } }
        public var skippedEnvFiles: [String] { folders.flatMap(\.scan.skippedEnvFiles) }

        public init(product: Product, folders: [(checkout: LocalCheckout, scan: Scan)], leftOut: [(name: String, why: String)]) {
            self.product = product; self.folders = folders; self.leftOut = leftOut
        }
    }

    /// The product's code folders that can go: present, not a git worktree (its branches live in the main folder), and
    /// not inside another one being sent.
    public static func prepare(_ product: Product, includeEnv: Bool = false) throws -> Prepared {
        guard !product.isDemo else { throw TransferError("A demo product can't be transferred.") }
        var folders: [(LocalCheckout, Scan)] = []
        var leftOut: [(String, String)] = []
        let candidates = product.checkouts.filter { checkout in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: checkout.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                leftOut.append((checkout.name.isEmpty ? checkout.path : checkout.name, "not on this Mac")); return false
            }
            if checkout.isWorktree { leftOut.append((checkout.name, "a git worktree")); return false }
            return true
        }
        for checkout in candidates {
            let path = URL(fileURLWithPath: checkout.path).standardizedFileURL.path
            if candidates.contains(where: { other in other.id != checkout.id && path.hasPrefix(URL(fileURLWithPath: other.path).standardizedFileURL.path + "/") }) {
                leftOut.append((checkout.name, "inside another folder"))
                continue
            }
            folders.append((checkout, try scan(URL(fileURLWithPath: path), includeEnv: includeEnv)))
        }
        guard !folders.isEmpty else { throw TransferError("\(product.name) has no code folder on this Mac to transfer.") }
        guard folders.count <= maxFolders else { throw TransferError("\(product.name) has more than \(maxFolders) code folders.") }
        return Prepared(product: record(product, keeping: folders.map(\.0)), folders: folders, leftOut: leftOut)
    }

    public struct Sender: Sendable {
        public let runner: any ProcessRunning
        public let client: RemoteMacClient

        public init(runner: any ProcessRunning = SystemProcessRunner(), client: RemoteMacClient = RemoteMacClient()) {
            self.runner = runner
            self.client = client
        }

        /// Packs each folder, asks the other Mac for a ticket, and sends every part. `progress` gets short lines.
        public func send(_ prepared: Prepared, to link: RemoteHostLink, token: String, from name: String,
                         progress: @Sendable (String) async -> Void = { _ in }) async -> IPCResponse {
            let work = FileManager.default.temporaryDirectory.appending(path: "forgedeck-transfer-\(UUID().uuidString.prefix(8))")
            defer { try? FileManager.default.removeItem(at: work) }
            do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) } catch {
                return .failure("Could not make a work folder: \(error.localizedDescription)")
            }
            // The record.
            let recordFile = work.appending(path: "record.json")
            guard let record = try? JSONCoding.encoder(pretty: false).encode(prepared.product), Int64(record.count) <= maxRecordBytes,
                  (try? record.write(to: recordFile)) != nil, let recordSum = try? sha256(of: recordFile) else {
                return .failure("The product's record could not be written.")
            }
            var files: [Int: URL] = [0: recordFile]
            var folders: [Manifest.Part] = []
            // Each folder, packed.
            for (offset, folder) in prepared.folders.enumerated() {
                let index = offset + 1
                await progress("Packing \(folder.scan.folder.lastPathComponent)…")
                let list = work.appending(path: "list-\(index)")
                let archive = work.appending(path: "part-\(index).tgz")
                let names = folder.scan.entries.joined(separator: "\0") + "\0"
                guard (try? Data(names.utf8).write(to: list)) != nil else { return .failure("Could not list \(folder.scan.folder.lastPathComponent).") }
                let packed = try? await runner.run(ProcessRequest(executable: tar, arguments: archiveArguments(output: archive, parent: folder.scan.folder.deletingLastPathComponent(), list: list),
                                                                  timeout: 3600, maxOutputBytes: 64 * 1024))
                guard let packed, packed.ok, let size = (try? FileManager.default.attributesOfItem(atPath: archive.path))?[.size] as? NSNumber,
                      let sum = try? sha256(of: archive) else {
                    return .failure("Could not pack \(folder.scan.folder.lastPathComponent): \(packed?.stderr.prefix(300) ?? "tar did not run").")
                }
                guard size.int64Value <= maxPartBytes else { return .failure("\(folder.scan.folder.lastPathComponent) is over 4 GB packed.") }
                files[index] = archive
                folders.append(Manifest.Part(index: index, bytes: size.int64Value, sha256: sum, checkoutID: folder.checkout.id,
                                             folder: folder.scan.folder.lastPathComponent, files: folder.scan.files))
            }
            let manifest = Manifest(productID: prepared.product.id, slug: prepared.product.slug, name: prepared.product.name, from: name,
                                    record: Manifest.Part(index: 0, bytes: Int64(record.count), sha256: recordSum), folders: folders)
            // The ticket.
            await progress("Asking \(link.hostName) for a place…")
            let begun = await client.call(alias: link.alias, RemoteEnvelope(device: link.deviceID, token: token, method: beginMethod,
                                                                            params: ["manifest": JSONValue.fromEncodable(manifest)]))
            guard begun.ok, let ticket = begun.data?["ticket"]?.stringValue else { return begun.ok ? .failure("\(link.hostName) gave no ticket.") : begun }
            // The parts. The last answer says where the product landed.
            var last = begun
            for part in manifest.parts {
                guard let file = files[part.index] else { continue }
                await progress(part.index == 0 ? "Sending the record…" : "Sending \(part.folder ?? "a folder") (\(ByteCountFormatter.string(fromByteCount: part.bytes, countStyle: .file)))…")
                let upload = work.appending(path: "upload-\(part.index)")
                guard let line = try? JSONCoding.encoder(pretty: false).encode(Header(device: link.deviceID, token: token, ticket: ticket, part: part.index)),
                      Self.join(line + Data([0x0A]), file, into: upload) else { return .failure("Could not stage part \(part.index).") }
                last = await client.receive(alias: link.alias, upload: upload, bytes: part.bytes)
                try? FileManager.default.removeItem(at: upload)
                guard last.ok else { return last }
            }
            return last
        }

        static func join(_ head: Data, _ file: URL, into upload: URL) -> Bool {
            guard FileManager.default.createFile(atPath: upload.path, contents: head), let out = try? FileHandle(forWritingTo: upload),
                  let input = try? FileHandle(forReadingFrom: file) else { return false }
            defer { try? out.close(); try? input.close() }
            out.seekToEndOfFile()
            while let chunk = try? input.read(upToCount: 1 << 20), !chunk.isEmpty { out.write(chunk) }
            return true
        }
    }
}

public struct TransferError: Error, CustomStringConvertible, Sendable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

extension RemoteMacClient {
    public static var receiveCommand: SSHProbeCommand { SSHProbeCommand.forgeDeckReceive }

    /// Streams one transfer part (a header line and its bytes, in `upload`) to `forgedeck remote receive` on the host.
    public func receive(alias: String, upload: URL, bytes: Int64) async -> IPCResponse {
        guard SSHConfig.isValidAlias(alias) else { return .failure("\"\(alias)\" is not a valid SSH host.") }
        // A slow link still finishes: two minutes, plus a second per megabyte, at most four hours.
        let seconds = min(4 * 3600, 120 + Double(bytes) / 1_000_000)
        var request = ProcessRequest(executable: ssh, arguments: SSHInspector.arguments(alias: alias, command: Self.receiveCommand),
                                     timeout: seconds, maxOutputBytes: 1_000_000)
        request.stdinFile = upload
        let result: ProcessResult
        do { result = try await runner.run(request) } catch { return .failure("ssh could not start: \(error.localizedDescription)") }
        if result.timedOut { return .failure("\(alias) did not finish receiving in time.") }
        if let response = try? JSONCoding.decoder().decode(IPCResponse.self, from: Data(result.stdout.utf8)) { return response }
        if result.stderr.lowercased().contains("no such file") || result.stderr.contains("command not found") {
            return .failure("\(alias) has no forgedeck command at ~/.local/bin/forgedeck. On that Mac, link it in ForgeDeck › Settings › Command Line.")
        }
        if result.stdout.isEmpty, result.ok || result.stderr.contains("usage:") {
            return .failure("\(alias) has an older ForgeDeck that can't receive projects. Update it there.")
        }
        if !result.ok { return .failure(SSHInspector.classify(stderr: result.stderr).1) }
        return .failure("\(alias) gave an answer ForgeDeck could not read.")
    }
}
