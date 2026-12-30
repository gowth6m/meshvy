import Foundation

/// The app was called Meshvy before 1.8, and updating in place keeps the old
/// bundle's path, so an updated copy still sits at /Applications/Meshvy.app.
/// On first launch there it renames itself to OpenConvoy.app and starts again
/// from the new path, before anything has cached the old one (the MCP
/// executable path, the updater's install path).
///
/// The bundle identifier and the executable name inside the bundle stay
/// `dev.gowtham.meshvy` and `Meshvy`: copies from before the rename only
/// install updates that have both, and the keychain items and settings are
/// filed under the identifier.
enum LegacyBundle {
    static let oldName = "Meshvy.app"
    static let newName = "OpenConvoy.app"

    /// Renames and relaunches when this copy is an Applications folder's
    /// Meshvy.app and nothing is at OpenConvoy.app yet. Returns only when it
    /// did nothing, or when the relaunch could not start, in which case the
    /// bundle is put back and this process carries on.
    static func moveToNewName() {
        let bundle = Bundle.main.bundleURL
        guard bundle.lastPathComponent == oldName else { return }
        let parent = bundle.deletingLastPathComponent()
        let applications = [
            URL(fileURLWithPath: "/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
        ].map { $0.standardizedFileURL.path }
        guard applications.contains(parent.standardizedFileURL.path) else { return }
        let target = parent.appendingPathComponent(newName)
        guard !FileManager.default.fileExists(atPath: target.path) else { return }

        do {
            try FileManager.default.moveItem(at: bundle, to: target)
        } catch {
            return
        }
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", target.path]
        do {
            try open.run()
            open.waitUntilExit()
            if open.terminationStatus == 0 { exit(0) }
        } catch {}
        try? FileManager.default.moveItem(at: target, to: bundle)
    }
}
