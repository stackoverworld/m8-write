import AppKit
import Carbon.HIToolbox
import M8WriteCore
import SwiftUI

/// Transparent canvas that takes the keyboard without activating M8 Write, so the original app keeps its selection.
final class FloatingPanel: NSPanel {
    var onKeyDown: ((NSEvent) -> Bool)?
    private let takesKeyboard: Bool

    init(size: CGSize, takesKeyboard: Bool) {
        self.takesKeyboard = takesKeyboard
        super.init(
            contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { takesKeyboard }
    override var canBecomeMain: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, onKeyDown?(event) == true { return }
        super.sendEvent(event)
    }
}

/// Cards sit inside a larger transparent window, which leaves room for shadows and for growth without resizing.
enum PanelMetrics {
    static let cardWidth: CGFloat = 540
    /// Two results side by side.
    static let wideWidth: CGFloat = 860
    static let margin: CGFloat = 44
    static let canvas = CGSize(width: wideWidth + margin * 2, height: 620)
}

final class PanelController {
    let assistant = Assistant()
    private let panel: FloatingPanel
    private var clickMonitor: Any?
    private var closing: Task<Void, Never>?

    var isVisible: Bool { panel.isVisible && assistant.isPresented }
    var onProblem: ((PillModel.State, CapturedSelection) -> Void)?
    /// The panel is on its way out and the text is on its way in. Nothing else may start until both are done.
    private(set) var isReplacing = false

    init(openSettings: @escaping () -> Void) {
        panel = FloatingPanel(size: PanelMetrics.canvas, takesKeyboard: true)
        assistant.dismiss = { [weak self] in self?.hide() }
        assistant.openSettings = { [weak self] in
            self?.hide()
            openSettings()
        }
        let view = NSHostingView(rootView: PanelView(assistant: assistant, replace: { [weak self] in self?.replace() }))
        view.sizingOptions = []
        panel.contentView = view
        panel.onKeyDown = { [weak self] in self?.handle($0) ?? false }
    }

    func present(_ selection: CapturedSelection, running command: Command? = nil) {
        assistant.begin(with: selection)
        show(near: selection.anchor)
        if let command { assistant.start(command) }
        LocalServers.shared.lookIfUsed()
    }

    func present(error: Error) {
        assistant.begin(with: CapturedSelection(text: ""))
        assistant.show(error: error)
        show(near: nil)
    }

    func hide(animated: Bool = true) {
        guard panel.isVisible, assistant.isPresented else { return }
        assistant.cancel()
        guard animated else {
            assistant.isPresented = false
            return close()
        }
        withAnimation(.smooth(duration: 0.18)) { assistant.isPresented = false }
        closing = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            close()
        }
    }

    private func show(near anchor: CGRect?) {
        closing?.cancel()
        closing = nil
        assistant.isPresented = false
        panel.setFrameOrigin(origin(near: Settings.shared.opensNearSelection ? anchor : nil))
        panel.makeKeyAndOrderFront(nil)
        withAnimation(.smooth(duration: 0.2)) { assistant.isPresented = true }
        #if DEBUG
        // Someone working on the Mac must not close the panel while its pictures are taken.
        if Assistant.engineOverride != nil { return }
        #endif
        guard clickMonitor == nil else { return }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            // A finished rewrite stays until it is used or closed, so a stray click cannot lose it.
            guard let self, assistant.phase == .palette else { return }
            hide()
        }
    }

    private func close() {
        panel.orderOut(nil)
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
    }

    private func replace() {
        guard assistant.phase == .done, assistant.isPresented, !isReplacing else { return }
        isReplacing = true
        let selection = assistant.selection
        let text = OutputCleaner.matchEdges(assistant.output, original: selection.text)
        assistant.stopRival()
        withAnimation(.smooth(duration: 0.12)) { assistant.isPresented = false }
        Task {
            defer { isReplacing = false }
            try? await Task.sleep(for: .milliseconds(110))
            // ⌘V goes to whichever window has the keyboard, so ours has to be gone first.
            close()
            let outcome = try? await PillController.deliver(text, to: selection)
            if case .success? = outcome { return }
            onProblem?(outcome ?? .held(reason: "The text could not be pasted", text: text), selection)
        }
    }

    private func origin(near anchor: CGRect?) -> CGPoint {
        let size = PanelMetrics.canvas, margin = PanelMetrics.margin
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(anchor.map { CGPoint(x: $0.midX, y: $0.midY) } ?? mouse) }
            ?? NSScreen.main ?? NSScreen.screens[0]
        let area = screen.visibleFrame
        guard let anchor else {
            assistant.inset = (PanelMetrics.wideWidth - PanelMetrics.cardWidth) / 2
            return CGPoint(x: area.midX - size.width / 2, y: area.maxY - area.height * 0.16 - size.height + margin)
        }
        let card = min(max(anchor.minX - 12, area.minX + 12), area.maxX - PanelMetrics.cardWidth - 12)
        // A comparison grows to the right as far as the screen allows, and to the left for the rest.
        let wide = max(min(card, area.maxX - PanelMetrics.wideWidth - 12), area.minX + 12)
        assistant.inset = card - wide
        let x = wide - margin
        let top = anchor.minY - 10 + margin
        // Keeps a card of usual height on screen, even if it then covers the selection.
        let y = max(top - size.height, area.minY - margin + 12)
        return CGPoint(x: x, y: min(y, area.maxY - size.height + margin - 12))
    }

    // MARK: Keyboard

    /// Matches key codes, not characters, so shortcuts work in any keyboard layout.
    private func handle(_ event: NSEvent) -> Bool {
        // Swallows keys typed while the panel fades out.
        guard assistant.isPresented else { return true }
        let editor = panel.firstResponder as? NSTextView
        // An input method is composing text and needs the arrows and Return itself.
        if editor?.hasMarkedText() == true { return false }
        let key = Int(event.keyCode)
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Holding Return must not run one step after another.
        if event.isARepeat, key == kVK_Return || key == kVK_ANSI_KeypadEnter { return true }

        if key == kVK_Escape {
            if assistant.phase == .done, assistant.rival != nil {
                withAnimation(.smooth) { assistant.endComparison() }
                return true
            }
            let canGoBack = assistant.phase == .failed && !assistant.versions.isEmpty
            if assistant.phase == .working || canGoBack { withAnimation(.smooth) { assistant.stop() } } else { hide() }
            return true
        }
        if modifiers == .command, key == kVK_ANSI_Comma { assistant.openSettings(); return true }

        switch assistant.phase {
        case .palette: return handlePalette(key, modifiers)
        case .done: return handleResult(key, modifiers, editor: editor)
        case .failed:
            guard key == kVK_Return, assistant.job != nil else { return false }
            withAnimation(.smooth) { assistant.retry() }
            return true
        case .working: return false
        case .choosing:
            switch (key, modifiers) {
            case (kVK_DownArrow, []): assistant.moveReply(by: 1)
            case (kVK_UpArrow, []): assistant.moveReply(by: -1)
            case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): withAnimation(.smooth(duration: 0.2)) { assistant.pickReply(assistant.replyIndex) }
            case (kVK_ANSI_R, .command): withAnimation(.smooth) { assistant.retry() }
            default:
                guard modifiers == .command, let index = Self.digits.firstIndex(of: key) else { return false }
                withAnimation(.smooth(duration: 0.2)) { assistant.pickReply(index) }
            }
            return true
        }
    }

    private func handlePalette(_ key: Int, _ modifiers: NSEvent.ModifierFlags) -> Bool {
        switch key {
        case kVK_DownArrow: move(1)
        case kVK_UpArrow: move(-1)
        case kVK_ANSI_E where modifiers == .command && assistant.screenApp != nil: Settings.shared.usesScreen.toggle()
        case kVK_Return, kVK_ANSI_KeypadEnter:
            withAnimation(.smooth(duration: 0.35)) {
                if modifiers == .command, case .custom(let text)? = assistant.rows.last {
                    assistant.startCustom(text)
                } else {
                    assistant.runHighlighted()
                }
            }
        default:
            guard modifiers == .command, let index = Self.digits.firstIndex(of: key), assistant.rows.indices.contains(index)
            else { return false }
            withAnimation(.smooth(duration: 0.35)) { assistant.choose(assistant.rows[index]) }
        }
        return true
    }

    private func handleResult(_ key: Int, _ modifiers: NSEvent.ModifierFlags, editor: NSTextView?) -> Bool {
        if let rival = assistant.rival {
            switch (key, modifiers) {
            case (kVK_LeftArrow, []): withAnimation(.smooth(duration: 0.2)) { assistant.pick(assistant.rivalled) }
            case (kVK_RightArrow, []): withAnimation(.smooth(duration: 0.2)) { assistant.pick(rival.version) }
            case (kVK_Return, []), (kVK_Return, .command): replace()
            case (kVK_ANSI_C, .command) where (editor?.selectedRange().length ?? 0) == 0: withAnimation(.smooth) { assistant.copyResult() }
            case (kVK_ANSI_D, .command): withAnimation(.smooth) { assistant.showsChanges.toggle() }
            default: return false
            }
            return true
        }
        switch (key, modifiers) {
        case (kVK_Return, .command): replace()
        case (kVK_Return, []):
            if assistant.followUp.trimmingCharacters(in: .whitespaces).isEmpty { replace() } else {
                withAnimation(.smooth) { assistant.submitFollowUp() }
            }
        case (kVK_ANSI_C, .command) where (editor?.selectedRange().length ?? 0) == 0:
            withAnimation(.smooth) { assistant.copyResult() }
        case (kVK_ANSI_R, .command): withAnimation(.smooth) { assistant.retry() }
        case (kVK_ANSI_D, .command) where assistant.canShowDiff:
            withAnimation(.smooth) { assistant.showsChanges.toggle() }
        case (kVK_ANSI_K, .command): withAnimation(.smooth(duration: 0.4)) { assistant.compare() }
        case (kVK_ANSI_LeftBracket, .command): withAnimation(.smooth) { assistant.showVersion(assistant.versionIndex - 1) }
        case (kVK_ANSI_RightBracket, .command): withAnimation(.smooth) { assistant.showVersion(assistant.versionIndex + 1) }
        default: return false
        }
        return true
    }

    private func move(_ step: Int) {
        assistant.moveHighlight(by: step)
    }

    private static let digits = [
        kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9,
    ]
}
