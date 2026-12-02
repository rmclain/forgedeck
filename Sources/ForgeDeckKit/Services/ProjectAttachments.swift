import Foundation

// Files the person adds to a new project: specs, mockups, notes, screenshots, a sample data file. ForgeDeck copies
// them into the project's `.forgedeck/attachments` folder when it makes the project, keeps that folder out of Git
// (they may be private or large), and names them in the planning prompt so the agent reads them first.
// The originals are never moved or changed.

public enum ProjectAttachments {
    public static let relativeFolder = ".forgedeck/attachments"
    public static let maxItems = 20
    /// All attachments together, folders included.
    public static let maxTotalBytes: Int64 = 200 * 1024 * 1024

    public enum Problem: Error, Equatable, CustomStringConvertible {
        case tooMany
        case tooLarge(String)
        case missing(String)
        case link(String)

        public var description: String {
            switch self {
            case .tooMany: "Add at most \(ProjectAttachments.maxItems) files or folders."
            case .tooLarge(let total): "The files add up to \(total). The most is 200 MB; link large assets in the idea instead."
            case .missing(let name): "\(name) can't be read anymore. Remove it and add it again."
            case .link(let name): "\(name) is a link to another place. Add the file it points to instead."
            }
        }
    }

    /// One file or folder picked to add, with its size for the sheet.
    public struct Item: Hashable, Sendable, Identifiable {
        public var path: String
        public var bytes: Int64
        public var isFolder: Bool
        public var id: String { path }
        public var name: String { (path as NSString).lastPathComponent }

        public init(path: String, bytes: Int64, isFolder: Bool) {
            self.path = path
            self.bytes = bytes
            self.isFolder = isFolder
        }
    }

    /// Reads what was picked or dropped. A link is refused, so a copy never reaches outside what the person chose.
    public static func item(at path: String, fileManager: FileManager = .default) throws -> Item {
        let url = URL(fileURLWithPath: path)
        let name = url.lastPathComponent
        guard let attributes = try? fileManager.attributesOfItem(atPath: path) else { throw Problem.missing(name) }
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink { throw Problem.link(name) }
        let isFolder = attributes[.type] as? FileAttributeType == .typeDirectory
        return Item(path: url.standardizedFileURL.path, bytes: isFolder ? folderSize(url, fileManager: fileManager) : (attributes[.size] as? NSNumber)?.int64Value ?? 0,
                    isFolder: isFolder)
    }

    /// Adds new items to a list, skipping ones already there, and checks the limits.
    public static func adding(_ new: [Item], to list: [Item]) -> Result<[Item], Problem> {
        var result = list
        for item in new where !result.contains(where: { $0.path == item.path }) { result.append(item) }
        if result.count > maxItems { return .failure(.tooMany) }
        let total = result.reduce(Int64(0)) { $0 + $1.bytes }
        if total > maxTotalBytes { return .failure(.tooLarge(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))) }
        return .success(result)
    }

    /// Copies the items into the project's attachments folder and returns their names there, in order.
    /// A name that is already taken gets a number ("spec 2.pdf"). Links inside a folder are left out.
    @discardableResult
    public static func copy(_ paths: [String], into project: String, fileManager: FileManager = .default) throws -> [String] {
        guard !paths.isEmpty else { return [] }
        guard paths.count <= maxItems else { throw Problem.tooMany }
        let items = try paths.map { try item(at: $0, fileManager: fileManager) }
        if case .failure(let problem) = adding(items, to: []) { throw problem }
        let folder = URL(fileURLWithPath: project).appending(path: relativeFolder, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        var names: [String] = []
        for item in items {
            let name = freeName(item.name, in: folder, fileManager: fileManager)
            let destination = folder.appending(path: name)
            try fileManager.copyItem(at: URL(fileURLWithPath: item.path), to: destination)
            if item.isFolder { removeLinks(in: destination, fileManager: fileManager) }
            names.append(name)
        }
        return names
    }

    /// What is in a project's attachments folder now, sorted. Empty when there is none.
    public static func list(in project: String, fileManager: FileManager = .default) -> [String] {
        let folder = URL(fileURLWithPath: project).appending(path: relativeFolder).path
        return ((try? fileManager.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }

    /// The lines a planning prompt or a brief gets, or nil without attachments.
    public static func promptSection(_ names: [String]) -> String? {
        guard !names.isEmpty else { return nil }
        return """
        ## Attached files
        The person attached these for reference, in `\(relativeFolder)/`. Read them before planning; they are part of the brief \
        (specs, designs, notes, or examples). They are kept out of Git; do not move, edit, or commit them.
        \(names.map { "- `\(relativeFolder)/\($0)`" }.joined(separator: "\n"))
        """
    }

    /// The .gitignore line that keeps attachments out of the repository.
    public static let gitignoreLine = relativeFolder + "/"

    // MARK: Files

    static func freeName(_ name: String, in folder: URL, fileManager: FileManager) -> String {
        guard fileManager.fileExists(atPath: folder.appending(path: name).path) else { return name }
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            if !fileManager.fileExists(atPath: folder.appending(path: candidate).path) { return candidate }
            n += 1
        }
    }

    static func folderSize(_ url: URL, fileManager: FileManager) -> Int64 {
        guard let walker = fileManager.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
        }
        return total
    }

    static func removeLinks(in folder: URL, fileManager: FileManager) {
        guard let walker = fileManager.enumerator(at: folder, includingPropertiesForKeys: [.isSymbolicLinkKey]) else { return }
        for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true {
            try? fileManager.removeItem(at: url)
        }
    }
}
