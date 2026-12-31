import Foundation

/// Parts of the window the resize benchmark can leave out, to see what each
/// costs: `-openconvoy.benchOff fits,composer`. Empty, and so free, in
/// normal use.
enum BenchSwitch {
    private static let off: Set<String> = Set(
        (UserDefaults.standard.string(forKey: "openconvoy.benchOff") ?? "").split(separator: ",").map(String.init))

    static func isOff(_ part: String) -> Bool { !off.isEmpty && off.contains(part) }
}
