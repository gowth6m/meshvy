import Foundation
import ProjectKit
import ServeKit

// `meshvy-serve`: Meshvy's projects with no window, for a Linux VPS or any
// machine without the app. The same binary answers `meshvy-serve mcp …`,
// which is how the CLI agents it starts reach the project tools.
//
// API keys come from the environment (ANTHROPIC_API_KEY, OPENAI_API_KEY, …);
// CLI agents use their own sign-in, as in the app.

if let server = MCPServer(arguments: CommandLine.arguments) {
    server.run()
    exit(0)
}

var arguments = CommandLine.arguments
if !ServeCommand.matches(arguments) {
    arguments.insert("serve", at: 1)
}
let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL.path
let resolved = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe")) ?? executable
ServeCommand.run(arguments: arguments, credentials: EnvironmentCredentials(), executable: resolved)
