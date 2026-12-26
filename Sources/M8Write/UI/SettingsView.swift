import M8WriteCore
import ServiceManagement
import SwiftUI

enum SettingsPane: String, CaseIterable, Identifiable {
    case general, commands, engines, history
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .general: "gearshape"
        case .commands: "wand.and.sparkles"
        case .engines: "cpu"
        case .history: "clock"
        }
    }
}

@Observable
final class SettingsNavigation {
    var pane: SettingsPane = .general
    var engineSheet: EngineSheet?
}

struct SettingsView: View {
    @Bindable var navigation: SettingsNavigation

    var body: some View {
        NavigationSplitView {
            List(SettingsPane.allCases, selection: Binding($navigation.pane)) { pane in
                Label(pane.title, systemImage: pane.icon).listItemTint(Theme.accent).tag(pane)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Group {
                switch navigation.pane {
                case .general: GeneralPane()
                case .commands: CommandsPane()
                case .engines: Form { EngineOptions(sheet: $navigation.engineSheet) }.formStyle(.grouped)
                case .history: HistoryPane()
                }
            }
            .navigationTitle(navigation.pane.title)
        }
        .frame(minWidth: 740, minHeight: 500)
        .tint(Theme.accent)
    }
}

// MARK: - General

private struct GeneralPane: View {
    @Bindable private var settings = Settings.shared
    @Bindable private var updater = Updater.shared
    @State private var launchesAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var isTrusted = Accessibility.isTrusted

    var body: some View {
        Form {
            if !isTrusted {
                Section {
                    LabeledContent {
                        Button("Open System Settings") {
                            Accessibility.request()
                            Accessibility.openSettings()
                        }
                    } label: {
                        Label("Accessibility access is off", systemImage: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                        Text("M8 Write needs it to read the selected text and put the result back.")
                    }
                }
            }
            Section {
                Picker("Double tap", selection: $settings.tapKey) {
                    ForEach(TapKey.allCases, id: \.self) { Text("\($0.symbol) \($0.name)").tag(TapKey?.some($0)) }
                    Divider()
                    Text("Off").tag(TapKey?.none)
                }
                if let conflict = settings.tapKey?.conflict { Text(conflict).font(.callout).foregroundStyle(.orange) }
            } footer: {
                Text("Tap the key twice to fix the selected text. If nothing is selected, this selects the text in the field, up to 20,000 characters, and the next double tap fixes it. Hold the second tap to open the command list.").foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Open M8 Write") { HotkeyRecorder(hotkey: $settings.paletteHotkey) }
                Toggle("Open next to the selected text", isOn: $settings.opensNearSelection)
                Toggle("Mark changes in the result", isOn: $settings.showsChanges)
                Toggle("Keep bold, italics and links", isOn: $settings.keepsFormatting)
                Toggle("Open at login", isOn: $launchesAtLogin)
                if let loginError { Text(loginError).font(.callout).foregroundStyle(.orange) }
            }
            Section("Translation") {
                languagePicker("Translate into", selection: $settings.translateInto)
                languagePicker("If the text is already in \(Language.named(settings.translateInto)?.name ?? "it")", selection: $settings.translateOtherwise)
            }
            Section {
                InputBox("About you", text: $settings.personalContext, prompt: "Product manager, writes to an international team, prefers short sentences", lines: 3...6)
            } header: {
                Text("About You")
            } footer: {
                Text("Added to every request, so results fit your role and style.").foregroundStyle(.secondary)
            }
            if updater.isAvailable {
                Section {
                    LabeledContent("Version \(Updater.version)") {
                        if let version = updater.waitingVersion {
                            Button("Restart to Update to \(version)") { updater.restart() }
                        } else {
                            Button("Check for Updates…") { updater.check() }
                        }
                    }
                    Toggle("Install updates automatically", isOn: $updater.isAutomatic)
                } footer: {
                    Text("A new version goes in while your Mac is idle.").foregroundStyle(.secondary)
                }
            }
            Section {
                LabeledContent("Free and open source") {
                    HStack {
                        if let licenses = Bundle.main.url(forResource: "Licenses", withExtension: "txt") {
                            Button("Licenses") { NSWorkspace.shared.open(licenses) }
                        }
                        Button("Source on GitHub") { NSWorkspace.shared.open(AboutView.source) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: launchesAtLogin) { _, isOn in
            guard isOn != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                loginError = nil
            } catch {
                loginError = error.localizedDescription
                launchesAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
        .task {
            while !Task.isCancelled {
                isTrusted = Accessibility.isTrusted
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func languagePicker(_ title: String, selection: Binding<String>) -> some View {
        Picker(title, selection: selection) { ForEach(Language.all) { Text($0.name).tag($0.id) } }
    }
}

// MARK: - Commands

private struct CommandsPane: View {
    @Bindable private var store = CommandStore.shared
    @State private var selected: UUID?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                List(selection: $selected) {
                    ForEach(store.commands) { command in
                        HStack {
                            Label(command.name, systemImage: command.icon).lineLimit(1)
                            Spacer()
                            if let hotkey = command.hotkey { Text(hotkey.label).foregroundStyle(.secondary).font(.callout) }
                        }
                        .listItemTint(Theme.accent)
                        .opacity(command.isEnabled ? 1 : 0.45)
                        .tag(command.id)
                    }
                    .onMove { store.commands.move(fromOffsets: $0, toOffset: $1) }
                }
                Divider()
                HStack(spacing: 4) {
                    Button("Add command", systemImage: "plus", action: add)
                    Button("Delete command", systemImage: "minus", action: delete).disabled(selected == nil)
                    Spacer()
                    Button("Restore Defaults") { store.restoreMissingBuiltIns() }
                        .labelStyle(.titleOnly)
                        .help("Adds back built-in commands you deleted. Your own commands stay.")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .padding(8)
            }
            .frame(minWidth: 210, idealWidth: 230, maxWidth: 250)

            Group {
                if let index = store.commands.firstIndex(where: { $0.id == selected }) {
                    CommandEditor(command: $store.commands[index]).id(selected)
                } else {
                    ContentUnavailableView("Select a Command", systemImage: "wand.and.sparkles", description: Text("Or add your own with the plus button."))
                }
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { if selected == nil { selected = store.commands.first?.id } }
    }

    private func add() {
        let command = Command(name: "New Command", icon: "sparkles", prompt: "")
        store.commands.append(command)
        selected = command.id
    }

    private func delete() {
        guard let index = store.commands.firstIndex(where: { $0.id == selected }) else { return }
        store.commands.remove(at: index)
        selected = store.commands.isEmpty ? nil : store.commands[min(index, store.commands.count - 1)].id
    }
}

private struct CommandEditor: View {
    @Binding var command: Command
    @State private var isPickingIcon = false

    private static let icons = [
        "sparkles", "wand.and.sparkles", "checkmark.seal", "pencil.line", "text.quote", "text.bubble", "envelope", "paperplane",
        "briefcase", "face.smiling", "hand.thumbsup", "heart", "bolt", "flame", "leaf", "star",
        "globe.americas", "globe.europe.africa", "character.book.closed", "textformat", "list.bullet", "list.number", "checklist", "tablecells",
        "arrow.down.right.and.arrow.up.left", "arrow.up.left.and.arrow.down.right", "text.magnifyingglass", "lightbulb", "questionmark.bubble", "number", "curlybraces", "terminal",
    ]

    var body: some View {
        Form {
            Section {
                LabeledContent("Name") {
                    HStack {
                        Button { isPickingIcon = true } label: { Image(systemName: command.icon).frame(width: 18, height: 16) }
                            .help("Choose an icon")
                            .popover(isPresented: $isPickingIcon) { iconGrid }
                        InputBox("Name", text: $command.name, prompt: "New Command")
                    }
                }
                LabeledContent("Shortcut") { HotkeyRecorder(hotkey: $command.hotkey) }
                Picker("With the shortcut", selection: $command.delivery) {
                    Text("Replace text").tag(Delivery.replace)
                    Text("Show result").tag(Delivery.review)
                }
                Picker("Engine", selection: $command.engine) {
                    Text("Default (\(Settings.shared.engine.shortTitle))").tag(EngineID?.none)
                    Divider()
                    ForEach(engines) { Text($0.title).tag(EngineID?.some($0)) }
                }
                Toggle("Show in the list", isOn: $command.isEnabled)
            }
            Section {
                InputBox("Instruction", text: $command.prompt, prompt: "Rewrite as a release note, one line per change", lines: 6...16)
            } header: {
                Text("Instruction")
            } footer: {
                Text("Say what to do with the selected text. \(Command.languagePlaceholder) stands for the language chosen in General.").foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// A chosen engine that is not available right now stays in the list, or the menu would show nothing.
    private var engines: [EngineID] {
        let choices = Settings.shared.choices
        guard let own = command.engine, !choices.contains(own) else { return choices }
        return choices + [own]
    }

    private var iconGrid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 8), spacing: 4) {
            ForEach(Self.icons, id: \.self) { icon in
                Button {
                    command.icon = icon
                    isPickingIcon = false
                } label: {
                    Image(systemName: icon)
                        .frame(width: 32, height: 32)
                        .background(icon == command.icon ? Theme.accent.opacity(0.2) : .clear, in: .rect(cornerRadius: 8))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(12)
    }
}

// MARK: - History

private struct HistoryPane: View {
    @Bindable private var settings = Settings.shared
    private var store = HistoryStore.shared
    @State private var selected: UUID?
    @State private var isConfirming = false

    var body: some View {
        VStack(spacing: 0) {
            if store.entries.isEmpty {
                ContentUnavailableView("No History Yet", systemImage: "clock", description: Text("Your last 100 results appear here. They stay on this Mac."))
            } else {
                HSplitView {
                    List(store.entries, selection: $selected) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Label(entry.command, systemImage: entry.icon).font(.callout.weight(.medium)).lineLimit(1)
                                Spacer()
                                Text(entry.date, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(entry.result).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                        }
                        .padding(.vertical, 3)
                        .contextMenu { Button("Delete") { store.remove([entry.id]) } }
                    }
                    .frame(minWidth: 230, idealWidth: 260, maxWidth: 340)
                    detail.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            Divider()
            HStack {
                Toggle("Keep history", isOn: $settings.keepsHistory)
                Spacer()
                Button("Clear History…") { isConfirming = true }.disabled(store.entries.isEmpty)
            }
            .padding(10)
        }
        .confirmationDialog("Clear all history?", isPresented: $isConfirming) {
            Button("Clear History", role: .destructive) { store.clear() }
        } message: {
            Text("This cannot be undone.")
        }
    }

    @ViewBuilder private var detail: some View {
        if let entry = store.entries.first(where: { $0.id == selected }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        Text("Result").font(.headline)
                        Spacer()
                        Button("Copy", systemImage: "doc.on.doc") { Clipboard.copy(entry.result) }
                    }
                    Text(entry.result).textSelection(.enabled)
                    if let model = entry.model { Text(model).font(.callout).foregroundStyle(.secondary) }
                    if !entry.original.isEmpty {
                        Divider()
                        Text("Original").font(.headline)
                        Text(entry.original).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
        } else {
            ContentUnavailableView("Select an Entry", systemImage: "text.alignleft")
        }
    }
}
