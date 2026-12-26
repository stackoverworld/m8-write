import AppKit
import M8WriteCore

/// Watches one modifier key in every app. It asks macOS only for modifier keys, never for what is typed.
final class DoubleTapMonitor {
    private var monitors: [Any] = []
    private var watching: Task<Void, Never>?
    private var holding: Task<Void, Never>?
    private var tap = DoubleTap()

    func start(_ key: TapKey, tapped: @escaping () -> Void, held: @escaping () -> Void) {
        stop()
        let handle = { [weak self] (event: NSEvent) in self?.receive(event, key: key, tapped: tapped, held: held) }
        // M8 Write's own windows need no permission.
        monitors = [NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { handle($0); return $0 }].compactMap(\.self)
        watching = Task { [weak self] in
            // A monitor for other apps that was added before the person gave access stays silent for good.
            while !Accessibility.isTrusted {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
            }
            guard !Task.isCancelled, let self, let others = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { handle($0) }) else { return }
            monitors.append(others)
        }
    }

    func stop() {
        watching?.cancel()
        holding?.cancel()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        tap = DoubleTap()
    }

    private func receive(_ event: NSEvent, key: TapKey, tapped: () -> Void, held: @escaping () -> Void) {
        holding?.cancel()
        let pressed = event.modifierFlags.intersection([.control, .option, .shift, .command, .function])
        switch tap.change(to: pressed.isEmpty ? .none : pressed == key.flag ? .only : .others, at: event.timestamp, delay: ProcessInfo.processInfo.systemUptime - event.timestamp, activity: Self.activity) {
        case .nothing: break
        case .tappedTwice: tapped()
        case .held: held()
        case .secondPress:
            holding = Task { [weak self] in
                try? await Task.sleep(for: .seconds(DoubleTap.holdTime))
                // The key may be up already with the news still on its way, and that was a tap.
                guard !Task.isCancelled, CGEventSource.flagsState(.hidSystemState).contains(key.mask), self?.tap.hold(activity: Self.activity) == .held else { return }
                held()
            }
        }
    }

    /// Only a number, for which macOS needs no permission. Shortcuts that macOS keeps to itself, such as ⌃→, count too, and no monitor would report them.
    private static var activity: UInt32 {
        [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown].reduce(0) {
            $0 &+ CGEventSource.counterForEventType(.hidSystemState, eventType: $1)
        }
    }
}

extension TapKey {
    var flag: NSEvent.ModifierFlags {
        switch self {
        case .control: .control
        case .option: .option
        case .shift: .shift
        case .command: .command
        }
    }

    fileprivate var mask: CGEventFlags { CGEventFlags(rawValue: UInt64(flag.rawValue)) }

    var symbol: String {
        switch self {
        case .control: "⌃"
        case .option: "⌥"
        case .shift: "⇧"
        case .command: "⌘"
        }
    }

    var name: String { rawValue.capitalized }
    var label: String { symbol + symbol }

    /// macOS does not say who listens for a double tap, so only the known ones can be named.
    var conflict: String? {
        if startsDictation { return "macOS starts Dictation with \(label). Change one of them, or both will react." }
        return switch self {
        case .control: nil
        case .option: "Claude opens with \(label), unless you changed that in its settings."
        case .shift: "JetBrains apps open their search with \(label)."
        case .command: "macOS opens Siri with \(label), unless you changed that in System Settings."
        }
    }

    /// The shortcut chosen in System Settings → Keyboard → Dictation. macOS has no public way to ask for it.
    var startsDictation: Bool {
        guard let keys = UserDefaults(suiteName: "com.apple.symbolichotkeys")?.dictionary(forKey: "AppleSymbolicHotKeys"),
              let dictation = keys["164"] as? [String: Any], dictation["enabled"] as? Bool == true,
              let value = dictation["value"] as? [String: Any], value["type"] as? String == "modifier",
              let mask = (value["parameters"] as? [Any])?.first as? NSNumber
        else { return false }
        return mask.uint64Value & UInt64(flag.rawValue) != 0
    }
}
