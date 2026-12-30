import AppKit
import Foundation

/// Runs a command in a new Terminal window. Sign-ins are interactive (they
/// print a code, or wait for Enter), so they need a real terminal.
///
/// A `.command` file opens in Terminal without asking for permission to
/// automate it, which `do script` through Apple Events would.
enum TerminalLauncher {
    static func run(_ executable: String, _ arguments: [String], title: String) throws {
        let command = ([executable] + arguments).map(quote).joined(separator: " ")
        let script = """
            #!/bin/zsh -l
            clear
            echo \(quote("OpenConvoy: \(title)"))
            echo
            \(command)
            echo
            echo "Done. You can close this window and go back to OpenConvoy."

            """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("openconvoy-signin-\(UUID().uuidString.prefix(8)).command")
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        NSWorkspace.shared.open(url)
    }

    /// Single quotes for zsh.
    static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
