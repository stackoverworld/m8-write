import AppKit
import Carbon.HIToolbox
import M8WriteCore
import Observation
import SwiftUI

@Observable
final class PillModel {
    enum State: Equatable {
        case working(String)
        case success(String)
        case failure(String)
        /// A finished text that was not pasted, offered for copying.
        case held(reason: String, text: String)
    }
    var state: State = .working("")
    var isPresented = false
    @ObservationIgnored var cancel: () -> Void = {}
    @ObservationIgnored var copy: (String) -> Void = { _ in }
}

/// Runs commands that replace the selection without a review, and shows how far they are next to the text.
final class PillController {
    private let model = PillModel()
    private let panel = FloatingPanel(size: CGSize(width: 460, height: 120), takesKeyboard: false)
    private var run: Task<Void, Never>?
    private var hiding: Task<Void, Never>?
    private var escapeKey: UInt32?
    var isVisible: Bool { panel.isVisible }
    /// Working, pasting, or still offering a text that is nowhere else.
    var isHoldingText: Bool {
        if run != nil { return true }
        if model.isPresented, case .held = model.state { return true }
        return false
    }

    init() {
        let view = NSHostingView(rootView: PillView(model: model))
        view.sizingOptions = []
        panel.contentView = view
        model.cancel = { [weak self] in self?.cancel() }
        model.copy = { [weak self] text in
            Clipboard.copy(text)
            self?.finish(.success("Copied"))
        }
    }

    func run(_ command: Command, on selection: CapturedSelection) {
        stopRun()
        show(.working(command.id == Command.fixID ? "Fixing…" : command.name), near: selection)
        captureEscape()
        run = Task {
            var outcome: PillModel.State?
            do {
                let text = try await Assistant.result(of: command, for: selection.text)
                if text == selection.text {
                    outcome = .success("No changes needed")
                } else {
                    // The text is there long before the clipboard is free again.
                    let end = try await Self.deliver(text, to: selection) {
                        // From here on there is nothing left to stop.
                        self.releaseEscape()
                        self.finish(.success("Done"))
                    }
                    if case .success = end {} else { outcome = end }
                }
            } catch {
                outcome = .failure(error.localizedDescription)
            }
            // Whoever cancelled this run has already released Esc and may be showing something else.
            guard !Task.isCancelled else { return }
            releaseEscape()
            run = nil
            if let outcome { finish(outcome) }
        }
    }

    /// Never loses the text: when it cannot be pasted, the pill offers it for copying.
    static func deliver(_ text: String, to selection: CapturedSelection, onPaste: @escaping () -> Void = {}) async throws -> PillModel.State {
        do {
            switch try await Selection.replace(selection, with: text, onPaste: onPaste) {
            case .pasted: return .success("Done")
            case .held(let reason): return .held(reason: reason, text: text)
            }
        } catch let error as SelectionError {
            return .held(reason: error.localizedDescription, text: text)
        }
    }

    func flash(_ state: PillModel.State, near selection: CapturedSelection? = nil) {
        stopRun()
        show(state, near: selection)
        finish(state)
    }

    /// Ends the current command, if there is one, and takes the pill away.
    func cancel() {
        guard run != nil || model.isPresented else { return }
        stopRun()
        hide()
    }

    private func stopRun() {
        run?.cancel()
        run = nil
        releaseEscape()
    }

    private func show(_ state: PillModel.State, near selection: CapturedSelection?) {
        hiding?.cancel()
        model.state = state
        panel.setFrameOrigin(origin(near: selection))
        panel.orderFrontRegardless()
        withAnimation(.smooth(duration: 0.2)) { model.isPresented = true }
    }

    private func finish(_ state: PillModel.State) {
        hiding?.cancel()
        withAnimation(.smooth(duration: 0.2)) { model.state = state }
        let seconds = switch state {
        case .held: 15.0
        case .failure: 4.5
        case .success, .working: 1.5
        }
        hiding = Task {
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { hide() }
        }
    }

    private func hide() {
        hiding?.cancel()
        withAnimation(.smooth(duration: 0.2)) { model.isPresented = false }
        hiding = Task {
            try? await Task.sleep(for: .milliseconds(230))
            if !Task.isCancelled { panel.orderOut(nil) }
        }
    }

    /// The pill never has the keyboard, so Esc is borrowed system-wide, only while a command runs.
    private func captureEscape() {
        guard escapeKey == nil else { return }
        escapeKey = HotkeyCenter.shared.register(Hotkey(keyCode: UInt32(kVK_Escape), modifiers: []), exclusive: false) { [weak self] in
            self?.cancel()
        }
    }

    private func releaseEscape() {
        if let escapeKey { HotkeyCenter.shared.unregister(escapeKey) }
        escapeKey = nil
    }

    /// Above the text, so it covers neither the words nor a chat's input field at the bottom of the screen.
    private func origin(near selection: CapturedSelection?) -> CGPoint {
        let size = panel.frame.size, half = PillView.height / 2, gap: CGFloat = 10
        // A small field is kept free as a whole. In a page of text only the selection counts.
        let field = selection?.field.flatMap { $0.height <= 260 ? $0 : nil }
        let text = selection?.anchor ?? field
        let point = (text ?? selection?.field).map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        guard let text, let free = field ?? selection?.anchor else { return CGPoint(x: area.midX - size.width / 2, y: area.minY + 24) }
        var middle = free.maxY + gap + half
        if middle + half > area.maxY { middle = free.minY - gap - half }
        middle = min(max(middle, area.minY + half + gap), area.maxY - half - gap)
        return CGPoint(x: min(max(text.midX - size.width / 2, area.minX), area.maxX - size.width), y: middle - size.height / 2)
    }
}
