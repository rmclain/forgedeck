import Foundation
import Testing
@testable import ForgeDeckKit

@Suite struct ProjectTransferTests {
    static func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "fd-transfer-\(UUID().uuidString.prefix(8))")
        let folder = root.appending(path: "app")
        for (path, text) in [("README.md", "hi"), ("src/main.swift", "print(1)"), (".build/debug/x", "built"), ("web/node_modules/a.js", "x"),
                             (".env", "KEY=secret"), (".env.local", "KEY=secret"), (".env.example", "KEY=")] {
            let file = folder.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return folder
    }

    @Test func envFilesAndRebuildableFoldersStayBehindButTemplatesGo() throws {
        #expect(ProjectTransfer.isEnvFile(".env") && ProjectTransfer.isEnvFile(".env.local") && ProjectTransfer.isEnvFile(".env.production"))
        #expect(!ProjectTransfer.isEnvFile(".env.example") && !ProjectTransfer.isEnvFile(".env.sample") && !ProjectTransfer.isEnvFile(".envrc.md"))
        let folder = try Self.folder()
        defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
        let scan = try ProjectTransfer.scan(folder)
        #expect(scan.entries.contains("app/src/main.swift") && scan.entries.contains("app/.env.example") && scan.entries.first == "app")
        #expect(!scan.entries.contains { $0.contains(".build") || $0.contains("node_modules") || $0 == "app/.env" || $0 == "app/.env.local" })
        #expect(Set(scan.skippedFolders) == [".build", "web/node_modules"] && Set(scan.skippedEnvFiles) == [".env", ".env.local"])
        #expect(try ProjectTransfer.scan(folder, includeEnv: true).entries.contains("app/.env"))
    }

    @Test func folderNamesAndManifestsAreCheckedBeforeAnythingIsWritten() {
        for bad in ["", ".", "..", "-rf", ".hidden", "a/b", "x\ny"] { #expect(!ProjectTransfer.isSafeFolderName(bad), "\(bad)") }
        #expect(ProjectTransfer.isSafeFolderName("My App"))
        let sum = String(repeating: "a", count: 64)
        let good = ProjectTransfer.Manifest(productID: UUID(), slug: "lumen", name: "Lumen", from: "MacBook",
                                            record: .init(index: 0, bytes: 10, sha256: sum),
                                            folders: [.init(index: 1, bytes: 10, sha256: sum, checkoutID: UUID(), folder: "lumen", files: 3)])
        #expect(good.problem == nil)
        var traversal = good
        traversal.folders[0].folder = "../etc"
        #expect(traversal.problem != nil)
        var noFolders = good
        noFolders.folders = []
        #expect(noFolders.problem != nil)
        var badSlug = good
        badSlug.slug = "../x"
        #expect(badSlug.problem != nil)
        #expect(ProjectTransfer.freeName("app") { ["app", "app-2"].contains($0) } == "app-3")
    }

    @Test func theRecordKeepsOnlyTheFoldersSentAndNothingTiedToThisMac() {
        var product = Product(name: "Lumen")
        var main = LocalCheckout(); main.name = "lumen"; main.path = "/x/lumen"; main.bookmark = Data([1])
        var tree = LocalCheckout(); tree.name = "wt"; tree.path = "/x/wt"; tree.isWorktree = true
        product.checkouts = [main, tree]
        var recipe = ActionRecipe(); recipe.checkoutID = tree.id
        product.recipes = [recipe]
        product.organizationID = UUID()
        let record = ProjectTransfer.record(product, keeping: [main])
        #expect(record.checkouts.map(\.id) == [main.id] && record.checkouts[0].bookmark == nil)
        #expect(record.recipes[0].checkoutID == main.id && record.organizationID == nil)
        var check = Portfolio()
        check.products = [record]
        #expect(IntegrityChecker.problems(in: check).isEmpty)
    }

    /// The receiving end: exactly the bytes announced, the checksum, then tar's own guards.
    @Test func aPartIsKeptOnlyWhenItsBytesAndChecksumMatchThenUnpacked() async throws {
        let folder = try Self.folder()
        let root = folder.deletingLastPathComponent()
        defer { try? FileManager.default.removeItem(at: root) }
        let scan = try ProjectTransfer.scan(folder)
        let list = root.appending(path: "list"), archive = root.appending(path: "a.tgz")
        try Data((scan.entries.joined(separator: "\0") + "\0").utf8).write(to: list)
        let packed = try await SystemProcessRunner().run(ProcessRequest(executable: URL(fileURLWithPath: "/usr/bin/tar"),
                                                                        arguments: ProjectTransfer.archiveArguments(output: archive, parent: root, list: list)))
        #expect(packed.ok, "\(packed.stderr)")
        let bytes = try #require((try FileManager.default.attributesOfItem(atPath: archive.path))[.size] as? NSNumber).int64Value
        let sum = try ProjectTransfer.sha256(of: archive)
        let header = ProjectTransfer.Header(device: UUID(), token: "t", ticket: "k", part: 1)

        func upload(_ body: Data) throws -> FileHandle {
            let file = root.appending(path: "upload-\(UUID().uuidString.prefix(6))")
            try (JSONCoding.encoder(pretty: false).encode(header) + Data([0x0A]) + body).write(to: file)
            return try FileHandle(forReadingFrom: file)
        }
        let staging = root.appending(path: "staging")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let target = ProjectTransfer.Target(file: staging.appending(path: "p.tgz").path, unpackInto: staging.appending(path: "p").path, bytes: bytes, sha256: sum)
        let ipc: @Sendable (IPCRequest) async -> IPCResponse? = { request in
            request.method == ProjectTransfer.partMethod ? .success(data: JSONValue.fromEncodable(target)) : .success("done")
        }
        let body = try Data(contentsOf: archive)
        // One byte changed: refused, nothing kept.
        var changed = body
        changed[changed.count / 2] ^= 0xFF
        let refused = await ProjectTransfer.receive(try upload(changed), runner: SystemProcessRunner(), ipc: ipc)
        #expect(!refused.ok && refused.error?.contains("checksum") == true)
        #expect(!FileManager.default.fileExists(atPath: target.file))
        // More bytes than announced: refused.
        let longer = await ProjectTransfer.receive(try upload(body + Data([1, 2, 3])), runner: SystemProcessRunner(), ipc: ipc)
        #expect(!longer.ok)
        // As sent: unpacked to the one folder.
        let kept = await ProjectTransfer.receive(try upload(body), runner: SystemProcessRunner(), ipc: ipc)
        #expect(kept.ok && kept.message == "done", "\(kept.error ?? "")")
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.appending(path: "p").path) == ["app"])
        #expect(FileManager.default.fileExists(atPath: staging.appending(path: "p/app/src/main.swift").path))
        #expect(!FileManager.default.fileExists(atPath: staging.appending(path: "p/app/.env").path))
        // Not a header at all.
        let file = root.appending(path: "garbage")
        try Data(repeating: 0x41, count: ProjectTransfer.headerLimit + 10).write(to: file)
        let garbage = await ProjectTransfer.receive(try FileHandle(forReadingFrom: file), runner: SystemProcessRunner(), ipc: ipc)
        #expect(!garbage.ok)
    }

    @Test func theTransferNeedsRunPlansAndGoesThroughItsOwnFixedCommand() {
        #expect(RemoteAccess.run.allowed.contains(ProjectTransfer.beginMethod) && !RemoteAccess.addWork.allowed.contains(ProjectTransfer.beginMethod))
        #expect(SSHProbeCommand.forgeDeckReceive.remote == "~/.local/bin/forgedeck remote receive")
        #expect(!SSHProbeCommand.catalog.contains { $0.id == SSHProbeCommand.forgeDeckReceive.id })
        #expect(!RemoteEnvelope.allowed.contains(ProjectTransfer.partMethod), "parts come only through remote receive, never remote serve")
    }
}
