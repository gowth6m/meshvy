import Foundation

/// The app was called Meshvy before 1.8. Its folders move to OpenConvoy's
/// names the first time OpenConvoy starts, and each old path is left as a
/// symlink to the new one, so paths saved before the rename (thread
/// worktrees in project.json, git's worktree records) still resolve.
public enum LegacyFolders {
    /// Each folder Meshvy kept, and where OpenConvoy keeps it.
    public static func moves(home: URL) -> [(old: URL, new: URL)] {
        let support = home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let logs = home.appendingPathComponent("Library/Logs", isDirectory: true)
        return [
            (support.appendingPathComponent("Meshvy"), support.appendingPathComponent("OpenConvoy")),
            (home.appendingPathComponent(".meshvy"), home.appendingPathComponent(".openconvoy")),
            (logs.appendingPathComponent("Meshvy"), logs.appendingPathComponent("OpenConvoy")),
        ]
    }

    /// Moves each old folder that is still a real folder, when nothing is at
    /// the new path yet. Returns the folders it moved. Safe to call on every
    /// launch: once moved, the old path is a symlink and is skipped.
    @discardableResult
    public static func migrate(home: URL = URL(fileURLWithPath: NSHomeDirectory())) -> [URL] {
        let files = FileManager.default
        var moved: [URL] = []
        for (old, new) in moves(home: home) {
            guard isRealFolder(old), (try? files.attributesOfItem(atPath: new.path)) == nil else { continue }
            do {
                try files.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
                try files.moveItem(at: old, to: new)
            } catch {
                continue
            }
            try? files.createSymbolicLink(at: old, withDestinationURL: new)
            moved.append(new)
        }
        return moved
    }

    private static func isRealFolder(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return attributes[.type] as? FileAttributeType == .typeDirectory
    }
}
