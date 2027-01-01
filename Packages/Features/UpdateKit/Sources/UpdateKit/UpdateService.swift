import AppKit
import Foundation
import Observation
import ProcessKit

/// Every request the updater makes, with a budget for the whole transfer
/// rather than only for the gaps in it: `timeoutInterval` on a request is an
/// idle timeout, which says nothing about how long a five-megabyte asset may
/// take in total.
private let updateSession: URLSession = {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 30
    configuration.timeoutIntervalForResource = 600
    return URLSession(configuration: configuration)
}()

/// One asset, streamed to a file, reporting progress as it lands.
///
/// The delegate belongs to the session rather than to the task: a task-level
/// delegate handed to the async `download(for:delegate:)` is never sent
/// `didWriteData` on Darwin, so the bar would sit at nothing for the whole
/// transfer and only jump to done.
private final class AssetDownload: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let onProgress: @Sendable (Double) -> Void
    private let lock = NSLock()
    private var resume: CheckedContinuation<URL, Error>?

    public init(onProgress: @escaping @Sendable (Double) -> Void) {
        self.onProgress = onProgress
        super.init()
    }

    public func fetch(_ request: URLRequest) async throws -> URL {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        // The budget for the whole transfer. `timeoutInterval` on a request
        // only covers the gaps between packets, which says nothing about how
        // long several megabytes may take end to end.
        configuration.timeoutIntervalForResource = 600
        // An installer is not worth caching, and this one is megabytes.
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil

        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        // The session holds the delegate — which is this object — until it is
        // invalidated, so it has to be, whichever way the download goes.
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            resume = continuation
            lock.unlock()
            session.downloadTask(with: request).resume()
        }
    }

    private func finish(_ result: Result<URL, Error>) {
        lock.lock()
        let continuation = resume
        resume = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        // A refusal has a body too, and it would unpack to nothing useful.
        guard let http = downloadTask.response as? HTTPURLResponse, http.statusCode == 200 else {
            finish(.failure(UpdateService.Failure.message("Could not download the update.")))
            return
        }
        // The file is gone the moment this returns, so it moves now.
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("openconvoy-update-\(UUID().uuidString).zip")
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            finish(.success(destination))
        } catch {
            finish(.failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        // Success has already been reported by the time this runs; `finish`
        // ignores the second call.
        if let error { finish(.failure(error)) }
    }
}

/// Checks GitHub Releases for a newer build and installs it in place.
///
/// Not Sparkle: Sparkle needs a publicly reachable appcast, and a release here
/// is a GitHub release. The API serves the same information unauthenticated,
/// which is the path this takes now that the repository is public; the `gh`
/// CLI's token is still picked up when it is there, so nothing breaks if the
/// repository is ever closed again.
@MainActor
@Observable
public final class UpdateService {
    public init() {}

    public struct Release: Equatable {
        public var version: String
        public var tag: String
        public var notes: String
        public var zipURL: URL
        public var checksumURL: URL?
        public var sizeBytes: Int

        public init(
            version: String,
            tag: String,
            notes: String,
            zipURL: URL,
            checksumURL: URL? = nil,
            sizeBytes: Int
        ) {
            self.version = version
            self.tag = tag
            self.notes = notes
            self.zipURL = zipURL
            self.checksumURL = checksumURL
            self.sizeBytes = sizeBytes
        }
    }

    public enum State: Equatable {
        case idle
        case checking
        case upToDate
        case available(Release)
        case downloading(Double)
        case readyToRestart
        case failed(String)
    }

    public private(set) var state: State = .idle

    /// Version of the running bundle. Nil for a `swift run` build, which has no
    /// Info.plist and should never be told it is out of date.
    public static var currentVersion: String? {
        guard let value = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              value != "0.0.0" else { return nil }
        return value
    }

    public var availableRelease: Release? {
        if case .available(let release) = state { return release }
        return nil
    }

    public var isBusy: Bool {
        switch state {
        case .checking, .downloading: return true
        default: return false
        }
    }

    private let repository = "gowth6m/openconvoy"
    private var installedPath: URL { Bundle.main.bundleURL }

    // MARK: - Checking

    public func check(announceNoUpdate: Bool = false) {
        guard !isBusy else { return }
        guard let current = Self.currentVersion else {
            state = announceNoUpdate ? .failed("This is a development build — updates are disabled.") : .idle
            return
        }
        state = .checking
        let repository = self.repository

        Task {
            do {
                let release = try await Self.fetchLatest(repository: repository)
                if Self.isNewer(release.version, than: current) {
                    state = .available(release)
                } else {
                    state = announceNoUpdate ? .upToDate : .idle
                }
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    public func dismiss() {
        state = .idle
    }

    /// `1.2.10` is newer than `1.2.9`; a plain string compare gets that wrong.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ value: String) -> [Int] {
            value.trimmingCharacters(in: CharacterSet(charactersIn: "v"))
                .split(separator: ".")
                .map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let left = parts(candidate)
        let right = parts(current)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : 0
            let b = index < right.count ? right[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    // MARK: - Installing

    public func installAndRestart() {
        guard case .available(let release) = state else { return }
        let destination = installedPath
        let repository = self.repository

        Task {
            do {
                state = .downloading(0)
                let archive = try await Self.download(release.zipURL) { progress in
                    Task { @MainActor in self.state = .downloading(progress) }
                }
                if let checksumURL = release.checksumURL {
                    let expected = try? await Self.downloadText(checksumURL, repository: repository)
                    try Self.verify(archive: archive, against: expected)
                }
                let staged = try Self.unpack(archive)
                try? FileManager.default.removeItem(at: archive)
                try Self.validate(staged)
                try Self.scheduleSwap(staged: staged, destination: destination)
                state = .readyToRestart
                // Hand focus to the copy that is about to launch. Under
                // cooperative activation a freshly launched app may not bring
                // itself forward, so without this the new window opened behind
                // whatever was frontmost (a full-screen app, say) and the
                // update looked like it had quit and never come back.
                UserDefaults.standard.set(Date(), forKey: Self.relaunchKey)
                if let bundleID = Bundle.main.bundleIdentifier {
                    NSApp.yieldActivation(toApplicationWithBundleIdentifier: bundleID)
                }
                // The helper waits for this process to exit before swapping.
                Self.quitForUpdate()
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    private static let relaunchKey = "UpdateKit.relaunchRequestedAt"

    /// Quits so the helper can swap the bundle, and makes sure it happens.
    ///
    /// `NSApp.terminate` is a request, and the update sheet was still up when
    /// it was made. With a sheet attached to the window the request could be
    /// dropped, leaving the app open until the person closed the window
    /// themselves (which is when the helper finally swapped and relaunched).
    /// So: take every sheet down first, ask on the next turn of the run loop,
    /// and if the app is somehow still here a few seconds later, run the
    /// delegate's quit work and exit.
    private static func quitForUpdate() {
        for window in NSApp.windows {
            while let sheet = window.attachedSheet {
                window.endSheet(sheet)
                sheet.orderOut(nil)
            }
        }
        if NSApp.modalWindow != nil { NSApp.stopModal() }

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            NSApp.terminate(nil)
            try? await Task.sleep(for: .seconds(4))
            // Still running: terminate was refused or stalled.
            NSApp.delegate?.applicationWillTerminate?(
                Notification(name: NSApplication.willTerminateNotification, object: NSApp)
            )
            UserDefaults.standard.synchronize()
            exit(0)
        }
    }

    /// Call once the app has finished launching. If this launch is the restart
    /// after an update, bring the app to the front; if the system will not let
    /// it, bounce the Dock icon until the person switches to it.
    public static func finishRelaunchIfNeeded() {
        let defaults = UserDefaults.standard
        guard let requested = defaults.object(forKey: relaunchKey) as? Date else { return }
        defaults.removeObject(forKey: relaunchKey)
        guard Date().timeIntervalSince(requested) < 300 else { return }

        // SwiftUI puts its windows up after didFinishLaunching returns.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            NSApp.activate()
            NSApp.windows.first { $0.canBecomeMain && $0.isVisible }?.makeKeyAndOrderFront(nil)
            try? await Task.sleep(for: .milliseconds(1200))
            if !NSApp.isActive { NSApp.requestUserAttention(.criticalRequest) }
        }
    }

    // MARK: - GitHub

    private struct APIRelease: Decodable {
        struct Asset: Decodable {
            var name: String
            var url: String
            var size: Int
        }
        var tag_name: String
        var name: String?
        var body: String?
        var assets: [Asset]
        var draft: Bool
        var prerelease: Bool
    }

    /// The token the `gh` CLI already holds. Private repositories need it for
    /// both the release listing and the asset download.
    private nonisolated static func token() -> String? {
        if let fromEnvironment = ProcessInfo.processInfo.environment["GITHUB_TOKEN"], !fromEnvironment.isEmpty {
            return fromEnvironment
        }
        for candidate in ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"]
        where FileManager.default.isExecutableFile(atPath: candidate) {
            let result = Shell.run(candidate, ["auth", "token"], cwd: nil, timeout: 8)
            let value = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if result.ok, !value.isEmpty { return value }
        }
        return nil
    }

    private nonisolated static func request(_ url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let token = token() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.timeoutInterval = 30
        return request
    }

    private nonisolated static func fetchLatest(repository: String) async throws -> Release {
        let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!
        let (data, response) = try await updateSession.data(
            for: request(url, accept: "application/vnd.github+json")
        )
        guard let http = response as? HTTPURLResponse else { throw Failure.message("No response from GitHub.") }
        guard http.statusCode != 404 else {
            throw Failure.message("No releases found, or this machine is not signed in to a GitHub account with access.")
        }
        guard http.statusCode == 200 else {
            throw Failure.message("GitHub returned \(http.statusCode).")
        }

        let decoded = try JSONDecoder().decode(APIRelease.self, from: data)
        guard let zip = decoded.assets.first(where: { $0.name.hasSuffix(".zip") }),
              let zipURL = URL(string: zip.url) else {
            throw Failure.message("That release has no .zip to install.")
        }
        let checksum = decoded.assets
            .first { $0.name.contains("SHA256") }
            .flatMap { URL(string: $0.url) }

        return Release(
            version: decoded.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "v")),
            tag: decoded.tag_name,
            notes: decoded.body ?? "",
            zipURL: zipURL,
            checksumURL: checksum,
            sizeBytes: zip.size
        )
    }

    private nonisolated static func downloadText(_ url: URL, repository: String) async throws -> String {
        let (data, _) = try await updateSession.data(
            for: request(url, accept: "application/octet-stream")
        )
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// Streams the asset straight to disk.
    ///
    /// This used to read `URLSession.AsyncBytes` a byte at a time and append
    /// each one to a `Data`. That manages about 140 KB/s on an idle machine —
    /// and because every member of this type is on the main actor, it ran on
    /// the main thread, behind the canvas and every terminal redrawing on it.
    /// The connection then sat idle waiting to be read, long enough for the
    /// request to time out: a five-megabyte update that the network had
    /// finished delivering in under a second reported "the request timed out".
    private nonisolated static func download(
        _ url: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        try await AssetDownload(onProgress: progress)
            .fetch(request(url, accept: "application/octet-stream"))
    }

    private nonisolated static func verify(archive: URL, against checksums: String?) throws {
        guard let checksums, !checksums.isEmpty else { return }
        let name = archive.lastPathComponent
        _ = name
        let result = Shell.run("/usr/bin/shasum", ["-a", "256", archive.path], cwd: nil, timeout: 60)
        guard result.ok, let digest = result.stdout.split(separator: " ").first.map(String.init) else {
            throw Failure.message("Could not checksum the download.")
        }
        // The published list covers several files; the zip's line is the one
        // that has to match.
        let expected = checksums
            .split(separator: "\n")
            .first { $0.contains(".zip") }?
            .split(separator: " ").first
            .map(String.init)
        guard let expected else { return }
        guard digest == expected else {
            throw Failure.message("The download did not match its published checksum and was discarded.")
        }
    }

    private nonisolated static func unpack(_ archive: URL) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("openconvoy-staged-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // ditto, not unzip: it preserves the bundle's symlinks and signature.
        let result = Shell.run(
            "/usr/bin/ditto", ["-x", "-k", archive.path, directory.path], cwd: nil, timeout: 180
        )
        guard result.ok else { throw Failure.message("Could not unpack the update.") }

        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        )) ?? []
        guard let app = contents.first(where: { $0.pathExtension == "app" }) else {
            throw Failure.message("The update did not contain an app.")
        }
        return app
    }

    /// Refuse to install anything that is not recognisably this app.
    private nonisolated static func validate(_ bundle: URL) throws {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(
                from: data, options: [], format: nil
              ) as? [String: Any],
              info["CFBundleIdentifier"] as? String == "dev.gowtham.openconvoy"
        else {
            throw Failure.message("The downloaded app is not OpenConvoy.")
        }
        let executable = bundle.appendingPathComponent("Contents/MacOS/OpenConvoy")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Failure.message("The downloaded app has no executable.")
        }
    }

    /// Where the install helper writes what it did, so a failed update can be
    /// diagnosed after the fact.
    public nonisolated static var installLogURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/OpenConvoy/update.log")
    }

    /// A running bundle cannot replace itself, so a detached helper waits for
    /// this process to exit, swaps the two, and relaunches.
    ///
    /// Whatever happens, the helper ends by opening an app: the new one if the
    /// swap worked, the old one if it did not. It used to give up silently when
    /// it could not move the old bundle aside, so the app quit and never came
    /// back. It also checks that the relaunch took, because `open` straight
    /// after the old process exits can be swallowed while Launch Services still
    /// has the old instance registered.
    ///
    /// The helper is started in the background of a throwaway shell so it is
    /// not this process's child, and everything it does goes to `update.log`.
    private nonisolated static func scheduleSwap(staged: URL, destination: URL) throws {
        let script = #"""
        #!/bin/sh
        PID="$1"; DEST="$2"; STAGED="$3"
        trap '' HUP
        say() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }
        LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

        running() { pgrep -f "$DEST/Contents/MacOS/OpenConvoy" >/dev/null 2>&1; }
        relaunch() {
          [ -x "$LSREGISTER" ] && "$LSREGISTER" -f "$DEST" >/dev/null 2>&1
          for attempt in 1 2 3 4 5; do
            say "opening $DEST (attempt $attempt)"
            if [ "$attempt" -le 2 ]; then open "$DEST"; else open -n "$DEST"; fi
            n=0
            while [ "$n" -lt 20 ]; do
              if running; then say "relaunched"; return 0; fi
              sleep 0.5; n=$((n+1))
            done
          done
          say "could not relaunch $DEST"
          return 1
        }

        say "update: waiting for pid $PID to exit; installing $STAGED over $DEST"
        n=0
        while kill -0 "$PID" 2>/dev/null; do
          if [ "$n" -ge 3000 ]; then
            say "pid $PID still running after 10 minutes; leaving the installed app alone"
            exit 1
          fi
          sleep 0.2; n=$((n+1))
        done
        sleep 0.5

        BACKUP="$DEST.openconvoy-previous"
        rm -rf "$BACKUP"
        if [ -d "$DEST" ] && ! mv "$DEST" "$BACKUP"; then
          say "could not move the old app aside; reopening it unchanged"
          relaunch
          exit 1
        fi
        if ! mv "$STAGED" "$DEST"; then
          say "could not move the new app into place; restoring the old one"
          [ -d "$BACKUP" ] && mv "$BACKUP" "$DEST"
          relaunch
          exit 1
        fi
        xattr -dr com.apple.quarantine "$DEST" 2>/dev/null
        rm -rf "$BACKUP"
        say "installed $(defaults read "$DEST/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null)"
        rm -rf "$(dirname "$STAGED")"
        relaunch
        rm -f "$0"
        """#
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("openconvoy-install-\(UUID().uuidString).sh")
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)

        let log = installLogURL
        try? FileManager.default.createDirectory(
            at: log.deletingLastPathComponent(), withIntermediateDirectories: true
        )

        // `sh -c '... &'` exits at once, so the helper is reparented to launchd
        // instead of living and dying with this app.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", #"nohup /bin/sh "$0" "$1" "$2" "$3" </dev/null >>"$4" 2>&1 &"#,
            url.path, String(ProcessInfo.processInfo.processIdentifier),
            destination.path, staged.path, log.path
        ]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw Failure.message("Could not start the installer.")
        }
    }

    public enum Failure: LocalizedError {
        case message(String)
        public var errorDescription: String? {
            switch self { case .message(let text): return text }
        }
    }
}
