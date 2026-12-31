import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import ProcessKit

/// How OpenConvoy reaches GitHub: through `gh` when it is installed, else
/// with the token from **Sign in with GitHub**, which the app keeps in the
/// login keychain.
public enum GitHubAccess {
    public enum Mode: Equatable, Sendable {
        /// `gh` is installed: it does everything, signed in as the person.
        case cli(String)
        /// No `gh`, but the person signed in with GitHub in OpenConvoy.
        case token(String)
        /// Neither.
        case none
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var source: @Sendable () -> String? = { nil }

    /// Where the signed-in token comes from. The app points this at the
    /// keychain when it starts.
    public static func setTokenSource(_ source: @escaping @Sendable () -> String?) {
        lock.withLock { Self.source = source }
    }

    /// The token from Sign in with GitHub, or `OPENCONVOY_GITHUB_TOKEN`.
    public static var token: String? {
        let read = lock.withLock { source }
        if let token = read(), !token.isEmpty { return token }
        let fromEnvironment = ProcessInfo.processInfo.environment["OPENCONVOY_GITHUB_TOKEN"] ?? ""
        return fromEnvironment.isEmpty ? nil : fromEnvironment
    }

    /// `gh` first, as before; the token only on a Mac without it.
    public static func mode() -> Mode {
        mode(gh: ProcessStream.locate("gh"), token: token)
    }

    static func mode(gh: String?, token: String?) -> Mode {
        if let gh { return .cli(gh) }
        if let token { return .token(token) }
        return .none
    }

    // MARK: git with the token

    /// The variable the credential helper reads the token from, so it is
    /// never on a command line where `ps` could show it.
    static let tokenVariable = "OPENCONVOY_GIT_TOKEN"

    /// `git` arguments that answer GitHub's password prompt with the token,
    /// in place of any helper the person set up.
    static func gitArguments(_ arguments: [String]) -> [String] {
        let helper = #"!f() { test "$1" = get || exit 0; echo username=x-access-token; echo "password=$"# + tokenVariable + #""; }; f"#
        return ["-c", "credential.helper=", "-c", "credential.helper=\(helper)"] + arguments
    }

    /// Runs git, handing it the token when there is one and no `gh`.
    static func git(_ arguments: [String], cwd: String?, timeout: TimeInterval) async -> Shell.Result {
        var environment = GitHubPullRequests.environment
        var arguments = arguments
        if case .token(let token) = mode() {
            environment[tokenVariable] = token
            arguments = gitArguments(arguments)
        }
        return await Shell.runAsync(Shell.gitPath, arguments, cwd: cwd, timeout: timeout, environment: environment)
    }
}

// MARK: - REST

/// GitHub's REST API with the signed-in token.
public struct GitHubAPI: Sendable {
    public var token: String
    var transport: HTTPTransport
    var base = URL(string: "https://api.github.com")!

    public init(token: String, transport: HTTPTransport = URLSessionTransport()) {
        self.token = token
        self.transport = transport
    }

    /// Sends one request and returns the body, or throws what GitHub said.
    @discardableResult
    func request(_ method: String, _ path: String, body: JSONValue? = nil) async throws -> Data {
        guard let url = URL(string: path.hasPrefix("http") ? path : base.absoluteString + "/" + path) else {
            throw ToolInputError("Bad GitHub API path: \(path)")
        }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("OpenConvoy", forHTTPHeaderField: "User-Agent")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(body.jsonText.utf8)
        }
        let (data, status) = try await transport.send(request)
        guard (200..<300).contains(status) else { throw Self.failure(status: status, data: data) }
        return data
    }

    func get(_ path: String) async throws -> Data { try await request("GET", path) }

    /// Every page of a list, 100 at a time, up to `limit` pages.
    func pages(_ path: String, limit: Int = 20) async throws -> [Data] {
        var out: [Data] = []
        let joiner = path.contains("?") ? "&" : "?"
        for page in 1...limit {
            let data = try await get("\(path)\(joiner)per_page=100&page=\(page)")
            out.append(data)
            let count = (JSONValue.parse(data)?.array?.count) ?? 0
            if count < 100 { break }
        }
        return out
    }

    /// The signed-in account's login.
    public func login() async throws -> String {
        let data = try await get("user")
        guard let login = JSONValue.parse(data)?["login"]?.string else {
            throw ToolInputError("GitHub didn't say who is signed in.")
        }
        return login
    }

    static func failure(status: Int, data: Data) -> ToolInputError {
        let message = JSONValue.parse(data)?["message"]?.string ?? String(decoding: data.prefix(300), as: UTF8.self)
        switch status {
        case 401:
            return ToolInputError("The GitHub sign-in has expired or was revoked. Sign in with GitHub again under Settings ▸ Connections.")
        case 403 where message.lowercased().contains("rate limit"):
            return ToolInputError("GitHub's rate limit was hit. Try again in a few minutes.")
        case 404:
            return ToolInputError("GitHub has nothing there that this account can see (\(message)).")
        default:
            return ToolInputError("GitHub answered \(status): \(message)")
        }
    }
}

// MARK: - Sign in with GitHub

/// GitHub's device flow: the person enters a short code on github.com, and
/// OpenConvoy gets a token without ever seeing their password. It needs only
/// the OAuth app's client ID, which isn't secret.
public enum GitHubDeviceFlow {
    /// The client ID of OpenConvoy's GitHub OAuth app, with device flow on.
    /// `OPENCONVOY_GITHUB_CLIENT_ID` or the `openconvoy.githubClientID`
    /// default replace it, for a fork or for testing.
    public static let bundledClientID = "Ov23linRZEHNbB2qK3nU"

    public static var clientID: String? {
        let environment = ProcessInfo.processInfo.environment["OPENCONVOY_GITHUB_CLIENT_ID"] ?? ""
        if !environment.isEmpty { return environment }
        let saved = UserDefaults.standard.string(forKey: "openconvoy.githubClientID") ?? ""
        if !saved.isEmpty { return saved }
        return bundledClientID.isEmpty ? nil : bundledClientID
    }

    /// Private repositories (to list, clone, push and open pull requests),
    /// and organization membership, so their repositories are listed.
    static let scope = "repo read:org"

    public struct Code: Equatable, Sendable {
        public var deviceCode: String
        /// What the person types on github.com, like `WDJB-MJHT`.
        public var userCode: String
        public var verificationURL: URL
        public var interval: Int
        public var expiresAt: Date

        public init(deviceCode: String, userCode: String, verificationURL: URL, interval: Int, expiresAt: Date) {
            self.deviceCode = deviceCode
            self.userCode = userCode
            self.verificationURL = verificationURL
            self.interval = interval
            self.expiresAt = expiresAt
        }
    }

    enum Poll: Equatable {
        case token(String)
        case pending
        /// GitHub asks to wait this many seconds between tries from now on.
        case slowDown(Int)
        case failed(String)
    }

    /// Asks GitHub for a code to show the person.
    public static func start(clientID: String, transport: HTTPTransport = URLSessionTransport(),
                             now: Date = Date()) async throws -> Code {
        let data = try await post("https://github.com/login/device/code",
                                  ["client_id": clientID, "scope": scope], transport: transport)
        guard let json = JSONValue.parse(data) else { throw ToolInputError("GitHub sent something unreadable.") }
        if let error = json["error"]?.string {
            throw ToolInputError(json["error_description"]?.string ?? error)
        }
        guard let device = json["device_code"]?.string, let user = json["user_code"]?.string,
              let uri = json["verification_uri"]?.string, let url = URL(string: uri) else {
            throw ToolInputError("GitHub didn't send a sign-in code.")
        }
        let interval = json["interval"]?.int ?? 5
        let expires = json["expires_in"]?.int ?? 900
        return Code(deviceCode: device, userCode: user, verificationURL: url, interval: interval,
                    expiresAt: now.addingTimeInterval(TimeInterval(expires)))
    }

    /// Waits for the person to approve the code, and returns the token.
    public static func token(for code: Code, clientID: String,
                             transport: HTTPTransport = URLSessionTransport()) async throws -> String {
        var interval = max(code.interval, 1)
        while Date() < code.expiresAt {
            try await Task.sleep(nanoseconds: UInt64(interval) * 1_000_000_000)
            let data = try await post("https://github.com/login/oauth/access_token", [
                "client_id": clientID,
                "device_code": code.deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
            ], transport: transport)
            switch parse(data) {
            case .token(let token): return token
            case .pending: continue
            case .slowDown(let seconds): interval = max(seconds, interval + 5)
            case .failed(let message): throw ToolInputError(message)
            }
        }
        throw ToolInputError("The code expired before it was entered. Start again.")
    }

    static func parse(_ data: Data) -> Poll {
        guard let json = JSONValue.parse(data) else { return .failed("GitHub sent something unreadable.") }
        if let token = json["access_token"]?.string, !token.isEmpty { return .token(token) }
        switch json["error"]?.string {
        case "authorization_pending": return .pending
        case "slow_down": return .slowDown(json["interval"]?.int ?? 10)
        case "expired_token": return .failed("The code expired before it was entered. Start again.")
        case "access_denied": return .failed("Sign-in was cancelled on GitHub.")
        case "device_flow_disabled":
            return .failed("Device flow is off for OpenConvoy's GitHub app. Turn on \"Enable Device Flow\" in its settings on GitHub.")
        case let error?: return .failed(json["error_description"]?.string ?? error)
        case nil: return .failed("GitHub didn't send a token.")
        }
    }

    private static func post(_ url: String, _ form: [String: String], transport: HTTPTransport) async throws -> Data {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("OpenConvoy", forHTTPHeaderField: "User-Agent")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = Data(form.sorted { $0.key < $1.key }.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
        }.joined(separator: "&").utf8)
        let (data, status) = try await transport.send(request)
        guard (200..<300).contains(status) else { throw GitHubAPI.failure(status: status, data: data) }
        return data
    }
}
