import AppKit
import ApplicationServices
import M8WriteCore
import ScreenCaptureKit
import Vision

/// Reads the text in the window in front, only when the person asks for an answer that needs it.
nonisolated enum ScreenReader {
    enum Problem: LocalizedError {
        case secret, password(String), needsRecording(String), unclear(String), changed(String), another(String), empty(String)

        var errorDescription: String? {
            switch self {
            case .secret: "M8 Write does not read password apps."
            case .password(let app): "There is a password field in the \(app) window, so M8 Write does not take a picture of it."
            case .unclear(let app): "M8 Write cannot tell which \(app) window is in front, so it read none."
            case .changed(let app): "The \(app) window changed while M8 Write was reading it. Try again."
            case .another(let app): "The \(app) window no longer shows what it did when you opened M8 Write. Close this and open M8 Write there again."
            case .needsRecording(let app): "\(app) does not tell M8 Write what is in its window. Allow Screen Recording for M8 Write in System Settings, then try again. The picture is turned into text on this Mac and never leaves it."
            case .empty(let app): "M8 Write found no text in the \(app) window."
            }
        }
    }

    private static let secretApps = ["com.1password", "com.agilebits", "com.apple.Passwords", "com.apple.keychainaccess", "com.bitwarden", "com.dashlane", "com.lastpass", "org.keepassxc", "in.sinew.Enpass", "me.proton.pass", "com.markmcguill.strongbox", "com.hicknhacksoftware.MacPass", "com.keepersecurity", "com.nordpass", "com.nordsec.nordpass", "com.siber.roboform"]

    /// The same managers as web pages. Only the title gives them away.
    private static let secretTitles = ["1password", "bitwarden", "lastpass", "dashlane", "keeper vault", "proton pass", "google password manager"]

    static func isSecret(title: String) -> Bool { secretTitles.contains(where: title.lowercased().contains) }

    static func canRead(_ app: NSRunningApplication?) -> Bool {
        guard let id = app?.bundleIdentifier, app?.processIdentifier != getpid() else { return false }
        return !secretApps.contains { id.lowercased().hasPrefix($0.lowercased()) }
    }

    /// `asked` is the one that was in front when the person asked.
    static func read(_ app: NSRunningApplication, window asked: Window?) async throws -> ScreenText {
        guard canRead(app) else { throw Problem.secret }
        let name = app.localizedName ?? "this app", process = app.processIdentifier
        guard let asked else { throw Problem.unclear(name) }
        let walking = Task.detached { walk(process, expecting: asked) }
        let found = await withTaskCancellationHandler { await walking.value } onCancel: { walking.cancel() }
        try Task.checkCancellation()
        // Another tab or window may have come up meanwhile, and then the text could be a mix of both.
        let isSame = { @Sendable in await Task.detached { isStill(found, in: process) }.value }
        guard found.isExpected else { throw Problem.another(name) }
        guard found.window != nil else { throw Problem.unclear(name) }
        guard await isSame() else { throw Problem.changed(name) }
        if isSecret(title: found.title) { throw Problem.secret }
        // A handful of letters is only the title bar. Then a picture says more.
        if found.lines.letters >= 80 { return ScreenText(app: name, title: found.title, text: found.lines.text) }
        if found.hasPassword { throw Problem.password(name) }
        guard CGPreflightScreenCaptureAccess() else {
            if found.lines.letters > 0, found.hasField { return ScreenText(app: name, title: found.title, text: found.lines.text) }
            try Task.checkCancellation()
            CGRequestScreenCaptureAccess()
            throw Problem.needsRecording(name)
        }
        guard let text = try await recognise(process, title: found.title, frame: found.frame, isSame: isSame) else { throw Problem.unclear(name) }
        try Task.checkCancellation()
        guard text.count(where: \.isLetter) > 0 else { throw Problem.empty(name) }
        return ScreenText(app: name, title: found.title, text: text)
    }

    // MARK: Accessibility

    struct Window: @unchecked Sendable {
        var element: AXUIElement
        var title: String

        /// The same window can show another tab. Counters of new messages, as in “(3) Chat” and “Chat - 2 new items”, come and go and do not matter.
        func shows(_ other: Window) -> Bool {
            CFEqual(element, other.element) && Self.name(title) == Self.name(other.title)
        }

        private static func name(_ title: String) -> String {
            title.replacing(/^(?:[!*•●]\s+)?(?:[(\[]\d{1,3}\+?[)\]]\s*)?(?:[!*•●]\s+)?|[\s\-–—|]*\d+ new (?:items?|messages?|notifications?)$/, with: "").trimmingCharacters(in: .whitespaces)
        }
    }

    private struct Found: Sendable {
        var window: Window?
        var isExpected = true
        var title = "", lines = ScreenLines(), hasField = false, hasPassword = false
        /// Measured from the top of the main screen, as window pictures are.
        var frame: CGRect?
    }

    private static let skipped: Set<String> = [kAXMenuBarRole, kAXMenuRole, kAXToolbarRole, kAXScrollBarRole, kAXSplitterRole, kAXGrowAreaRole]

    /// Goes through the window from its end. Large ones have thousands of parts, and each costs a question to the other app.
    private static func walk(_ process: pid_t, expecting asked: Window) -> Found {
        var found = Found()
        guard let window = front(process) else { return found }
        found.title = title(of: window)
        let now = Window(element: window, title: found.title)
        found.window = now
        if !asked.shows(now) { found.isExpected = false; return found }
        let frame = frame(position: value(window, kAXPositionAttribute), size: value(window, kAXSizeAttribute))
        found.frame = frame
        let end = ContinuousClock.now + .seconds(1.2)
        let names = [
            kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXChildrenAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXFocusedAttribute,
        ] as CFArray
        // Each part comes with the area it can be seen in, which scroll views narrow down.
        var stack = [(window, frame)], seen = 0
        while let (next, area) = stack.popLast(), seen < 6000, !found.lines.isFull, ContinuousClock.now < end, !Task.isCancelled {
            seen += 1
            AXUIElementSetMessagingTimeout(next, 0.3)
            var out: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(next, names, [], &out) == .success, let all = out as? [AnyObject], all.count == 7 else { continue }
            let role = all[0] as? String ?? "", subrole = all[1] as? String
            // Before anything else is asked, so that a password is never even read.
            if subrole == kAXSecureTextFieldSubrole { found.hasPassword = true; continue }
            if skipped.contains(role) { continue }
            // Messages that are scrolled away are not on the screen.
            let own = Self.frame(position: all[4], size: all[5])
            if let area, let own, own.width > 0, own.height > 0, !own.intersects(area) { continue }
            let title = all[2] as? String ?? ""
            switch role {
            case kAXStaticTextRole:
                let text = value(next, kAXValueAttribute) as? String ?? ""
                // A long message can begin or end far outside the visible part.
                let isCut = if let area, let own { own.minY < area.minY - 2 || own.maxY > area.maxY + 2 || own.minX < area.minX - 2 || own.maxX > area.maxX + 2 } else { false }
                found.lines.add(isCut && text.utf16.count > 400 ? visibleText(next, limit: 0) : text)
                continue
            case kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole:
                let isFocused = all[6] as? Bool == true, text = visibleText(next)
                if isFocused { found.hasField = true }
                if !text.isEmpty { found.lines.add(isFocused ? "[The author's draft so far: \(text)]" : text) }
                continue
            default: break
            }
            // The last child is taken first.
            let children = all[3] as? [AXUIElement] ?? []
            if children.isEmpty { if title.count > 1 { found.lines.add(title) } } else {
                let inner = role == kAXScrollAreaRole ? own.map { area?.intersection($0) ?? $0 } ?? area : area
                stack += children.map { ($0, inner) }
            }
        }
        return found
    }

    /// A field can hold a long document, of which the person sees a part. When the app does not say which, only a short one counts as seen.
    private static func visibleText(_ element: AXUIElement, limit: Int = 3000) -> String {
        var out: CFTypeRef?, range = CFRange()
        if let visible = value(element, kAXVisibleCharacterRangeAttribute), CFGetTypeID(visible) == AXValueGetTypeID(), AXValueGetValue(visible as! AXValue, .cfRange, &range) {
            if AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, visible, &out) == .success, let text = out as? String { return text }
            let text = (value(element, kAXValueAttribute) as? String ?? "") as NSString
            guard range.location >= 0, range.length >= 0, range.location <= text.length else { return "" }
            return text.substring(with: NSRange(location: range.location, length: min(range.length, text.length - range.location)))
        }
        let text = value(element, kAXValueAttribute) as? String ?? ""
        return text.utf16.count <= limit ? text : ""
    }

    static func title(of window: AXUIElement) -> String { value(window, kAXTitleAttribute) as? String ?? "" }

    static func front(_ process: pid_t) -> AXUIElement? {
        let root = AXUIElementCreateApplication(process)
        AXUIElementSetMessagingTimeout(root, 0.3)
        guard let window = element(root, kAXFocusedWindowAttribute) ?? element(root, kAXMainWindowAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(window, 0.3)
        return window
    }

    private static func isStill(_ found: Found, in process: pid_t) -> Bool {
        guard let old = found.window else { return true }
        return front(process).map { Window(element: $0, title: title(of: $0)).shows(old) } ?? false
    }

    private static func value(_ element: AXUIElement, _ name: String) -> AnyObject? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func element(_ parent: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = value(parent, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func frame(position: AnyObject?, size: AnyObject?) -> CGRect? {
        guard let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin), AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }

    // MARK: Picture

    /// `nil` when it is not certain that the picture would show the window that Accessibility described.
    private static func recognise(_ process: pid_t, title: String, frame: CGRect?, isSame: @Sendable () async -> Bool) async throws -> String? {
        guard let frame else { return nil }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        var windows = content.windows.filter {
            $0.owningApplication?.processID == process && $0.windowLayer == 0
                && abs($0.frame.minX - frame.minX) < 3 && abs($0.frame.minY - frame.minY) < 3 && abs($0.frame.width - frame.width) < 3 && abs($0.frame.height - frame.height) < 3
        }
        if windows.count > 1 { windows = windows.filter { $0.title == title } }
        guard windows.count == 1, let window = windows.first else { return nil }
        guard await isSame() else { return nil }
        try Task.checkCancellation()
        let settings = SCStreamConfiguration()
        settings.width = Int(window.frame.width * 2)
        settings.height = Int(window.frame.height * 2)
        settings.showsCursor = false
        let picture = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: settings)
        guard await isSame() else { return nil }
        try Task.checkCancellation()
        var request = RecognizeTextRequest()
        request.automaticallyDetectsLanguage = true
        request.usesLanguageCorrection = false
        var lines = ScreenLines()
        for line in try await request.perform(on: picture).reversed() { lines.add(line.topCandidates(1).first?.string ?? "") }
        return lines.text
    }
}
