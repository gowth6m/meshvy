import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// How a CLI agent reaches the project tools.
///
/// Claude Code, Codex and Antigravity each start `OpenConvoy mcp` as a stdio MCP
/// server. That process holds no state: it forwards each tool call over a
/// Unix socket to the engine in the running app and prints the answer. The
/// socket lives in a folder only this user can open.
public enum ToolBridge {
    public struct Request: Codable, Sendable {
        public var conversation: String
        public var name: String
        public var input: JSONValue

        public init(conversation: String, name: String, input: JSONValue) {
            self.conversation = conversation
            self.name = name
            self.input = input
        }
    }

    public struct Response: Codable, Sendable {
        public var text: String
        public var isError: Bool
    }

    /// A short path: a Unix socket path must fit in about 100 bytes.
    public static func socketPath(project: String) -> String {
        "/tmp/openconvoy-\(getuid())/\(project).sock"
    }

    /// Sends one call and waits for the answer. Blocking: it runs in the
    /// `OpenConvoy mcp` process, which does nothing else.
    public static func call(
        socket path: String, _ request: Request, timeout: TimeInterval = 3600,
        unreachable: String = "OpenConvoy isn't running, or this project isn't open in it, so the project tools are unavailable."
    ) -> ToolOutput {
        let fd = makeSocket()
        guard fd >= 0 else { return .error("OpenConvoy's tool bridge could not open a socket.") }
        defer { close(fd) }
        guard connect(fd, path) else {
            return .error(unreachable)
        }
        var seconds = timeval(tv_sec: Int(timeout), tv_usec: 0)
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &seconds, socklen_t(MemoryLayout<timeval>.size))

        guard let body = try? JSONEncoder().encode(request), writeAll(fd, body + Data([0x0A])) else {
            return .error("Could not send the call to OpenConvoy.")
        }
        let answer = readLine(fd)
        guard let response = try? JSONDecoder().decode(Response.self, from: answer) else {
            return .error("OpenConvoy did not answer the call.")
        }
        return ToolOutput(response.text, isError: response.isError)
    }

    // MARK: Sockets

    static func makeSocket() -> Int32 {
        #if canImport(Glibc)
        return socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        return socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
    }

    static func withAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard bytes.count < capacity else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: bytes)
            buffer[bytes.count] = 0
        }
        #if canImport(Darwin)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        #endif
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    static func connect(_ fd: Int32, _ path: String) -> Bool {
        withAddress(path) {
            #if canImport(Glibc)
            Glibc.connect(fd, $0, $1) == 0
            #else
            Darwin.connect(fd, $0, $1) == 0
            #endif
        } ?? false
    }

    static func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    /// Reads up to the first newline, or to the end.
    static func readLine(_ fd: Int32, limit: Int = 8_000_000) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count < limit {
            let count = read(fd, &buffer, buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
            if let newline = data.firstIndex(of: 0x0A) { return data[data.startIndex..<newline] }
        }
        return data
    }
}

/// The engine's end of the bridge: listens on the socket and answers each
/// call with the handler.
public final class ToolBridgeServer: @unchecked Sendable {
    public typealias Handler = @Sendable (ToolBridge.Request) async -> ToolOutput

    public let path: String
    private let handler: Handler
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "openconvoy.toolbridge", attributes: .concurrent)

    public init(path: String, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    deinit { stop() }

    public func start() throws {
        let directory = (path as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        unlink(path)

        let fd = ToolBridge.makeSocket()
        guard fd >= 0 else { throw BridgeError("socket() failed") }
        let bound = ToolBridge.withAddress(path) {
            #if canImport(Glibc)
            Glibc.bind(fd, $0, $1) == 0
            #else
            Darwin.bind(fd, $0, $1) == 0
            #endif
        } ?? false
        guard bound, listen(fd, 64) == 0 else {
            close(fd)
            throw BridgeError("could not listen on \(path)")
        }
        chmod(path, 0o600)
        listener = fd

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.setCancelHandler { close(fd) }
        self.source = source
        source.resume()
    }

    public func stop() {
        source?.cancel()
        source = nil
        if listener >= 0 { unlink(path) }
        listener = -1
    }

    private func acceptOne() {
        let client = accept(listener, nil, nil)
        guard client >= 0 else { return }
        let handler = self.handler
        queue.async {
            let line = ToolBridge.readLine(client)
            guard let request = try? JSONDecoder().decode(ToolBridge.Request.self, from: line) else {
                close(client)
                return
            }
            Task.detached {
                let output = await handler(request)
                let response = ToolBridge.Response(text: output.text, isError: output.isError)
                if let data = try? JSONEncoder().encode(response) {
                    _ = ToolBridge.writeAll(client, data + Data([0x0A]))
                }
                close(client)
            }
        }
    }
}

struct BridgeError: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}
