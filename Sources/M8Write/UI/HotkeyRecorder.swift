import AppKit
import Carbon.HIToolbox
import M8WriteCore
import SwiftUI

struct HotkeyRecorder: View {
    @Binding var hotkey: Hotkey?
    @State private var isRecording = false
    @State private var monitor: Any?
    @State private var warning: String?

    var body: some View {
        HStack(spacing: 6) {
            if let warning = warning ?? (hotkey.map(HotkeyStatus.shared.taken.contains) == true && !isRecording ? "Taken by another app" : nil) { Text(warning).font(.caption).foregroundStyle(.orange) }
            Button { isRecording ? stop() : start() } label: {
                Text(isRecording ? "Type a shortcut…" : hotkey?.label ?? "Record Shortcut")
                    .frame(minWidth: 104)
            }
            if hotkey != nil, !isRecording {
                Button("Remove shortcut", systemImage: "xmark.circle.fill") { hotkey = nil }
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.tertiary)
            }
        }
        .onDisappear(perform: stop)
    }

    private func start() {
        warning = nil
        isRecording = true
        // Otherwise pressing a shortcut that is already in use would run it.
        AppDelegate.shared?.suspendHotkeys()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            record(event)
            return nil
        }
    }

    private func record(_ event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape { return stop() }
        var modifiers: Hotkey.Modifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        let new = Hotkey(keyCode: UInt32(event.keyCode), modifiers: modifiers)
        guard new.isUsable else { warning = modifiers == .command ? "Other apps need this one" : "Add ⌃, ⌥ or ⌘"; return }
        if new != hotkey, let owner = owner(of: new) { warning = "Used by \(owner)"; return }
        warning = nil
        hotkey = new
        stop()
    }

    private func owner(of new: Hotkey) -> String? {
        if Settings.shared.paletteHotkey == new { return "Open M8 Write" }
        return CommandStore.shared.commands.first { $0.hotkey == new }?.name
    }

    private func stop() {
        guard isRecording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isRecording = false
        AppDelegate.shared?.registerHotkeys()
    }
}
