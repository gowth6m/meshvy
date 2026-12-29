import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// A small HTTP/1.1 server over plain sockets, enough for the phone client:
/// one request per connection, plus long-lived event streams.
///
/// It is deliberately tiny and dependency-free so `meshvy serve` builds with
/// the toolchain alone on macOS and Linux. Reads and writes happen on GCD
/// queues, never on Swift concurrency's threads, because a slow phone on a
/// bad network must not be able to stall an engine's turn.
public final class HTTPServer: @unchecked Sendable {
    public typealias Handler = @Sendable (HTTPRequest, HTTPConnection) async -> Void

    public let host: String
    public private(set) var port: UInt16
    private let handler: Handler
    private var listener: Int32 = -1
    private var source: DispatchSourceRead?
    private let queue = DispatchQueue(label: "meshvy.serve.accept")
    private let workers = DispatchQueue(label: "meshvy.serve.read", attributes: .concurrent)

    /// Requests bigger than this are refused, so a stranger can't fill memory.
    public static let maxBody = 2_000_000
    static let maxHeader = 32_000

    public init(host: String, port: UInt16, handler: @escaping Handler) {
        self.host = host
        self.port = port
        self.handler = handler
    }

    deinit { stop() }

    public func start() throws {
        let ipv6 = host.contains(":")
        let fd = socket(ipv6 ? AF_INET6 : AF_INET, Self.streamType, 0)
        guard fd >= 0 else { throw ServeError("socket() failed") }
        var yes: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        let bound: Bool
        if ipv6 {
            var address = sockaddr_in6()
            address.sin6_family = sa_family_t(AF_INET6)
            address.sin6_port = port.bigEndian
            guard inet_pton(AF_INET6, host, &address.sin6_addr) == 1 else {
                close(fd)
                throw ServeError("\(host) is not an IP address")
            }
            #if canImport(Darwin)
            address.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size)
            #endif
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in6>.size)) == 0
                }
            }
        } else {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = port.bigEndian
            guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
                close(fd)
                throw ServeError("\(host) is not an IP address")
            }
            #if canImport(Darwin)
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            #endif
            bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
        }
        guard bound, listen(fd, 64) == 0 else {
            close(fd)
            throw ServeError("could not listen on \(host):\(port) (\(String(cString: strerror(errno))))")
        }
        if port == 0 { port = Self.boundPort(fd, ipv6: ipv6) }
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
        listener = -1
    }

    private static var streamType: Int32 {
        #if canImport(Glibc)
        return Int32(SOCK_STREAM.rawValue)
        #else
        return SOCK_STREAM
        #endif
    }

    private static func boundPort(_ fd: Int32, ipv6: Bool) -> UInt16 {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        _ = withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return withUnsafePointer(to: &storage) { pointer in
            if ipv6 {
                return pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin6_port) }
            }
            return pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt16(bigEndian: $0.pointee.sin_port) }
        }
    }

    private func acceptOne() {
        var storage = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        let client = withUnsafeMutablePointer(to: &storage) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listener, $0, &length) }
        }
        guard client >= 0 else { return }
        let peer = Self.describe(storage)
        #if canImport(Darwin)
        var one: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        #endif
        // A phone that stops reading can't hold a write, or a read, forever.
        var limit = timeval(tv_sec: 15, tv_usec: 0)
        _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))

        let handler = self.handler
        workers.async {
            let connection = HTTPConnection(fd: client)
            guard var request = HTTPRequest.read(from: client) else {
                connection.send(.text("Bad request", status: 400))
                return
            }
            request.peer = peer
            Task.detached { await handler(request, connection) }
        }
    }

    private static func describe(_ storage: sockaddr_storage) -> String {
        var storage = storage
        let family = Int32(storage.ss_family)
        var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
        return withUnsafePointer(to: &storage) { pointer -> String in
            if family == AF_INET6 {
                return pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    var address = $0.pointee.sin6_addr
                    inet_ntop(AF_INET6, &address, &buffer, socklen_t(buffer.count))
                    return String(cString: buffer)
                }
            }
            return pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                var address = $0.pointee.sin_addr
                inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count))
                return String(cString: buffer)
            }
        }
    }
}

/// One accepted socket. Writes go through a serial queue, so an event stream
/// and its heartbeat never interleave and never run on a Swift task's thread.
public final class HTTPConnection: @unchecked Sendable {
    private let fd: Int32
    private let queue = DispatchQueue(label: "meshvy.serve.write")
    private let lock = NSLock()
    private var closed = false
    private var onClose: [@Sendable () -> Void] = []

    init(fd: Int32) { self.fd = fd }

    public var isClosed: Bool { lock.withLock { closed } }

    /// Sends a whole response and closes the connection.
    public func send(_ response: HTTPResponse) {
        queue.async {
            _ = self.write(response.serialized())
            self.closeNow()
        }
    }

    /// Starts a `text/event-stream` response that stays open. Call `event`
    /// to send, and `close` when done; `whenClosed` runs once either side
    /// hangs up.
    public func startEvents(headers: [String: String] = [:]) {
        var head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-store\r\n"
        head += "Connection: keep-alive\r\nX-Accel-Buffering: no\r\n"
        for (name, value) in HTTPResponse.securityHeaders.merging(headers, uniquingKeysWith: { $1 }) {
            head += "\(name): \(value)\r\n"
        }
        head += "\r\n"
        let data = Data(head.utf8)
        queue.async { if !self.write(data) { self.closeNow() } }
        watchForHangUp()
    }

    /// One server-sent event. A comment (no name, no data) keeps proxies from
    /// timing the stream out.
    public func event(_ name: String?, data: String) {
        var text = ""
        if let name { text += "event: \(name)\n" }
        for line in data.split(separator: "\n", omittingEmptySubsequences: false) { text += "data: \(line)\n" }
        text += "\n"
        let data = Data(text.utf8)
        queue.async { if !self.write(data) { self.closeNow() } }
    }

    public func comment(_ text: String) {
        queue.async { if !self.write(Data(": \(text)\n\n".utf8)) { self.closeNow() } }
    }

    public func whenClosed(_ body: @escaping @Sendable () -> Void) {
        let run: Bool = lock.withLock {
            if closed { return true }
            onClose.append(body)
            return false
        }
        if run { body() }
    }

    public func close() { queue.async { self.closeNow() } }

    /// Notices the phone going away: an event stream's client never sends
    /// anything more, so a read that returns means it hung up.
    private func watchForHangUp() {
        let fd = self.fd
        DispatchQueue.global().async { [weak self] in
            var limit = timeval(tv_sec: 0, tv_usec: 0)
            _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            var byte: UInt8 = 0
            while true {
                guard let self, !self.isClosed else { return }
                let count = recv(fd, &byte, 1, 0)
                if count <= 0 {
                    if count < 0 && (errno == EINTR) { continue }
                    self.close()
                    return
                }
            }
        }
    }

    private func write(_ data: Data) -> Bool {
        guard !isClosed else { return false }
        return data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                #if canImport(Glibc)
                let written = Glibc.send(fd, buffer.baseAddress! + offset, buffer.count - offset, Int32(MSG_NOSIGNAL))
                #else
                let written = Darwin.send(fd, buffer.baseAddress! + offset, buffer.count - offset, 0)
                #endif
                if written <= 0 { return false }
                offset += written
            }
            return true
        }
    }

    private func closeNow() {
        let callbacks: [@Sendable () -> Void]? = lock.withLock {
            guard !closed else { return nil }
            closed = true
            defer { onClose = [] }
            return onClose
        }
        guard let callbacks else { return }
        shutdown(fd, Int32(SHUT_RDWR))
        #if canImport(Glibc)
        _ = Glibc.close(fd)
        #else
        _ = Darwin.close(fd)
        #endif
        callbacks.forEach { $0() }
    }
}

public struct ServeError: Error, CustomStringConvertible {
    public var description: String
    public init(_ description: String) { self.description = description }
}
