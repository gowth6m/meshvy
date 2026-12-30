import Foundation
import Observation

/// The person's text size, as a factor on every size passed to `Theme.ui`
/// and `Theme.mono`. Kept in user defaults under `openconvoy.textScale`.
///
/// It is observable, and `Theme.ui` reads `factor`, so any view whose body
/// sets a font through `Theme` is redrawn when the size changes, with no
/// environment value to pass down and no state lost.
@Observable
public final class TextSize: @unchecked Sendable {
    public static let shared = TextSize()

    public static let defaultsKey = "openconvoy.textScale"

    /// The sizes on offer, smallest first. 1 is the size the app is designed at.
    public static let steps: [Double] = [0.8, 0.9, 1.0, 1.1, 1.2, 1.3, 1.4]

    /// The size a new install starts at, and where Reset and Actual Text Size
    /// (⌘0) go: the middle step, a little larger than the design size.
    public static let defaultFactor: Double = steps[steps.count / 2]

    /// The factor every font size is multiplied by.
    public private(set) var factor: Double

    @ObservationIgnored private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.double(forKey: Self.defaultsKey)
        factor = stored > 0 ? Self.nearestStep(to: stored) : Self.defaultFactor
    }

    /// Where `factor` sits in `steps`.
    public var stepIndex: Int {
        Self.steps.firstIndex(of: factor) ?? Self.steps.count / 2
    }

    public var isDefault: Bool { factor == Self.defaultFactor }
    public var canGrow: Bool { stepIndex < Self.steps.count - 1 }
    public var canShrink: Bool { stepIndex > 0 }

    /// "110%".
    public var percentLabel: String { "\(Int((factor * 100).rounded()))%" }

    public func set(step index: Int) {
        let clamped = min(max(index, 0), Self.steps.count - 1)
        let value = Self.steps[clamped]
        guard value != factor else { return }
        factor = value
        if value == Self.defaultFactor {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else {
            defaults.set(value, forKey: Self.defaultsKey)
        }
    }

    public func grow() { set(step: stepIndex + 1) }
    public func shrink() { set(step: stepIndex - 1) }
    public func reset() { set(step: Self.steps.count / 2) }

    static func nearestStep(to value: Double) -> Double {
        steps.min { abs($0 - value) < abs($1 - value) } ?? defaultFactor
    }
}
