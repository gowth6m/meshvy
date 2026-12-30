// swift-tools-version:6.0
import Foundation
import PackageDescription

// OpenConvoy is a modular monolith: one package, many modules, strict edges.
//
// The tiers below are a dependency order, not a filing system. A module may
// only depend on modules above it in this file, which is what keeps the graph
// acyclic — and because every module directory is already shaped like a package
// (`Packages/<Tier>/<Name>/Sources/<Name>/`), promoting one to a standalone
// package later is a change to this manifest and nothing else.
// See Docs/Architecture/0001-modular-monolith.md for why it is not one already.

// MARK: - swift-testing on a toolchain without Xcode
//
// `swift build` here needs only the Command Line Tools, which is deliberate —
// see the README. The CLT does ship swift-testing, but in two places SwiftPM
// does not look: the framework sits under its own Developer/Frameworks, and the
// interop dylib the framework itself loads sits one directory further along in
// Developer/usr/lib. Without the first, `import Testing` is "no such module"
// and no suite in the package is built at all; without the second it builds and
// then dies at launch on `@rpath/lib_TestingInterop.dylib`.
//
// Full Xcode wires both up itself, and so do GitHub's macos runners. These
// arrays are therefore empty whenever Xcode is present — nothing is overridden
// on a normal developer machine or in CI, and `swift test` still works on a
// checkout that only has the CLT.

private let commandLineToolsDeveloper =
    "/Library/Developer/CommandLineTools/Library/Developer"
private let commandLineToolsFrameworks = commandLineToolsDeveloper + "/Frameworks"
private let commandLineToolsLib = commandLineToolsDeveloper + "/usr/lib"

private let needsTestingSearchPath: Bool = {
    let hasXcode = FileManager.default.fileExists(
        atPath: "/Applications/Xcode.app/Contents/Developer")
    let hasCLTTesting = FileManager.default.fileExists(
        atPath: commandLineToolsFrameworks + "/Testing.framework")
    return !hasXcode && hasCLTTesting
}()

private let swiftTestingSearchPath: [SwiftSetting] =
    needsTestingSearchPath ? [.unsafeFlags(["-F", commandLineToolsFrameworks])] : []

private let swiftTestingLinkerPath: [LinkerSetting] =
    needsTestingSearchPath
        ? [.unsafeFlags(["-F", commandLineToolsFrameworks,
                         "-Xlinker", "-rpath", "-Xlinker", commandLineToolsFrameworks,
                         "-Xlinker", "-rpath", "-Xlinker", commandLineToolsLib])]
        : []

let package = Package(
    name: "OpenConvoy",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "OpenConvoy", targets: ["OpenConvoy"])
    ],
    dependencies: [
        // The thread terminal drawer's emulator. Held below 1.99, which is a
        // rewrite that needs tools 6.2 and pulls in more packages.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", .upToNextMinor(from: "1.21.0")),
    ],
    targets: [

        // MARK: - Foundation
        // Pure values and vocabulary. No platform access, no UI, no state.

        .openconvoy("OpenConvoyCore", tier: "Foundation"),

        // MARK: - Platform
        // One subsystem of the machine each. They know nothing about features.

        .openconvoy("ProcessKit", tier: "Platform"),
        .openconvoy("TerminalKit", tier: "Platform",
                deps: [.product(name: "SwiftTerm", package: "SwiftTerm")]),

        // MARK: - Design system
        // Shared visual vocabulary: the palette, type, the mark, sheet chrome.
        // Depends on no feature, so a view here previews without the app.

        .openconvoy("DesignSystem"),

        // MARK: - Capabilities
        // What OpenConvoy can do, with no opinion about how it looks.

        .openconvoy("UpdateKit", tier: "Features", deps: ["OpenConvoyCore", "ProcessKit"]),

        // A project: one coordinator and its threads, each on any model. No
        // UI and no AppKit, so the whole engine is tested on Linux too.
        // See Docs/Architecture/0009-projects-on-any-model.md.
        .openconvoy("ProjectKit", tier: "Features", deps: ["OpenConvoyCore", "ProcessKit"]),

        // MARK: - Feature UI
        // The window: projects, the coordinator's chat, the Overview of
        // threads, the model picker, settings.

        .openconvoy("ProjectsUI", tier: "Features",
                deps: ["ProjectKit", "DesignSystem", "UpdateKit", "TerminalKit"]),

        // MARK: - App
        // Entry point, menus, `OpenConvoy mcp`, and the --mcptest/--snapshot
        // harnesses that CI and Scripts/make-shots.sh drive.

        .executableTarget(
            name: "OpenConvoy",
            dependencies: ["ProjectsUI", "ProjectKit", "DesignSystem", "UpdateKit"],
            path: "Apps/macOS/Sources/OpenConvoy",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),

        // MARK: - Tests
        // One suite per module that has something worth asserting.

        .openconvoyTests("OpenConvoyCore", tier: "Foundation"),
        .openconvoyTests("ProcessKit", tier: "Platform"),
        .openconvoyTests("ProjectKit", tier: "Features", deps: ["OpenConvoyCore", "ProcessKit"]),
    ]
)

// MARK: - Manifest helpers
//
// Every module is laid out the same way, so the path and the language mode are
// derived rather than repeated for each one. Repetition in a manifest is where
// drift starts: one target left on a different language mode is invisible in
// review and shows up as a build that only fails in CI.

extension Target {
    /// A library module at `Packages/[<tier>/]<name>/Sources/<name>`.
    static func openconvoy(
        _ name: String,
        tier: String? = nil,
        deps: [Target.Dependency] = []
    ) -> Target {
        .target(
            name: name,
            dependencies: deps,
            path: Self.root(name, tier) + "/Sources/\(name)",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    }

    /// The matching suite at `Packages/[<tier>/]<name>/Tests/<name>Tests`.
    static func openconvoyTests(
        _ name: String,
        tier: String? = nil,
        deps: [Target.Dependency] = []
    ) -> Target {
        .testTarget(
            name: "\(name)Tests",
            dependencies: [.target(name: name)] + deps,
            path: Self.root(name, tier) + "/Tests/\(name)Tests",
            swiftSettings: [.swiftLanguageMode(.v5)] + swiftTestingSearchPath,
            linkerSettings: swiftTestingLinkerPath
        )
    }

    private static func root(_ name: String, _ tier: String?) -> String {
        tier.map { "Packages/\($0)/\(name)" } ?? "Packages/\(name)"
    }
}
