import Foundation
import ProjectKit
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// `meshvy serve`: runs every project with no window and serves the phone
/// client. See Docs/serve.md.
public enum ServeCommand {
    public struct Options: Equatable, Sendable {
        public var host = "127.0.0.1"
        public var port: UInt16 = 7420
        public var library: String?
        /// The address the phone uses, when it isn't host:port (a Tailscale
        /// name, a reverse proxy). Used for the pairing link and notifications.
        public var publicURL: String?
        /// Where to POST a notification (an ntfy topic URL, say).
        public var notify: String?
        public var newToken = false
        public var help = false

        public init() {}
    }

    public static let usage = """
    Usage: meshvy serve [options]

    Runs every Meshvy project on this machine with no window, and serves a
    phone client for answering questions and replying to threads.

    Options:
      --host ADDRESS   Address to listen on (default 127.0.0.1). Use your
                       Tailscale IP, or 0.0.0.0 behind a firewall.
      --port PORT      Port to listen on (default 7420).
      --url URL        The address your phone opens, if not host:port, e.g.
                       https://mac-mini.tailnet-name.ts.net
      --notify URL     POST a notification here when a thread needs you,
                       e.g. https://ntfy.sh/your-secret-topic
      --library PATH   Projects folder (default: the app's).
      --new-token      Forget paired phones and print a new pairing link.
      -h, --help       Show this help.

    Don't run the Meshvy app on the same projects at the same time.
    """

    /// Whether these arguments ask for `serve`.
    public static func matches(_ arguments: [String]) -> Bool {
        arguments.dropFirst().first == "serve"
    }

    public static func parse(_ arguments: [String]) throws -> Options {
        var options = Options()
        var rest = Array(arguments.drop { $0 != "serve" }.dropFirst())
        func value(_ flag: String) throws -> String {
            guard !rest.isEmpty else { throw ServeError("\(flag) needs a value") }
            return rest.removeFirst()
        }
        while !rest.isEmpty {
            let flag = rest.removeFirst()
            switch flag {
            case "--host": options.host = try value(flag)
            case "--port":
                guard let port = UInt16(try value(flag)) else { throw ServeError("--port takes a number") }
                options.port = port
            case "--library": options.library = (try value(flag) as NSString).expandingTildeInPath
            case "--url": options.publicURL = try value(flag).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            case "--notify": options.notify = try value(flag)
            case "--new-token": options.newToken = true
            case "-h", "--help": options.help = true
            default: throw ServeError("unknown option \(flag)")
            }
        }
        return options
    }

    /// Runs until SIGINT or SIGTERM.
    public static func run(arguments: [String], credentials: CredentialSource, executable: String) -> Never {
        let options: Options
        do {
            options = try parse(arguments)
        } catch {
            fail("\(error)\n\n\(usage)")
        }
        if options.help {
            print(usage)
            exit(0)
        }

        let library = options.library.map { ProjectLibrary(directory: URL(fileURLWithPath: $0, isDirectory: true)) } ?? .standard
        try? FileManager.default.createDirectory(at: library.directory, withIntermediateDirectories: true)
        guard let lock = ServeLock(folder: library.directory.path) else {
            fail("Another `meshvy serve` is already running these projects (\(library.directory.path)).")
        }

        let token: String
        do {
            token = try PairingToken.load(rotate: options.newToken)
        } catch {
            fail("Could not keep the pairing token: \(error)")
        }

        let host = ServeHost(library: library)
        let api = RemoteAPI(host: host, token: token)
        let server = HTTPServer(host: options.host, port: options.port) { request, connection in
            await api.handle(request, on: connection)
        }
        let base = options.publicURL ?? "http://\(options.host.contains(":") ? "[\(options.host)]" : options.host):\(options.port)"

        Task {
            let problems = await host.openAll(credentials: credentials, executable: executable)
            problems.forEach { log("warning: \($0)") }
            if let notify = options.notify.flatMap(URL.init(string:)) {
                let notifier = Notifier(endpoint: notify, base: base)
                await host.onAlert { notifier.send($0) }
            }
            do {
                try server.start()
            } catch {
                fail("\(error)")
            }
            let count = await host.all().count
            log("Meshvy is running \(count) project\(count == 1 ? "" : "s") from \(library.directory.path)")
            log("Listening on \(options.host):\(server.port)")
            log("")
            log("Pair your phone by opening this link on it (keep it private):")
            log("  \(base)/#pair=\(token)")
            if options.host == "127.0.0.1" || options.host == "::1" {
                log("")
                log("Only this machine can reach it. To reach it from your phone, put it")
                log("on your tailnet with `tailscale serve --bg \(server.port)`, then pass")
                log("--url https://<machine>.<tailnet>.ts.net. See Docs/serve.md.")
            } else if !base.hasPrefix("https://") {
                log("")
                log("note: this is plain HTTP. Use it only on a private network such as")
                log("Tailscale, or put HTTPS in front of it. See Docs/serve.md.")
            }
        }

        let signals = [SIGINT, SIGTERM].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                log("Stopping…")
                server.stop()
                Task {
                    await host.shutdown()
                    lock.release()
                    exit(0)
                }
            }
            source.resume()
            return source
        }
        withExtendedLifetime((signals, server, api)) { dispatchMain() }
    }

    static func log(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    static func fail(_ message: String) -> Never {
        log("meshvy serve: \(message)")
        exit(1)
    }
}

/// The secret a phone pairs with, kept in `~/.meshvy/serve-token` so phones
/// stay paired across restarts. Only this user can read the file.
public enum PairingToken {
    public static var file: URL {
        // $HOME first: on Linux NSHomeDirectory() reads the password file,
        // which a container or a sudo'd shell may not agree with.
        let home = ProcessInfo.processInfo.environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        return URL(fileURLWithPath: home).appendingPathComponent(".meshvy/serve-token")
    }

    public static func load(rotate: Bool, at file: URL = PairingToken.file) throws -> String {
        if !rotate, let data = FileManager.default.contents(atPath: file.path),
           let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), text.count >= 32 {
            return text
        }
        let token = make()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try Data((token + "\n").utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return token
    }

    /// 32 random bytes, base64url without padding.
    public static func make() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &generator) }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// One `meshvy serve` per projects folder: two engines writing the same
/// project files would lose each other's messages.
final class ServeLock: @unchecked Sendable {
    private let fd: Int32

    init?(folder: String) {
        let path = (folder as NSString).appendingPathComponent(".serve.lock")
        let fd = open(path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return nil
        }
        let pid = Data("\(getpid())\n".utf8)
        _ = ftruncate(fd, 0)
        _ = pid.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        self.fd = fd
    }

    func release() {
        _ = flock(fd, LOCK_UN)
        close(fd)
    }
}

/// Posts alerts to a URL in ntfy's format: the body is the message, and
/// `Title`, `Click`, `Priority` and `Tags` headers say the rest. Any service
/// that takes a plain POST works too.
struct Notifier: Sendable {
    var endpoint: URL
    var base: String

    func send(_ alert: ServeAlert) {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = Data(alert.body.utf8)
        request.setValue(Self.headerSafe(alert.title), forHTTPHeaderField: "Title")
        request.setValue("\(base)/#/p/\(alert.project)/c/\(alert.conversation)", forHTTPHeaderField: "Click")
        request.setValue(alert.isDecision ? "high" : "default", forHTTPHeaderField: "Priority")
        request.setValue(alert.isDecision ? "question" : "speech_balloon", forHTTPHeaderField: "Tags")
        request.timeoutInterval = 15
        URLSession.shared.dataTask(with: request) { _, _, error in
            if let error { ServeCommand.log("warning: notification failed: \(error.localizedDescription)") }
        }.resume()
    }

    /// Headers must be ASCII: other characters become `-`.
    static func headerSafe(_ text: String) -> String {
        String(text.unicodeScalars.map { $0.isASCII && $0.value >= 0x20 ? Character($0) : "-" })
    }
}
