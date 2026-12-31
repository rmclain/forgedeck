import CryptoKit
import Darwin
import Foundation

// Local Unix domain socket IPC between ForgeDeck.app (the sole writer of portfolio.json and owner of live
// terminal sessions) and the `forgedeck` CLI / `forgedeck mcp-server`.
//
// Protocol: one newline-terminated JSON object in (IPCRequest), one newline-terminated JSON object out (IPCResponse).
// Permissions: socket file is chmod 0600 inside the user's data folder (or /tmp when the folder path exceeds sun_path).
// Security: no secret values are ever returned. Production/remote-write actions are refused by the app handler.

/// Lightweight JSON value for dynamic IPC params/results and MCP tool arguments/responses.
public enum JSONValue: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let i = try? container.decode(Int.self) {
            self = .int(i)
        } else if let d = try? container.decode(Double.self) {
            self = .double(d)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else if let a = try? container.decode([JSONValue].self) {
            self = .array(a)
        } else if let o = try? container.decode([String: JSONValue].self) {
            self = .object(o)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let b): try container.encode(b)
        case .int(let i): try container.encode(i)
        case .double(let d): try container.encode(d)
        case .string(let s): try container.encode(s)
        case .array(let a): try container.encode(a)
        case .object(let o): try container.encode(o)
        }
    }

    public var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int(d)
        default: return nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public var boolValue: Bool? {
        if case .bool(let b) = self { return b }
        return nil
    }

    public var arrayValue: [JSONValue]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var objectValue: [String: JSONValue]? {
        if case .object(let o) = self { return o }
        return nil
    }

    public var stringArrayValue: [String]? {
        arrayValue?.compactMap(\.stringValue)
    }

    public subscript(_ key: String) -> JSONValue? {
        objectValue?[key]
    }

    public static func fromEncodable<T: Encodable>(_ value: T) -> JSONValue {
        guard let data = try? JSONCoding.encoder(pretty: false).encode(value),
              let decoded = try? JSONCoding.decoder().decode(JSONValue.self, from: data) else {
            return .null
        }
        return decoded
    }
}

public struct IPCRequest: Codable, Hashable, Sendable {
    public var method: String
    public var params: [String: JSONValue]?
    public var source: String?

    public init(method: String, params: [String: JSONValue]? = nil, source: String? = "cli") {
        self.method = method
        self.params = params
        self.source = source
    }
}

public struct IPCResponse: Codable, Hashable, Sendable {
    public var ok: Bool
    public var message: String?
    public var data: JSONValue?
    public var error: String?

    public init(ok: Bool, message: String? = nil, data: JSONValue? = nil, error: String? = nil) {
        self.ok = ok
        self.message = message
        self.data = data
        self.error = error
    }

    public static func success(_ message: String? = nil, data: JSONValue? = nil) -> IPCResponse {
        IPCResponse(ok: true, message: message, data: data, error: nil)
    }

    public static func failure(_ error: String) -> IPCResponse {
        IPCResponse(ok: false, message: nil, data: nil, error: error)
    }
}

public enum RemoteIPC {
    /// Maximum safe sun_path length on macOS (sizeof(sockaddr_un.sun_path) == 104).
    private static let maxSocketPathBytes = 98

    /// Path to the local Unix domain socket for a ForgeDeck data folder.
    /// Falls back to a deterministic path in /tmp if the data folder path would exceed macOS sun_path limits.
    public static func socketPath(for location: StoreLocation) -> String {
        let preferred = location.directory.appending(path: "ipc.sock").path
        if preferred.utf8.count <= maxSocketPathBytes { return preferred }
        let digest = SHA256.hash(data: Data(location.directory.standardizedFileURL.path.utf8))
        let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return "/tmp/forgedeck-ipc-\(hex).sock"
    }

    /// Why a request got no answer. `notRunning` means nothing listens; `noResponse` means the app accepted the
    /// connection and then gave no readable answer (busy, hung up early, or timed out).
    public enum Failure: Error, Equatable, Sendable {
        case notRunning
        case noResponse(String)

        public var message: String {
            switch self {
            case .notRunning:
                "\(Brand.name) is not running (or its IPC socket is unavailable). Open \(Brand.name) first."
            case .noResponse(let why):
                "\(Brand.name) is running but did not answer (\(why)). Try again; if it keeps happening, restart \(Brand.name)."
            }
        }
    }

    /// Sends one synchronous request to the running ForgeDeck app. Returns nil if the app is not listening
    /// or gave no answer; `send` says which.
    public static func call(_ request: IPCRequest, location: StoreLocation, timeoutSeconds: Int = 10) -> IPCResponse? {
        try? send(request, location: location, timeoutSeconds: timeoutSeconds).get()
    }

    /// Sends one request and says why when there is no answer. Never raises SIGPIPE: a peer that hangs up early is
    /// an error here, not the end of the calling process (the CLI and the MCP server both run this).
    public static func send(_ request: IPCRequest, location: StoreLocation, timeoutSeconds: Int = 10) -> Result<IPCResponse, Failure> {
        let path = socketPath(for: location)
        guard FileManager.default.fileExists(atPath: path) else { return .failure(.notRunning) }
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failure(.notRunning) }
        defer { Darwin.close(fd) }
        noSigPipe(fd)

        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        guard var addr = makeSockAddr(path: path) else { return .failure(.notRunning) }
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        // A socket file with no listener behind it is a closed app (or one that crashed).
        guard connected == 0 else { return .failure(.notRunning) }

        guard var payload = try? JSONCoding.encoder(pretty: false).encode(request) else { return .failure(.noResponse("could not encode the request")) }
        payload.append(0x0A) // newline
        guard writeAll(fd: fd, data: payload) else { return .failure(.noResponse("it closed the connection")) }
        Darwin.shutdown(fd, SHUT_WR)

        let responseData = readLine(fd: fd, maxBytes: 4 * 1024 * 1024)
        guard !responseData.isEmpty else { return .failure(.noResponse("no reply within \(timeoutSeconds) seconds")) }
        guard let response = try? JSONCoding.decoder().decode(IPCResponse.self, from: responseData) else {
            return .failure(.noResponse("the reply was cut short"))
        }
        return .success(response)
    }

    /// Writes to a peer that has gone return EPIPE instead of killing the process.
    static func noSigPipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// macOS (like every BSD) gives an accepted socket the listener's O_NONBLOCK. The server reads and writes each
    /// connection synchronously, so it must block; otherwise a read before the request arrives returns EAGAIN at once.
    static func makeBlocking(_ fd: Int32) {
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0, flags & O_NONBLOCK != 0 { _ = fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) }
    }

    static func makeSockAddr(path: String) -> sockaddr_un? {
        let utf8 = Array(path.utf8)
        guard utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else { return nil }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
            ptr.withMemoryRebound(to: UInt8.self, capacity: utf8.count + 1) { dst in
                for i in 0..<utf8.count { dst[i] = utf8[i] }
                dst[utf8.count] = 0
            }
        }
        return addr
    }

    static func writeAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
                if n <= 0 {
                    if n < 0, errno == EINTR { continue }
                    return false
                }
                sent += n
            }
            return true
        }
    }

    static func readLine(fd: Int32, maxBytes: Int) -> Data {
        var out = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while out.count < maxBytes {
            let n = Darwin.read(fd, &buffer, min(buffer.count, maxBytes - out.count))
            if n < 0 {
                if errno == EINTR { continue }
                break
            }
            if n == 0 { break }
            if let nl = buffer[0..<n].firstIndex(of: 0x0A) {
                out.append(contentsOf: buffer[0..<nl])
                break
            }
            out.append(contentsOf: buffer[0..<n])
        }
        return out
    }
}

/// Unix domain socket server hosted by ForgeDeck.app.
public final class IPCServer: @unchecked Sendable {
    public typealias Handler = @Sendable (IPCRequest) async -> IPCResponse

    private let path: String
    private let handler: Handler
    private let queue = DispatchQueue(label: "com.forgedeck.ipc", qos: .userInitiated)
    private var serverFD: Int32 = -1
    private var source: DispatchSourceRead?
    /// The socket file this server made. Another copy of the app can replace it at the same path (an update starts
    /// the new copy before the old one quits), so only a file with this identity is ours to delete.
    private var file: SocketFile?

    struct SocketFile: Equatable, Sendable {
        let device: dev_t
        let inode: ino_t

        init?(path: String) {
            var info = stat()
            guard lstat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }

        static func remove(_ file: SocketFile?, at path: String) {
            guard let file, SocketFile(path: path) == file else { return }
            Darwin.unlink(path)
        }
    }

    public init(location: StoreLocation, handler: @escaping Handler) {
        self.path = RemoteIPC.socketPath(for: location)
        self.handler = handler
    }

    deinit { stop() }

    public func start() throws {
        stop()
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        Darwin.unlink(path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        guard var addr = RemoteIPC.makeSockAddr(path: path) else {
            Darwin.close(fd)
            throw POSIXError(.ENAMETOOLONG)
        }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EADDRINUSE)
        }
        Darwin.chmod(path, 0o600)
        guard Darwin.listen(fd, 32) == 0 else {
            Darwin.close(fd)
            Darwin.unlink(path)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        serverFD = fd
        let made = SocketFile(path: path)
        file = made
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        src.setEventHandler { [weak self] in
            self?.acceptPending()
        }
        src.setCancelHandler { [path] in
            Darwin.close(fd)
            SocketFile.remove(made, at: path)
        }
        source = src
        src.resume()
    }

    /// Listens again when the socket file is gone, since no client can reach the server without it. A file another
    /// copy of the app put there is left alone. Returns true when it had to start again. Call it where `start` is called.
    @discardableResult
    public func restoreIfMissing() throws -> Bool {
        guard source != nil, SocketFile(path: path) == nil else { return false }
        try start()
        return true
    }

    public func stop() {
        if let src = source {
            source = nil
            serverFD = -1
            src.cancel()
        } else if serverFD >= 0 {
            Darwin.close(serverFD)
            serverFD = -1
            SocketFile.remove(file, at: path)
        }
    }

    private final class Box: @unchecked Sendable { var response: IPCResponse? }

    /// Runs the async handler and waits for it on this (Dispatch) thread, up to the client's own timeout.
    static func wait(for request: IPCRequest, handler: @escaping Handler) -> IPCResponse {
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        Task {
            box.response = await handler(request)
            done.signal()
        }
        guard done.wait(timeout: .now() + 9) == .success, let response = box.response else {
            return .failure("\(Brand.name) took too long to answer \(request.method).")
        }
        return response
    }

    private func acceptPending() {
        while serverFD >= 0 {
            let clientFD = Darwin.accept(serverFD, nil, nil)
            if clientFD < 0 { break }
            RemoteIPC.makeBlocking(clientFD)
            RemoteIPC.noSigPipe(clientFD)
            var tv = timeval(tv_sec: 10, tv_usec: 0)
            setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            let handler = self.handler
            // Each connection reads and writes on a Dispatch thread, never on Swift concurrency's few shared threads:
            // a blocking read there could hold one while a slow client sends, and starve the handlers.
            DispatchQueue.global(qos: .userInitiated).async {
                defer { Darwin.close(clientFD) }
                let data = RemoteIPC.readLine(fd: clientFD, maxBytes: 1024 * 1024)
                let response: IPCResponse
                if let request = try? JSONCoding.decoder().decode(IPCRequest.self, from: data) {
                    response = Self.wait(for: request, handler: handler)
                } else {
                    response = .failure(data.isEmpty ? "No request arrived within 10 seconds." : "Invalid IPC request JSON.")
                }
                if var encoded = try? JSONCoding.encoder(pretty: false).encode(response) {
                    encoded.append(0x0A)
                    _ = RemoteIPC.writeAll(fd: clientFD, data: encoded)
                }
            }
        }
    }
}
