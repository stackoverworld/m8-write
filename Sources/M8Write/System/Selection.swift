import AppKit
import ApplicationServices
import Carbon.HIToolbox
import M8WriteCore

struct CapturedSelection {
    var text: String
    var app: NSRunningApplication?
    /// Screen rectangle of the selection in AppKit coordinates.
    var anchor: CGRect?
    /// Screen rectangle of the whole field.
    var field: CGRect?
    fileprivate var element: AXUIElement?
    fileprivate var range: CFRange?
    /// The window the text was in, or that a reply is for.
    fileprivate(set) var window: ScreenReader.Window?
    fileprivate var source = Source.accessibility

    fileprivate enum Source { case accessibility, clipboard }

    /// Code editors copy the whole line of every cursor when nothing is selected, and the copy looks the same as selected lines.
    var mayBeUnselected: Bool { source == .clipboard && (range?.length ?? 0) == 0 && text.last?.isNewline == true }

    init(text: String, app: NSRunningApplication? = nil, anchor: CGRect? = nil) {
        self.text = text
        self.app = app
        self.anchor = anchor
    }
}

enum SelectionError: LocalizedError {
    case noPermission, appNotAllowed(String), secureField, secret, clipboardUnreadable, unreadable, interrupted

    var errorDescription: String? {
        switch self {
        case .noPermission: "M8 Write needs Accessibility access to read and replace text."
        case .appNotAllowed(let name): "macOS does not let M8 Write work in \(name). Allow it in System Settings under Accessibility."
        case .secureField: "macOS protects this field like a password, so M8 Write will not read it."
        case .secret: "This may be a password, so M8 Write will not use it."
        case .clipboardUnreadable: "M8 Write could not save everything on your clipboard, so it left it alone."
        case .unreadable: "This app did not hand over the selected text."
        case .interrupted: "Something else happened while M8 Write was reading the text. Try again."
        }
    }
}

enum Replacement: Equatable {
    case pasted
    /// Nothing was changed. The reason is ready to show.
    case held(String)
}

enum Accessibility {
    #if DEBUG
    static var pretended: Bool?
    static var isTrusted: Bool { pretended ?? AXIsProcessTrusted() }
    #else
    static var isTrusted: Bool { AXIsProcessTrusted() }
    #endif

    /// Since macOS 27.3 a person can allow single apps, and the general check still says yes.
    static func isAllowed(in app: NSRunningApplication) -> Bool {
        guard #available(macOS 27.3, *), let id = app.bundleIdentifier else { return isTrusted }
        return AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionTargetBundleIdentifier: id] as CFDictionary)
    }

    /// Shows the system prompt and adds M8 Write to the list in System Settings.
    static func request() {
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// These notice a reader and change how they look and work, as for a blind person.
    private static let keepAsleep = ["com.microsoft.VSCode", "com.vscodium", "com.todesktop.", "com.exafunction.windsurf"]
    private static var awake: Set<pid_t> = []

    /// Electron apps describe their text fields only to those who ask. `true` when this one has just been asked and needs a moment.
    static func wake(_ app: NSRunningApplication) -> Bool {
        let id = app.bundleIdentifier ?? ""
        guard !keepAsleep.contains(where: id.hasPrefix), awake.insert(app.processIdentifier).inserted else { return false }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.3)
        return AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
    }

    static func openSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

enum Selection {
    /// Reading and pasting both borrow the clipboard, so only one of them may run at a time.
    private static let clipboardLock = AsyncLock()

    static func capture() async throws -> CapturedSelection {
        guard Accessibility.isTrusted else { throw SelectionError.noPermission }
        // The app may still be reading the last result from the clipboard.
        let asked = NSWorkspace.shared.frontmostApplication
        await clipboardLock.run {}
        guard let app = asked else { return CapturedSelection(text: "") }
        guard isFrontmost(app) else { throw SelectionError.interrupted }
        guard Accessibility.isAllowed(in: app) else { throw SelectionError.appNotAllowed(app.localizedName ?? "this app") }
        // ⌘C in a password manager can copy the password of the entry in a list, with no field that would warn of it.
        guard app.processIdentifier == getpid() || app.bundleIdentifier == nil || ScreenReader.canRead(app) else { throw SelectionError.secret }

        var element: AXUIElement?
        let isWaking = Accessibility.wake(app)
        element = try focusedElement(of: app)
        for _ in 0..<8 where isWaking && element == nil {
            await pause(milliseconds: 40)
            element = try focusedElement(of: app)
        }
        try refusePasswordField(element)

        var described = ""
        var selection = CapturedSelection(text: "", app: app)
        selection.element = element
        selection.window = ScreenReader.front(app.processIdentifier).map { ScreenReader.Window(element: $0, title: ScreenReader.title(of: $0)) }
        if let element {
            selection.range = selectedRange(element)
            selection.anchor = selectionBounds(element)
            selection.field = frame(of: element)
            described = string(element, kAXSelectedTextAttribute) ?? ""
            // Web pages can leave out line breaks here, and only a copy has them all.
            let isWeb = attribute(element, "AXDOMClassList") != nil
            if !described.isEmpty, !isWeb {
                selection.text = described
                return selection
            }
            // Without this, ⌘C with nothing selected beeps, and code editors copy the whole line.
            if described.isEmpty, isWeb ? hasNoSelection(onPageOf: element) : reportsEmptySelection(element) { return selection }
        }
        if isPasswordPage(in: app) {
            guard !described.isEmpty else { throw SelectionError.secret }
            selection.text = described
            return selection
        }
        selection.source = .clipboard
        selection.text = try await clipboardLock.run { try await copySelection(from: app, expecting: described.isEmpty ? nil : described) }?.text ?? ""
        if selection.text.isEmpty, !described.isEmpty { (selection.source, selection.text) = (.accessibility, described) }
        if selection.text.isEmpty, let range = selection.range, range.length > 0 { throw SelectionError.unreadable }
        // With nothing selected there is no text to protect, and the person can still write something new.
        guard selection.text.isEmpty || isSamePlace(selection, in: app) else { throw SelectionError.interrupted }
        return selection
    }

    /// The page of a password manager may copy more than what is selected, so ⌘C never goes there.
    private static func isPasswordPage(in app: NSRunningApplication) -> Bool {
        ScreenReader.front(app.processIdentifier).map { ScreenReader.isSecret(title: ScreenReader.title(of: $0)) } ?? false
    }

    // MARK: The whole field

    /// In a terminal, everything means the whole session.
    private static let terminals = ["com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm", "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio", "dev.commandline.waveterm", "com.cmuxterm"]

    /// Code editors have a terminal inside, and most of them draw it with xterm.js.
    private static func isTerminal(_ app: NSRunningApplication, _ element: AXUIElement?) -> Bool {
        terminals.contains { app.bundleIdentifier?.hasPrefix($0) == true }
            || element.flatMap { attribute($0, "AXDOMClassList") as? [String] }?.contains { $0.hasPrefix("xterm") } == true
    }

    /// Selects all the text in the field, so the person sees what a second double tap would fix. Leaves documents alone that are too long for one request.
    static func selectAll(from selection: CapturedSelection) async -> Bool {
        guard selection.text.isEmpty, let app = selection.app, let element = selection.element, isTextField(element),
              !isTerminal(app, element),
              let count = attribute(element, kAXNumberOfCharactersAttribute) as? Int ?? string(element, kAXValueAttribute)?.utf16.count,
              (1...20_000).contains(count)
        else { return false }
        await waitForModifiersReleased()
        guard !Task.isCancelled, isSamePlace(selection, in: app) else { return false }
        // Asking the field itself cannot reach anything around it. Web editors often ignore that, and there ⌘A stays inside the field that has the cursor.
        var whole = CFRange(location: 0, length: count)
        if let value = AXValueCreate(.cfRange, &whole), AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value) == .success {
            await pause(milliseconds: 60)
            if let now = selectedRange(element), now.location == 0, now.length == count { return true }
        }
        guard !Task.isCancelled, isFrontmost(app), let focused = try? focusedElement(of: app), CFEqual(focused, element) else { return false }
        press(CGKeyCode(kVK_ANSI_A))
        return true
    }

    private static func isTextField(_ element: AXUIElement) -> Bool {
        guard let role = string(element, kAXRoleAttribute), [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role) else { return false }
        var canChange = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, kAXValueAttribute as CFString, &canChange) == .success && canChange.boolValue
    }

    // MARK: Pasting

    /// Pastes only while the same text is still selected in the same place. Comes back once the clipboard is free again, which is some time after `onPaste`.
    static func replace(_ selection: CapturedSelection, with text: String, onPaste: @escaping () -> Void) async throws -> Replacement {
        try await clipboardLock.run { try await paste(text, over: selection, onPaste: onPaste) }
    }

    private static func paste(_ text: String, over selection: CapturedSelection, onPaste: () -> Void) async throws -> Replacement {
        guard let app = selection.app, !app.isTerminated else { return .held("The original app is closed") }
        // A terminal pastes at its prompt and not over the selection, and there a line break can run the line before it.
        if isTerminal(app, selection.element), !selection.text.isEmpty || text.contains(where: \.isNewline) { return .held("M8 Write does not paste this into a terminal") }
        if selection.text.isEmpty, selection.range?.length != 0 {
            // An app that says nothing about the cursor may have text selected, and pasting would erase it.
            return .held("M8 Write cannot see the cursor in this app")
        }
        // The same words can be selected in two windows, and the copied text alone does not tell which one this is.
        guard selection.element != nil || selection.window != nil else { return .held("This app does not tell which window is in use") }
        await waitForModifiersReleased()
        try Task.checkCancellation()
        if !isFrontmost(app) {
            app.activate()
            for _ in 0..<20 where !isFrontmost(app) { try await Task.sleep(for: .milliseconds(25)) }
        }
        guard Accessibility.isAllowed(in: app) else { throw SelectionError.appNotAllowed(app.localizedName ?? "this app") }
        guard isSamePlace(selection, in: app) else { return .held("The selection changed") }
        var copied: Copied?
        if selection.source == .clipboard {
            // Copying again is the only way to look at the selection in apps that do not describe it.
            copied = try await copySelection(from: app, expecting: selection.text, withLook: Settings.shared.keepsFormatting)
            guard copied?.text ?? "" == selection.text else { return .held("The selection changed") }
        } else if !selection.text.isEmpty, Settings.shared.keepsFormatting {
            // Only the clipboard tells what is bold. Without it, the text still goes in, just plain.
            copied = try await copyLook(of: selection, in: app)
            try Task.checkCancellation()
        }
        let formatted = Settings.shared.keepsFormatting ? copied.flatMap { FormattedText(text, over: selection.text, copied: $0) } : nil

        let board = NSPasteboard.general
        guard let saved = PasteboardSnapshot(board) else { throw SelectionError.clipboardUnreadable }
        try Task.checkCancellation()
        // Keeps the borrowed text off other devices that share the clipboard.
        board.prepareForNewContents(with: .currentHostOnly)
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if let formatted { item.setData(formatted.data, forType: formatted.type) }
        item.markTransient()
        let isWritten = board.writeObjects([item])
        let ours = board.changeCount

        // The place is checked first, because the other app can take its time to answer and the clipboard can change meanwhile.
        guard isWritten, isSamePlace(selection, in: app),
              board.string(forType: .string) == text, board.changeCount == ours, isFrontmost(app)
        else {
            if board.changeCount == ours { saved.restore(to: board) }
            return .held("The selection changed")
        }
        press(CGKeyCode(kVK_ANSI_V))
        onPaste()
        // Apps read the clipboard some time after the key press and give no signal when they are done.
        // A cancelled task must still wait, or the app would paste the restored contents.
        await pause(milliseconds: 500)
        if board.changeCount == ours { saved.restore(to: board) }
        return .pasted
    }

    /// Whether the cursor is still where the text was read. Never waits, so it can run right before a key press.
    private static func isSamePlace(_ selection: CapturedSelection, in app: NSRunningApplication) -> Bool {
        guard isFrontmost(app) else { return false }
        guard let old = selection.element else {
            // With no field to compare, only the copied text can prove the place, so there has to be some.
            return !selection.text.isEmpty && !IsSecureEventInputEnabled() && isSameWindow(selection, in: app)
        }
        guard let element = try? focusedElement(of: app), CFEqual(old, element),
              (try? refusePasswordField(element)) != nil
        else { return false }
        if let range = selection.range {
            guard let now = selectedRange(element), now.location == range.location, now.length == range.length else { return false }
        }
        guard selection.source == .accessibility else { return true }
        return (string(element, kAXSelectedTextAttribute) ?? "") == selection.text
    }

    private static func isSameWindow(_ selection: CapturedSelection, in app: NSRunningApplication) -> Bool {
        guard let old = selection.window else { return true }
        return ScreenReader.front(app.processIdentifier).map { CFEqual($0, old.element) } ?? false
    }

    /// `nil` when the app copied nothing. Throws when the clipboard may hold something other than the selection.
    ///
    /// Another program can write to the clipboard at the same moment without any key press. So text that was not expected
    /// has to arrive twice before it counts as the selection. If it does not, the clipboard is not M8 Write's to restore.
    private static func copySelection(from app: NSRunningApplication, expecting expected: String?, withLook: Bool = false) async throws -> Copied? {
        await waitForModifiersReleased()
        try Task.checkCancellation()
        let board = NSPasteboard.general
        guard let saved = PasteboardSnapshot(board) else { throw SelectionError.clipboardUnreadable }
        let person = PersonInput()
        defer { person.stop() }

        guard var copied = try await copyOnce(from: app, watching: person, expecting: expected, withLook: withLook) else { return nil }
        if copied.isSecret {
            _ = restore(saved, after: copied)
            throw SelectionError.secret
        }
        if copied.text != expected {
            guard let again = try await copyAgain(copied, from: app, watching: person, withLook: withLook, saved: saved) else {
                throw SelectionError.interrupted
            }
            copied = again
        }
        guard restore(saved, after: copied), !person.didAct, isFrontmost(app) else { throw SelectionError.interrupted }
        return copied
    }

    /// Copies a selection whose text is already known, only to see what is bold in it. `nil` when that did not work, which costs no more than the look.
    private static func copyLook(of selection: CapturedSelection, in app: NSRunningApplication) async throws -> Copied? {
        await waitForModifiersReleased()
        let board = NSPasteboard.general
        guard !Task.isCancelled, isSamePlace(selection, in: app), !isPasswordPage(in: app), let saved = PasteboardSnapshot(board) else { return nil }
        let person = PersonInput()
        defer { person.stop() }
        guard let copied = try? await copyOnce(from: app, watching: person, expecting: selection.text, withLook: true) else { return nil }
        if copied.isSecret {
            _ = restore(saved, after: copied)
            throw SelectionError.secret
        }
        // Apps add or drop a line break at the end. Any other text may be someone else's, unless it comes again.
        let letters: (String) -> String = { $0.filter { !$0.isWhitespace } }
        if letters(copied.text) != letters(selection.text) {
            guard let again = try await copyAgain(copied, from: app, watching: person, withLook: false, saved: saved) else { return nil }
            _ = restore(saved, after: again)
            return nil
        }
        guard restore(saved, after: copied), !person.didAct else { return nil }
        return copied
    }

    /// `nil` when the same text does not arrive a second time. The old contents are back then, unless the new ones may be someone else's.
    private static func copyAgain(_ first: Copied, from app: NSRunningApplication, watching person: PersonInput, withLook: Bool, saved: PasteboardSnapshot) async throws -> Copied? {
        guard !person.didAct, let again = try? await copyOnce(from: app, watching: person, expecting: nil, withLook: withLook) else {
            _ = restore(saved, after: first)
            return nil
        }
        if again.isSecret {
            _ = restore(saved, after: again)
            throw SelectionError.secret
        }
        if again.text == first.text { return again }
        // The person has moved the selection, so both copies came from here.
        if person.didAct { _ = restore(saved, after: again) }
        return nil
    }

    /// Puts the old contents back, unless someone has copied something new in the meantime.
    private static func restore(_ saved: PasteboardSnapshot, after copied: Copied) -> Bool {
        let board = NSPasteboard.general
        guard board.changeCount == copied.changeCount else { return false }
        saved.restore(to: board)
        return true
    }

    /// Leaves the copied text on the clipboard. `nil` when nothing arrived there.
    private static func copyOnce(from app: NSRunningApplication, watching person: PersonInput, expecting expected: String?, withLook: Bool) async throws -> Copied? {
        // Another tab may have come up since the text was read.
        guard !isPasswordPage(in: app) else { throw SelectionError.secret }
        // That can take a while, and macOS tells which app is in front only once the main queue has moved on.
        await pause(milliseconds: 1)
        guard isFrontmost(app), !person.didAct else { throw SelectionError.interrupted }
        let board = NSPasteboard.general
        let before = board.changeCount
        press(CGKeyCode(kVK_ANSI_C))
        for _ in 0..<25 {
            await pause(milliseconds: 20)
            guard board.changeCount != before else { continue }
            let arrival = ProcessInfo.processInfo.systemUptime
            // Some apps empty the clipboard first and fill it a moment later. Also lets a key press just made arrive here.
            await pause(milliseconds: 20)
            for _ in 0..<4 where board.string(forType: .string) == nil { await pause(milliseconds: 20) }
            // Some apps write in several steps.
            var count = board.changeCount
            for _ in 0..<5 {
                await pause(milliseconds: 10)
                if board.changeCount == count { break }
                count = board.changeCount
            }
            // The count comes first, so whatever is written from here on is noticed before the old contents go back.
            var copied = Copied(text: board.string(forType: .string) ?? "", changeCount: count)
            copied.isSecret = board.types?.contains(.init("org.nspasteboard.ConcealedType")) == true
            // The person may have copied something. Then the clipboard is theirs and stays as it is. A click after the text had arrived, or with the expected text there, only led elsewhere.
            guard !person.mayHaveCopied, !person.didClick(before: arrival) || copied.text == expected else { throw SelectionError.interrupted }
            guard withLook else { return copied }
            // A huge one would take too long to go through.
            if board.availableType(from: [.rtf]) != nil {
                copied.rtf = board.data(forType: .rtf).flatMap { $0.count < 1_000_000 ? $0 : nil }
            } else {
                copied.html = board.string(forType: .html).flatMap { $0.utf8.count < 300_000 ? $0 : nil }
            }
            return copied
        }
        if person.didAct || !isFrontmost(app) { throw SelectionError.interrupted }
        return nil
    }

    private static func isFrontmost(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    /// Keys still held from the shortcut would turn ⌘C into another shortcut.
    private static func waitForModifiersReleased() async {
        let held: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        for _ in 0..<50 where !NSEvent.modifierFlags.isDisjoint(with: held) { await pause(milliseconds: 20) }
    }

    /// Unlike `Task.sleep`, takes its full time in a cancelled task.
    private static func pause(milliseconds: Int) async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { continuation.resume() }
        }
    }

    private static func press(_ key: CGKeyCode) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Accessibility tree

    private static func focusedElement(of app: NSRunningApplication) throws -> AXUIElement? {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // The default of six seconds would freeze M8 Write while the other app hangs.
        AXUIElementSetMessagingTimeout(root, 0.3)
        var value: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &value)
        if status == .apiDisabled { throw SelectionError.appNotAllowed(app.localizedName ?? "this app") }
        guard status == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        let element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.3)
        return element
    }

    /// macOS turns on secure input while a password field has the keyboard. When the field cannot be examined, that alone is enough to stop.
    private static func refusePasswordField(_ element: AXUIElement?) throws {
        guard let element else {
            if IsSecureEventInputEnabled() { throw SelectionError.secureField }
            return
        }
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &value) {
        case .success:
            if value as? String == kAXSecureTextFieldSubrole { throw SelectionError.secureField }
        default:
            if IsSecureEventInputEnabled() { throw SelectionError.secureField }
        }
    }

    private static func reportsEmptySelection(_ element: AXUIElement) -> Bool {
        guard let range = selectedRange(element), range.length == 0,
              let count = attribute(element, kAXNumberOfCharactersAttribute) as? Int
        else { return false }
        return count > 0
    }

    /// In a browser the field can be empty while something on the page around it is selected.
    private static func hasNoSelection(onPageOf element: AXUIElement) -> Bool {
        guard let range = attribute(element, "AXSelectedTextMarkerRange") else { return reportsEmptySelection(element) }
        var text: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString, range, &text) == .success else { return false }
        return (text as? String ?? "").isEmpty
    }

    private static func selectedRange(_ element: AXUIElement) -> CFRange? {
        guard let value = attribute(element, kAXSelectedTextRangeAttribute), CFGetTypeID(value) == AXValueGetTypeID()
        else { return nil }
        var range = CFRange()
        return AXValueGetValue(value as! AXValue, .cfRange, &range) ? range : nil
    }

    private static func selectionBounds(_ element: AXUIElement) -> CGRect? {
        selectedRange(element).flatMap { bounds($0, in: element) }
    }

    private static func bounds(_ range: CFRange, in element: AXUIElement) -> CGRect? {
        var range = range
        guard let parameter = AXValueCreate(.cfRange, &range) else { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, parameter, &out) == .success,
            let out, CFGetTypeID(out) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(out as! AXValue, .cgRect, &rect), rect.origin != .zero
        else { return nil }
        return onScreen(rect)
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = attribute(element, kAXPositionAttribute), let size = attribute(element, kAXSizeAttribute),
              CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &rect.origin), AXValueGetValue(size as! AXValue, .cgSize, &rect.size) else { return nil }
        return onScreen(rect)
    }

    /// Accessibility measures from the top of the main screen, AppKit from its bottom.
    private static func onScreen(_ rect: CGRect) -> CGRect? {
        guard rect.height > 0, let main = NSScreen.screens.first else { return nil }
        var rect = rect
        rect.origin.y = main.frame.maxY - rect.maxY
        return NSScreen.screens.contains { $0.frame.intersects(rect) } ? rect : nil
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }
}

/// Notices keys and clicks made by the person, as opposed to the ones M8 Write sends.
private final class PersonInput {
    private(set) var didAct = false
    private(set) var mayHaveCopied = false
    /// It can be on a Copy button or in a context menu.
    private var firstClick: TimeInterval?
    func didClick(before time: TimeInterval) -> Bool { firstClick.map { $0 < time } ?? false }
    private var monitor: Any?

    init() {
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) != Int64(getpid()) else { return }
            self?.didAct = true
            if event.type != .keyDown { if self?.firstClick == nil { self?.firstClick = event.timestamp } } else if event.modifierFlags.contains(.command), Int(event.keyCode) != kVK_Tab { self?.mayHaveCopied = true }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Runs one operation at a time, in order.
final class AsyncLock {
    private var isLocked = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ work: () async throws -> T) async rethrows -> T {
        if isLocked { await withCheckedContinuation { waiting.append($0) } } else { isLocked = true }
        defer { if waiting.isEmpty { isLocked = false } else { waiting.removeFirst().resume() } }
        return try await work()
    }
}

extension NSPasteboardItem {
    /// Asks clipboard managers not to record this item. See nspasteboard.org.
    fileprivate func markTransient() {
        setData(Data(), forType: .init("org.nspasteboard.TransientType"))
        setData(Data(), forType: .init("org.nspasteboard.AutoGeneratedType"))
    }
}

struct PasteboardSnapshot {
    private let items: [[NSPasteboard.PasteboardType: Data]]

    /// `nil` when something on the clipboard could not be read, so it could not be put back either.
    init?(_ board: NSPasteboard) {
        guard board.accessBehavior != .alwaysDeny else { return nil }
        let count = board.changeCount
        let hasContents = !(board.types ?? []).isEmpty
        guard let found = board.pasteboardItems, !found.isEmpty || !hasContents else { return nil }
        var items: [[NSPasteboard.PasteboardType: Data]] = []
        for item in found {
            var types: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                guard let data = item.data(forType: type) else { return nil }
                types[type] = data
            }
            items.append(types)
        }
        guard board.changeCount == count else { return nil }
        self.items = items
    }

    func restore(to board: NSPasteboard) {
        // Nothing tells whether the old contents were meant for this Mac only, so they stay on it.
        board.prepareForNewContents(with: .currentHostOnly)
        let copies = items.filter { !$0.isEmpty }.map { types in
            let item = NSPasteboardItem()
            for (type, data) in types { item.setData(data, forType: type) }
            item.markTransient()
            return item
        }
        if !copies.isEmpty { board.writeObjects(copies) }
    }
}

enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
