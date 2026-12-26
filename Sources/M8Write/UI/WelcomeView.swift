import M8WriteCore
import SwiftUI

struct WelcomeView: View {
    static let size = CGSize(width: 580, height: 550)
    private static let last = 3
    var finish: () -> Void
    @State var step = 0
    @State private var isTrusted = Accessibility.isTrusted
    @State private var engineSheet: EngineSheet?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                switch step {
                case 0: intro.transition(slide)
                case 1: access.transition(slide)
                case 2: engine.transition(slide)
                default: ready.transition(slide)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            footer
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .background(alignment: .top) {
            Theme.ink
                .opacity(0.26)
                .mask { LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom) }
                .frame(height: 340)
                .ignoresSafeArea()
        }
        // Level with the window buttons.
        .overlay(alignment: .top) { dots.frame(height: 32).ignoresSafeArea() }
        .tint(Theme.accent)
        .task {
            while !Task.isCancelled {
                let now = Accessibility.isTrusted
                if now != isTrusted { withAnimation(.smooth(duration: 0.3)) { isTrusted = now } }
                try? await Task.sleep(for: .milliseconds(700))
            }
        }
    }

    private var slide: AnyTransition { reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)) }

    private func go(_ delta: Int) { withAnimation(.smooth(duration: 0.35)) { step += delta } }

    // MARK: Around the pages

    private var footer: some View {
        HStack(spacing: 16) {
            if step > 0 { Button("Back") { go(-1) }.buttonStyle(.glass).tint(nil) }
            Spacer()
            let needsAccess = step == 1 && !isTrusted
            if needsAccess { Button("Not Now") { go(1) }.buttonStyle(.plain).foregroundStyle(.secondary) }
            Button(step == 0 ? "Get Started" : needsAccess ? "Open System Settings" : step < Self.last ? "Continue" : "Done") {
                if needsAccess {
                    Accessibility.request()
                    Accessibility.openSettings()
                } else if step < Self.last { go(1) } else { finish() }
            }
            .buttonStyle(.glassProminent)
            .tint(Theme.button)
            .keyboardShortcut(.defaultAction)
        }
        .controlSize(.large)
        .padding(20)
    }

    private var dots: some View {
        HStack(spacing: 7) {
            ForEach(0...Self.last, id: \.self) { index in
                Capsule()
                    .fill(index == step ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary.opacity(0.2)))
                    .frame(width: index == step ? 18 : 6, height: 6)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Step \(step + 1) of \(Self.last + 1)")
    }

    /// Every page starts at the same height, so nothing jumps between them.
    private func page(_ title: String, _ text: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0) {
            Text(title).font(.system(size: 26, weight: .semibold)).padding(.top, 24)
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 430)
                .padding(.top, 8)
            content()
        }
    }

    private func card(@ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .frame(width: 460, alignment: .leading)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 20, style: .continuous))
    }

    private var line: some View { Rectangle().fill(.primary.opacity(0.08)).frame(height: 1).padding(.leading, 20) }

    // MARK: Pages

    private var intro: some View {
        VStack(spacing: 0) {
            LivingIcon(size: 96).padding(.top, 20)
            Text("Better writing in every app").font(.system(size: 28, weight: .semibold)).padding(.top, 22)
            Text("Select your text, and M8 Write fixes it right where it is.").font(.system(size: 14)).foregroundStyle(.secondary).padding(.top, 8)
            FixDemo(key: Settings.shared.tapKey).padding(.top, 26)
        }
    }

    private var access: some View {
        page(isTrusted ? "Access is on" : "Let M8 Write reach your text",
             isTrusted ? "M8 Write can now read and replace the text you select." : "Without Accessibility access, M8 Write cannot work in other apps.") {
            card {
                HStack(spacing: 12) {
                    LivingIcon(size: 32)
                    Text("M8 Write").font(.system(size: 15, weight: .medium))
                    Spacer()
                    Toggle("Accessibility access", isOn: .constant(isTrusted)).toggleStyle(.switch).labelsHidden().controlSize(.large).allowsHitTesting(false).accessibilityHidden(true)
                }
                .padding(.horizontal, 20)
                .frame(height: 64)
            }
            .overlay { RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.accent.opacity(0.5)) }
            .padding(.top, 24)
            Text(isTrusted ? "You can turn it off in System Settings at any time." : "Turn on this switch in System Settings. If macOS asks which apps M8 Write may control, choose all, or the ones you write in.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).lineLimit(2, reservesSpace: true).frame(width: 420).padding(.top, 12)
            card {
                reason("checkmark.seal", "Fixes and rewrites", "Reads the text you select and puts the result back.")
                line
                reason("bubble.left.and.text.bubble.right", "Replies that fit", "Reads the conversation in front when you ask for a reply.")
                line
                reason("lock", "Only when you ask", "Never looks by itself and skips password fields.")
            }
            .padding(.top, 14)
        }
    }

    private func reason(_ icon: String, _ title: String, _ text: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Theme.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(text).font(.system(size: 13)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var engine: some View {
        page("Choose who does the writing", "Use a plan you already have, or a free model on this Mac.\nYou can change it at any time.") {
            Form { EngineOptions(sheet: $engineSheet) }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                .mask {
                    VStack(spacing: 0) {
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 36)
                    }
                }
        }
    }

    private var ready: some View {
        page(missing.isEmpty ? "You are ready to write" : missing.count == 1 ? "One thing is missing" : "Two things are missing",
             missing.isEmpty ? "Select some text in any app and try it." : (missing + ["Go back to finish."]).joined(separator: " ")) {
            card {
                if let key = Settings.shared.tapKey {
                    if CommandStore.shared.commands.contains(where: { $0.id == Command.fixID }) {
                        move { TapKeys(key: key) } _: { Text("Tap twice to fix"); quiet("With nothing selected, this first selects the whole field. Tap twice again to fix it.") }
                        line
                    }
                    move { TapKeys(key: key, isHeld: true) } _: { Text("Tap, then hold for more"); quiet("Choose a command, say what to change, or ask for a reply.") }
                    line
                } else {
                    if let fix = CommandStore.shared.commands.first(where: { $0.id == Command.fixID })?.hotkey, works(fix) {
                        move { KeyCap(symbol: fix.label, width: 84) } _: { Text("Fix"); quiet("Corrects the text you selected.") }
                        line
                    }
                    if let list = Settings.shared.paletteHotkey, works(list) {
                        move { KeyCap(symbol: list.label, width: 84) } _: { Text("More"); quiet("Choose a command, say what to change, or ask for a reply.") }
                        line
                    }
                }
                move { LogoMark().fill(.primary).frame(width: 24, height: 24) } _: { Text("Find it in the menu bar"); quiet("Commands, settings and history are under this mark.") }
            }
            .padding(.top, 24)
        }
    }

    /// Another app may own the shortcut.
    private func works(_ hotkey: Hotkey) -> Bool { !HotkeyStatus.shared.taken.contains(hotkey) }

    private func quiet(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).fontWeight(.regular).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private func move(@ViewBuilder _ picture: () -> some View, @ViewBuilder _ text: () -> some View) -> some View {
        HStack(spacing: 18) {
            picture().frame(width: 92)
            VStack(alignment: .leading, spacing: 3, content: text).font(.system(size: 15, weight: .medium))
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    private var missing: [String] {
        var out = isTrusted ? [] : ["Accessibility access is off."]
        // Reading the revision refreshes the status once a download ends.
        _ = ModelDownloads.shared.revision
        let engine = Settings.shared.engine
        if !Settings.shared.status(of: engine).isReady { out.append("\(engine.title) is not ready yet.") }
        return out
    }
}

// MARK: - Keys

private struct KeyCap: View {
    var symbol: String
    var name = ""
    var isPressed = false
    var width: CGFloat = 42

    var body: some View {
        VStack(spacing: 1) {
            Text(symbol).font(.system(size: 15, weight: .medium, design: .rounded))
            if !name.isEmpty { Text(name).font(.system(size: 9, weight: .medium)).foregroundStyle(isPressed ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary)) }
        }
        .foregroundStyle(isPressed ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
        .frame(width: width, height: 40)
        .background(isPressed ? AnyShapeStyle(Theme.accent.opacity(0.18)) : AnyShapeStyle(.primary.opacity(0.09)), in: .rect(cornerRadius: 9, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(isPressed ? AnyShapeStyle(Theme.accent.opacity(0.6)) : AnyShapeStyle(.primary.opacity(0.12))) }
        .scaleEffect(isPressed ? 0.94 : 1)
    }
}

/// One key drawn once for each tap. A held second tap stays pressed.
private struct TapKeys: View {
    var key: TapKey
    var isHeld = false
    var pressed: Int?

    var body: some View {
        HStack(spacing: 6) {
            KeyCap(symbol: key.symbol, name: key.name.lowercased(), isPressed: pressed == 0)
            KeyCap(symbol: key.symbol, name: isHeld ? "hold" : key.name.lowercased(), isPressed: isHeld || pressed == 1)
        }
        .accessibilityElement()
        .accessibilityLabel(isHeld ? "Tap the \(key.name) key, then hold it" : "Tap the \(key.name) key twice")
    }
}

// MARK: - The demo

/// Plays one fix again and again, with the same capsule as in other apps.
private struct FixDemo: View {
    var key: TapKey?
    @State private var pill = PillModel()
    @State private var isSelected = false
    @State private var isFixed = false
    @State private var pressed: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let before = "Me and Sam has finish the report, it will be ready in friday."
    private static let after = "Sam and I have finished the report. It will be ready on Friday."
    private static let changes = TextDiff(from: before, to: after).segments.filter { $0.kind != .removed }.reduce(into: AttributedString()) { out, segment in
        var part = AttributedString(segment.text)
        if segment.kind == .added { part.foregroundColor = Theme.accent }
        out += part
    }

    var body: some View {
        VStack(spacing: 22) {
            ZStack {
                if isFixed { Text(Self.changes).transition(.opacity) } else {
                    Text(Self.before).background(Color.accentColor.opacity(isSelected ? 0.35 : 0)).transition(.opacity)
                }
            }
            .font(.system(size: 15))
            .lineLimit(1)
            .padding(.horizontal, 18)
            .frame(width: 480, height: 52, alignment: .leading)
            .background(.primary.opacity(0.06), in: .rect(cornerRadius: 14, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.1)) }
            .padding(.top, 46)
            .overlay(alignment: .top) { PillView(model: pill).frame(height: PillView.height).allowsHitTesting(false) }
            if let key {
                HStack(spacing: 14) {
                    TapKeys(key: key, pressed: pressed)
                    Text("Tap \(key.name) twice").font(.system(size: 14))
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(key.map { "Select text and tap the \($0.name) key twice. M8 Write replaces it with the corrected text." } ?? "M8 Write replaces the text you select with the corrected text.")
        .task(id: reduceMotion) { try? await play() }
    }

    /// Ends at the next pause once cancelled.
    private func play() async throws {
        (isSelected, isFixed, pressed, pill.isPresented) = (false, reduceMotion, nil, false)
        guard !reduceMotion else { return }
        while true {
            try await pause(1.1)
            withAnimation(.easeOut(duration: 0.2)) { isSelected = true }
            try await pause(0.8)
            for tap in 0...1 {
                withAnimation(.easeOut(duration: 0.08)) { pressed = tap }
                try await pause(0.16)
                withAnimation(.easeOut(duration: 0.12)) { pressed = nil }
                try await pause(0.12)
            }
            pill.state = .working("Fixing…")
            withAnimation(.smooth(duration: 0.2)) { pill.isPresented = true }
            try await pause(1.3)
            withAnimation(.smooth(duration: 0.25)) { (pill.state, isFixed, isSelected) = (.success("Done"), true, false) }
            try await pause(1.5)
            withAnimation(.smooth(duration: 0.2)) { pill.isPresented = false }
            try await pause(2.2)
            withAnimation(.smooth(duration: 0.4)) { isFixed = false }
        }
    }

    private func pause(_ seconds: Double) async throws { try await Task.sleep(for: .seconds(seconds)) }
}
