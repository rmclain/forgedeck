import Foundation

// Adding one folder on this Mac as a product by request (`forgedeck product add`, the MCP tool `add_product`).
// It checks the folder and plans the import the way the Add Product sheet does. The app applies the plan.
// Only project metadata is read (`ProjectDiscovery`): never `.env` files or other files that hold secrets.
public enum FolderImport {
    public static let ipcMethod = "product.add"

    public struct Refused: Error, Equatable, Sendable {
        public var message: String
    }

    /// What adding `path` would do, or `Refused` with the reason. Changes nothing.
    public static func plan(path raw: String, portfolio: Portfolio, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                            dataFolder: URL? = nil) throws -> ImportProposal {
        let typed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { throw Refused(message: "Give the folder's path.") }
        let full = typed == "~" ? home.path : typed.hasPrefix("~/") ? home.path + String(typed.dropFirst()) : typed
        guard full.hasPrefix("/") else {
            throw Refused(message: "Give the folder's full path, starting with / or ~/. \"\(typed)\" is relative.")
        }
        // The real folder, so a link and its target never become two products.
        let folder = URL(fileURLWithPath: full, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let path = folder.path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            throw Refused(message: "There is no folder at \(path).")
        }
        guard isDirectory.boolValue else { throw Refused(message: "\(path) is a file. Give the project's folder.") }
        guard FileManager.default.isReadableFile(atPath: path) else { throw Refused(message: "\(Brand.name) can't read \(path).") }

        // The person may have registered the folder through a link: compare real paths.
        let registered = portfolio.products.flatMap { product in
            product.checkouts.map { (product: product, checkout: $0, path: real($0.path)) }
        }
        if let known = registered.first(where: { $0.path == path }) {
            return ImportProposal(project: ProjectDiscovery().folder(URL(fileURLWithPath: known.checkout.path, isDirectory: true)),
                                  action: .refresh(productID: known.product.id, checkoutID: known.checkout.id))
        }

        let homePath = real(home.path)
        guard path != "/", path != homePath, !ImportPlanner.isInside(homePath, path) else {
            throw Refused(message: "\(path) is not a project folder. Give the project's own folder.")
        }
        for system in ["/System", "/bin", "/sbin", "/usr", "/private/etc", "/dev", homePath + "/Library/Keychains", homePath + "/.ssh"]
        where path == system || ImportPlanner.isInside(path, system) {
            throw Refused(message: "\(path) is a system folder, not a project.")
        }
        if let data = dataFolder.map({ real($0.path) }), path == data || ImportPlanner.isInside(path, data) {
            throw Refused(message: "\(path) belongs to \(Brand.name) itself.")
        }
        if let inside = registered.first(where: { ImportPlanner.isInside($0.path, path) }) {
            throw Refused(message: "\(path) holds folders of other products, such as \(inside.product.name). Give one project's folder, or use Add Product in the app.")
        }
        guard let proposal = ImportPlanner.plan([ProjectDiscovery().folder(folder)], portfolio: portfolio).first else {
            throw Refused(message: "\(path) could not be read as a project.")
        }
        return proposal
    }

    private static func real(_ path: String) -> String {
        URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().path
    }

    /// A name or group given with the request: one line, trimmed. Nil when empty; `Refused` when too long.
    public static func label(_ raw: String?, what: String) throws -> String? {
        guard let text = raw?.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces),
              !text.isEmpty else { return nil }
        guard text.count <= 80 else { throw Refused(message: "The \(what) must be 80 characters or fewer.") }
        return text
    }
}
