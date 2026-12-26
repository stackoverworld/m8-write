import M8WriteCore
import SwiftUI

struct PanelView: View {
    @Bindable var assistant: Assistant
    var replace: () -> Void
    @Namespace private var glass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            if assistant.isPresented {
                GlassEffectContainer(spacing: 4) {
                    VStack(spacing: 10) {
                        switch assistant.phase {
                        case .palette:
                            PaletteView(assistant: assistant, glass: glass)
                        case .choosing:
                            RepliesView(assistant: assistant, glass: glass)
                        case .done where assistant.rival != nil:
                            ComparisonView(assistant: assistant, glass: glass, replace: replace)
                        case .working, .done, .failed:
                            ResultView(assistant: assistant, glass: glass, replace: replace)
                        }
                    }
                }
                .frame(width: isWide ? PanelMetrics.wideWidth : PanelMetrics.cardWidth)
                .transition(reduceMotion ? .opacity : .scale(scale: 0.97, anchor: .top).combined(with: .opacity))
            }
            Spacer(minLength: 0)
        }
        .padding(PanelMetrics.margin)
        .padding(.leading, isWide ? 0 : assistant.inset)
        .frame(width: PanelMetrics.canvas.width, height: PanelMetrics.canvas.height, alignment: .topLeading)
        .tint(Theme.accent)
        // The width changes inside the animations of the controller, which do not know about this setting.
        .transaction(value: isWide) { if reduceMotion { $0.animation = nil } }
    }

    private var isWide: Bool { assistant.phase == .done && assistant.rival != nil }
}

// MARK: - Palette

private struct PaletteView: View {
    @Bindable var assistant: Assistant
    var glass: Namespace.ID
    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 12) {
            LogoMark().fill(Theme.accent).frame(width: 20, height: 20).accessibilityHidden(true)
            TextField(assistant.hasText ? "Search commands or describe a change" : "Describe what to write", text: $assistant.query)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .focused($isFocused)
            if assistant.hasText { WordCount(text: assistant.selection.text) }
            if let app = assistant.screenApp { ScreenToggle(app: app) }
        }
        .padding(.horizontal, 18)
        .frame(height: 52)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("header", in: glass)
        .onAppear { isFocused = true }

        VStack(spacing: 0) {
            if assistant.rows.isEmpty {
                EmptyHint()
            } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 1) {
                            ForEach(Array(assistant.rows.enumerated()), id: \.element.id) { index, row in
                                RowView(row: row, index: index, isHighlighted: index == assistant.highlighted)
                                    .id(row.id)
                                    .onTapGesture { withAnimation(.smooth(duration: 0.35)) { assistant.choose(row) } }
                                    .onHover { if $0 { assistant.hover(index) } }
                            }
                        }
                        .padding(8)
                    }
                    .scrollIndicators(.never)
                    .frame(height: min(CGFloat(assistant.rows.count) * 37 + 15, 385))
                    .onChange(of: assistant.highlighted) { _, index in
                        if assistant.rows.indices.contains(index) { scroll.scrollTo(assistant.rows[index].id) }
                    }
                }
            }
            Divider().opacity(0.5).padding(.horizontal, 16)
            HStack(spacing: 8) {
                let engine = assistant.engineForHighlightedRow
                if engine == Settings.shared.engine {
                    EngineMenu(current: engine) { Settings.shared.engine = $0 }
                } else {
                    EngineLabel(engine: engine)
                    // The row for ⌘↩ can be scrolled out of sight, and it goes to a different engine than the highlighted one.
                    if case .custom? = assistant.rows.last {
                        KeyHint(keys: "⌘↩")
                        EngineLabel(engine: Settings.shared.engine)
                    }
                }
                Spacer()
                let route = Settings.shared.destination(of: Settings.shared.engine) == .thisMac ? "reads the \(assistant.screenApp ?? "") window on this Mac" : "sends the \(assistant.screenApp ?? "") window to \(Settings.shared.engine.shortTitle)"
                let sendsScreen = assistant.rows.indices.contains(assistant.highlighted) && assistant.sendsScreen(assistant.rows[assistant.highlighted])
                if sendsScreen, Settings.shared.status(of: engine).isReady, let app = assistant.screenApp {
                    Text(Settings.shared.destination(of: engine) == .thisMac ? "Reads the \(app) window on this Mac" : "Sends the text in the \(app) window to \(engine.shortTitle)")
                        .font(.system(size: 12)).foregroundStyle(Theme.quiet).lineLimit(1)
                } else if case .custom(let text)? = assistant.rows.last, assistant.sendsScreen(.custom(text)), Settings.shared.status(of: Settings.shared.engine).isReady {
                    KeyHint(keys: "⌘↩")
                    Text(route).font(.system(size: 12)).foregroundStyle(Theme.quiet).lineLimit(1)
                } else if let note = Settings.shared.status(of: engine).note {
                    Button(action: assistant.openSettings) {
                        Label(note, systemImage: "exclamationmark.circle").lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.quiet)
                } else {
                    KeyHint(keys: "↑↓")
                    KeyHint(keys: "↩")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
        }
        .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
        .glassEffectID("card", in: glass)
    }
}

private struct EmptyHint: View {
    var body: some View {
        VStack(spacing: 4) {
            Text("No text is selected").font(.system(size: 14, weight: .medium))
            Text("Type what you need, for example “polite reply declining the meeting”.")
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 26)
    }
}

private struct WordCount: View {
    var text: String
    var body: some View {
        let words = Script.wordCount(text)
        Text(words == 1 ? "1 word" : "\(words) words")
            .font(.system(size: 12)).monospacedDigit()
            .foregroundStyle(Theme.quiet)
            .help(String(text.prefix(400)))
    }
}

private struct RowView: View {
    var row: Assistant.Row
    var index: Int
    var isHighlighted: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 14))
                .foregroundStyle(isHighlighted ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
                .frame(width: 22)
            title.font(.system(size: 14)).lineLimit(1)
            Spacer(minLength: 12)
            switch row {
            case .command(let command):
                if let engine = command.engine, engine != Settings.shared.engine { EngineLabel(engine: engine) }
                if let hotkey = command.hotkey { KeyHint(keys: hotkey.label) }
            case .custom:
                // ⌘↩ runs this row from anywhere in the list, so it always says where the text goes.
                EngineLabel(engine: Settings.shared.engine)
                KeyHint(keys: "⌘↩")
            case .replies:
                KeyHint(keys: "↩")
            }
            if index < 9, row != .replies {
                Text("⌘\(index + 1)")
                    .font(.system(size: 11, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .frame(width: 24, alignment: .trailing)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 36)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.primary.opacity(0.13))
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }

    private var icon: String {
        switch row {
        case .command(let command): command.icon
        case .custom: "text.cursor"
        case .replies: "text.bubble"
        }
    }

    private var title: Text {
        switch row {
        case .command(let command): Text(command.name)
        case .custom(let text): Text("\(Text("Do this:").foregroundStyle(.secondary)) \(text)")
        case .replies: Text("Suggest replies to what is in this window")
        }
    }
}

/// Lets a request see the window in front.
private struct ScreenToggle: View {
    var app: String

    var body: some View {
        let isOn = Settings.shared.usesScreen
        Button { Settings.shared.usesScreen.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "eye" : "eye.slash")
                if isOn { Text(app).lineLimit(1) }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.secondary))
            .padding(.horizontal, 9)
            .frame(minWidth: 28, maxWidth: 130, minHeight: 26)
            .background(.primary.opacity(0.07), in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(isOn ? "Your request also sees the text in the \(app) window. Password fields are left out. (⌘E)" : "Let your request see the text in the \(app) window (⌘E)")
        .accessibilityLabel("Use the text in the \(app) window")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct EngineMenu: View {
    var current: EngineID
    var model: String?
    var effort: Effort?
    var note: String?
    var select: (EngineID) -> Void

    var body: some View {
        Menu {
            if let note { Text(note) }
            ForEach(Settings.shared.choices) { id in
                let status = Settings.shared.status(of: id)
                Button { select(id) } label: {
                    Label {
                        Text(id == current ? "\(id.title) ✓" : id.title)
                    } icon: {
                        if let logo = id.logo { Image(nsImage: logo.image) } else { Image(systemName: id.symbol) }
                    }
                    Text(status.note ?? id.modelName)
                }
                .disabled(!status.isReady)
            }
        } label: {
            HStack(spacing: 5) {
                EngineLabel(engine: current, model: model, effort: effort)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Settings.shared.destination(of: current).explanation)
    }
}

private struct EngineLabel: View {
    var engine: EngineID
    /// Overrides the current model, for a result that an earlier choice produced.
    var model: String?
    var effort: Effort?

    var body: some View {
        let effort = model == nil ? Settings.shared.effort(of: engine) : effort
        let destination = Settings.shared.destination(of: engine)
        HStack(spacing: 5) {
            EngineIcon(engine: engine, size: 13)
            Text([model ?? engine.modelName, effort?.title].compactMap(\.self).joined(separator: " · ")).lineLimit(1)
            Image(systemName: destination.icon).font(.system(size: 8.5)).foregroundStyle(.secondary)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Theme.quiet)
        .help(destination.explanation)
        .accessibilityHint(destination.explanation)
    }
}

// MARK: - Result

private struct ResultView: View {
    @Bindable var assistant: Assistant
    var glass: Namespace.ID
    var replace: () -> Void
    @State private var contentHeight: CGFloat = 60
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        header
        card
        if assistant.phase == .done { actions }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Group {
                if assistant.phase == .working {
                    StatusMark().transition(.opacity)
                } else {
                    Image(systemName: assistant.job?.icon ?? "exclamationmark.triangle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(Theme.accent)
                        .transition(.opacity)
                }
            }
            .frame(width: 20, height: 20)
            Text(assistant.job?.name ?? "M8 Write").font(.system(size: 14, weight: .semibold)).lineLimit(1)
            if assistant.phase == .done, assistant.hasText { ChangeCount(diff: assistant.diff) }
            Spacer(minLength: 8)
            if assistant.versions.count > 1, assistant.phase == .done { versionPicker }
            if let job = assistant.job {
                EngineMenu(current: job.engine, model: job.model, effort: job.effort, note: assistant.screenNote) { id in withAnimation(.smooth) { assistant.retry(with: id) } }
            }
            Button {
                if assistant.phase == .working { withAnimation(.smooth) { assistant.stop() } } else { assistant.dismiss() }
            } label: {
                Image(systemName: assistant.phase == .working ? "stop.fill" : "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(.primary.opacity(0.07), in: .circle)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help(assistant.phase == .working ? "Stop (Esc)" : "Close (Esc)")
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("header", in: glass)
    }

    private var versionPicker: some View {
        HStack(spacing: 2) {
            Button("Previous version", systemImage: "chevron.left") {
                withAnimation(.smooth) { assistant.showVersion(assistant.versionIndex - 1) }
            }
            .disabled(assistant.versionIndex == 0)
            Text("\(assistant.versionIndex + 1)/\(assistant.versions.count)").monospacedDigit()
            Button("Next version", systemImage: "chevron.right") {
                withAnimation(.smooth) { assistant.showVersion(assistant.versionIndex + 1) }
            }
            .disabled(assistant.versionIndex == assistant.versions.count - 1)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
    }

    private var card: some View {
        let isWorking = assistant.phase == .working
        return ScrollView {
            content
                .environment(\.layoutDirection, Script.isRightToLeft(assistant.output.isEmpty ? assistant.job?.source ?? "" : assistant.output) ? .rightToLeft : .leftToRight)
                .font(.system(size: 15))
                .lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { contentHeight = height }
                }
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(isWorking ? .bottom : .top, for: .sizeChanges)
        .frame(height: min(max(contentHeight, 58), 330))
        .overlay { if isWorking { EdgeLight(cornerRadius: 24).transition(.opacity) } }
        .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
        .glassEffectID("card", in: glass)
    }

    @ViewBuilder private var content: some View {
        switch assistant.phase {
        case .failed:
            FailureView(assistant: assistant)
        case .working where assistant.output.isEmpty:
            Text(assistant.job.map { $0.usesScreen && $0.screen == nil ? "Reading \(assistant.screenApp ?? "the window")…" : $0.isCompose ? "Writing…" : $0.source } ?? "").foregroundStyle(.secondary).transition(.opacity)
        case .working, .palette, .choosing:
            StreamingText(text: assistant.output)
        case .done:
            Group {
                if assistant.showsChanges, assistant.canShowDiff, let diff = assistant.diff {
                    Text(diff.attributed).textSelection(.enabled)
                } else {
                    Text(assistant.output).textSelection(.enabled)
                }
            }
            .transition(.opacity)
        }
    }

    private var actions: some View {
        HStack(spacing: 8) {
            TextField("Ask for another change", text: $assistant.followUp)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .padding(.horizontal, 16)
                .frame(height: 38)
                .glassEffect(.regular, in: .capsule)
                .glassEffectID("followup", in: glass)
            if assistant.canShowDiff {
                iconButton("Show changes (⌘D)", icon: "plus.forwardslash.minus", isOn: assistant.showsChanges) {
                    assistant.showsChanges.toggle()
                }
            }
            CompareMenu(assistant: assistant)
            iconButton("Try again (⌘R)", icon: "arrow.clockwise") { assistant.retry() }
            iconButton("Copy (⌘C)", icon: assistant.justCopied ? "checkmark" : "doc.on.doc") { assistant.copyResult() }
            Button(action: replace) {
                HStack(spacing: 7) {
                    Text(assistant.hasText ? "Replace" : "Insert")
                    Text("↩").opacity(0.65)
                }
                .font(.system(size: 13.5, weight: .semibold))
                .padding(.horizontal, 6)
                .frame(height: 26)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .tint(Theme.button)
        }
        .transition(.opacity)
    }

    private func iconButton(_ title: String, icon: String, isOn: Bool = false, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.smooth) { action() } } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
                .foregroundStyle(isOn ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary))
                .frame(width: 38, height: 38)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .circle)
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The other models that can work on the same text.
private struct CompareMenu: View {
    var assistant: Assistant

    var body: some View {
        if let job = assistant.job {
            let rivals = Settings.shared.rivals(for: job)
            Menu {
                if let note = assistant.screenNote { Text(note) }
                ForEach(Settings.shared.choices.filter { id in rivals.contains { $0.engine == id } }) { id in
                    let own = rivals.filter { $0.engine == id && $0.model != nil }
                    if own.count > 1 {
                        Menu { ModelsByMaker(models: own, id: { $0.model ?? "" }) { button($0) } } label: { label(id) }
                    } else if let only = rivals.first(where: { $0.engine == id }) {
                        button(only) { label(id) }
                    }
                }
            } label: {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 38, height: 38)
                    .contentShape(.circle)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .glassEffect(.regular.interactive(), in: .circle)
            .disabled(rivals.isEmpty)
            .help("Compare with another model (⌘K)")
            .accessibilityLabel("Compare with another model")
        }
    }

    private func button(_ rival: Settings.Rival) -> some View {
        button(rival) { Text(Settings.shared.modelName(of: rival.engine, model: rival.model)) }
    }

    private func button(_ rival: Settings.Rival, @ViewBuilder label: () -> some View) -> some View {
        Button { withAnimation(.smooth(duration: 0.4)) { assistant.compare(with: rival.engine, model: rival.model) } } label: { label() }
    }

    private func label(_ id: EngineID) -> some View {
        Label { Text(id.title) } icon: { if let logo = id.logo { Image(nsImage: logo.image) } else { Image(systemName: id.symbol) } }
    }
}

// MARK: - Replies

private struct RepliesView: View {
    var assistant: Assistant
    var glass: Namespace.ID

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "text.bubble").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.accent).frame(width: 20)
            Text("Choose a Reply").font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 8)
            KeyHint(keys: "↑↓")
            KeyHint(keys: "↩")
            Button { withAnimation(.smooth) { assistant.retry() } } label: {
                Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 24, height: 24).background(.primary.opacity(0.07), in: .circle).contentShape(.circle)
            }
            .buttonStyle(.plain).help("Suggest others (⌘R)")
            Button { assistant.dismiss() } label: {
                Image(systemName: "xmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 24, height: 24).background(.primary.opacity(0.07), in: .circle).contentShape(.circle)
            }
            .buttonStyle(.plain).help("Close (Esc)")
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("header", in: glass)

        ScrollViewReader { scroll in ScrollView {
            VStack(spacing: 2) {
                ForEach(Array(assistant.replies.enumerated()), id: \.offset) { index, reply in
                    let isPicked = index == assistant.replyIndex
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(reply).font(.system(size: 14)).lineSpacing(3).frame(maxWidth: .infinity, alignment: .leading)
                        Text("⌘\(index + 1)").font(.system(size: 11, design: .rounded)).monospacedDigit().foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 11)
                    .background { if isPicked { RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.primary.opacity(0.13)) } }
                    .contentShape(.rect)
                    .onHover { if $0 { assistant.hoverReply(index) } }
                    .onTapGesture { withAnimation(.smooth(duration: 0.2)) { assistant.pickReply(index) } }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of: assistant.replyIndex) { _, index in scroll.scrollTo(index) } }
        .frame(maxHeight: 420)
        .fixedSize(horizontal: false, vertical: true)
        .glassEffect(.regular, in: .rect(cornerRadius: 24, style: .continuous))
        .glassEffectID("card", in: glass)
    }
}

// MARK: - Comparison

private struct ComparisonView: View {
    @Bindable var assistant: Assistant
    var glass: Namespace.ID
    var replace: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.accent).frame(width: 20)
            Text(assistant.job?.name ?? "").font(.system(size: 14, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 8)
            KeyHint(keys: "← →")
            Text("choose").font(.system(size: 12)).foregroundStyle(Theme.quiet)
            KeyHint(keys: "↩")
            Text(assistant.hasText ? "replace" : "insert").font(.system(size: 12)).foregroundStyle(Theme.quiet)
            Button { withAnimation(.smooth) { assistant.endComparison() } } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 24, height: 24).background(.primary.opacity(0.07), in: .circle).contentShape(.circle)
            }
            .buttonStyle(.plain)
            .help("End the comparison (Esc)")
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .frame(height: 44)
        .glassEffect(.regular, in: .capsule)
        .glassEffectID("header", in: glass)

        if let rival = assistant.rival, assistant.versions.indices.contains(assistant.rivalled) {
            let first = assistant.versions[assistant.rivalled]
            HStack(alignment: .top, spacing: 12) {
                ComparisonCard(
                    assistant: assistant, job: first.job, text: first.text, seconds: first.seconds, version: assistant.rivalled, replace: replace)
                    .glassEffectID("card", in: glass)
                ComparisonCard(
                    assistant: assistant, job: rival.job, text: rival.output, error: rival.error,
                    seconds: rival.version.map { assistant.versions[$0].seconds }, version: rival.version, replace: replace)
                    .glassEffectID("rival", in: glass)
            }
        }
    }
}

private struct ComparisonCard: View {
    var assistant: Assistant
    var job: Assistant.Job
    var text: String
    var error: String?
    var seconds: Double?
    var version: Int?
    var replace: () -> Void
    @State private var contentHeight: CGFloat = 60
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isWorking = version == nil && error == nil
        let isPicked = version == assistant.versionIndex
        let diff = version.flatMap(assistant.changes)
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                EngineLabel(engine: job.engine, model: job.model, effort: job.effort)
                Spacer(minLength: 4)
                if isWorking { Text("Working…").font(.system(size: 12)).foregroundStyle(Theme.quiet) }
                if let seconds { Text("\(seconds, format: .number.precision(.fractionLength(1))) s").font(.system(size: 12)).monospacedDigit().foregroundStyle(Theme.quiet) }
            }
            .padding(.horizontal, 18).padding(.top, 14)
            ScrollView {
                Group {
                    if let error {
                        Text(error).foregroundStyle(.orange)
                    } else if isWorking {
                        if text.isEmpty { Text(job.isCompose ? "Writing…" : job.source).foregroundStyle(.secondary) } else { StreamingText(text: text) }
                    } else if assistant.showsChanges, let diff, diff.changeCount > 0, diff.isReadable {
                        Text(diff.attributed).textSelection(.enabled)
                    } else {
                        Text(text).textSelection(.enabled)
                    }
                }
                .environment(\.layoutDirection, Script.isRightToLeft(text.isEmpty ? job.source : text) ? .rightToLeft : .leftToRight)
                .font(.system(size: 14.5)).lineSpacing(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { contentHeight = height }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(max(contentHeight, 58), 330))
            HStack {
                ChangeCount(diff: diff)
                Spacer()
                Button {
                    assistant.pick(version)
                    replace()
                } label: {
                    Text(assistant.hasText ? "Replace" : "Insert").font(.system(size: 12.5, weight: .semibold)).padding(.horizontal, 4)
                }
                .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                .tint(isPicked ? Theme.button : .gray.opacity(0.35))
                .disabled(version == nil)
            }
            .frame(height: 28)
            .padding(.horizontal, 18).padding(.bottom, 14)
        }
        .overlay { if isWorking { EdgeLight(cornerRadius: 24).transition(.opacity) } }
        .overlay { if isPicked { shape.strokeBorder(Theme.accent.opacity(0.9), lineWidth: 1.6) } }
        .glassEffect(.regular, in: shape)
        .contentShape(shape)
        .onTapGesture { withAnimation(.smooth(duration: 0.2)) { assistant.pick(version) } }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isPicked ? .isSelected : [])
    }
}

private struct ChangeCount: View {
    var diff: TextDiff?
    var body: some View {
        if let diff {
            Text(label(diff))
                .font(.system(size: 12)).foregroundStyle(Theme.quiet)
                .transition(.opacity)
        }
    }

    private func label(_ diff: TextDiff) -> String {
        guard diff.changeCount > 0 else { return "No changes needed" }
        guard diff.isReadable else { return "Rewritten" }
        return diff.changeCount == 1 ? "1 change" : "\(diff.changeCount) changes"
    }
}

private struct FailureView: View {
    var assistant: Assistant
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(assistant.errorMessage ?? "Something went wrong.").textSelection(.enabled)
            HStack(spacing: 8) {
                if assistant.job != nil {
                    Button("Try Again") { withAnimation(.smooth) { assistant.retry() } }
                }
                if !assistant.versions.isEmpty {
                    Button("Back to Result") { withAnimation(.smooth) { assistant.stop() } }
                }
                Button("Open Settings", action: assistant.openSettings)
            }
            .controlSize(.regular)
        }
    }
}
