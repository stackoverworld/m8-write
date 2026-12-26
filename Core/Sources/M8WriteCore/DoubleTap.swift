/// The modifier key that starts M8 Write when it is pressed twice.
public enum TapKey: String, CaseIterable, Sendable {
    case control, option, shift, command
}

/// Recognises two quick taps of one modifier key, with a hold of the second as a separate gesture.
public struct DoubleTap: Sendable {
    public enum Keys: Sendable { case none, only, others }
    public enum Step: Equatable, Sendable {
        case nothing
        /// The second tap began. If the key is still down after `holdTime`, `hold` turns it into a hold.
        case secondPress
        case tappedTwice, held
    }

    private enum State: Equatable {
        case idle, firstPress(Double), pause(Double), secondPress(Double)
        /// Belongs to another shortcut. Counting starts again once every modifier is up.
        case spoiled
    }

    /// Seconds.
    public static let holdTime = 0.4
    private static let longestTap = 0.3, longestPause = 0.35, longestDelay = 0.05

    private var state = State.idle
    private var activity: UInt32 = 0

    public init() {}

    /// `activity` counts ordinary keys and clicks. When it changes on the way, this was ⌃C or ⌃-click and not a tap.
    /// With a `delay` in handling the event, the count may already include a key pressed after it, so a late event proves nothing.
    public mutating func change(to keys: Keys, at time: Double, delay: Double = 0, activity now: UInt32) -> Step {
        guard delay <= Self.longestDelay else {
            state = keys == .none ? .idle : .spoiled
            return .nothing
        }
        let isUndisturbed = now == activity
        switch (keys, state) {
        case (.others, _):
            state = .spoiled
        case (.only, .pause(let start)) where isUndisturbed && time - start <= Self.longestPause:
            state = .secondPress(time)
            return .secondPress
        case (.only, .idle), (.only, .pause):
            state = .firstPress(time)
            activity = now
        case (.only, _):
            // The same key on the other side of the keyboard, or what is left of a longer shortcut.
            state = .spoiled
        case (.none, .firstPress(let start)) where isUndisturbed && time - start <= Self.longestTap:
            state = .pause(time)
        case (.none, .secondPress(let start)) where isUndisturbed:
            state = .idle
            return time - start < Self.holdTime ? .tappedTwice : .held
        case (.none, _):
            state = .idle
        }
        return .nothing
    }

    /// Call `holdTime` after `.secondPress`, if the key is still down.
    public mutating func hold(activity now: UInt32) -> Step {
        guard case .secondPress = state, now == activity else { return .nothing }
        state = .spoiled
        return .held
    }
}
