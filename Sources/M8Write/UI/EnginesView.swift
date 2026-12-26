import M8WriteCore
import SwiftUI

enum EngineSheet: Hashable, Identifiable {
    case localModels
    /// Without a server, a list of providers comes first.
    case connect(String?)
    var id: Self { self }
}

/// An engine that is about to be removed, with the one that takes over. Fixed when the question appears, because the answer is about that one.
private struct Removal<Subject> {
    var subject: Subject
    var next: EngineID
}

/// Shared by Settings and the welcome window. Every engine is one row with its own model menu, so nothing about it is set anywhere else.
struct EngineOptions: View {
    @Binding var sheet: EngineSheet?
    @Bindable private var settings = Settings.shared
    private var local = LocalServers.shared
    @State private var removing: Removal<String>?
    @State private var removalError: String?

    init(sheet: Binding<EngineSheet?>) { _sheet = sheet }

    var body: some View {
        Section {
            rows([.claude, .codex, .gemini, .grok])
        } header: {
            Text("Your Subscriptions")
        } footer: {
            note("No key needed: M8 Write uses the app you are already signed in to. Each menu lists the models your plan includes. Your text goes to that company.")
        }
        Section {
            rows([.local, .apple] + localApps.map(EngineID.server))
            if localApps.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "circle").font(.system(size: 17)).hidden()
                    Image(systemName: "desktopcomputer").font(.system(size: 17)).foregroundStyle(.secondary).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Ollama, LM Studio, Jan")
                        Text(local.hasLooked ? "Start one and it appears here" : "Looking for them…").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Link("Get Ollama", destination: URL(string: "https://ollama.com/download")!).buttonStyle(.bordered)
                    Link("Get LM Studio", destination: URL(string: "https://lmstudio.ai")!).buttonStyle(.bordered)
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("On This Mac")
        } footer: {
            note("Free. Your text stays on this Mac, unless you choose a cloud model in Ollama or another server: then that server sends it on. In LM Studio and Jan, turn on the local server first.")
        }
        Section {
            rows(settings.servers.map(EngineID.server))
            Button { sheet = .connect(nil) } label: { AddProviderRow(isFirst: settings.servers.isEmpty) }.buttonStyle(.plain)
        } header: {
            Text("API Keys")
        } footer: {
            note("You pay the provider for what you use. A key is kept in your Keychain and sent only to its provider.")
        }
        .task {
            ModelCatalog.shared.refresh(ifOlderThan: 600)
            while !Task.isCancelled {
                await local.look()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .localModels: LocalModelsSheet()
            case .connect(let url): ConnectSheet(url: url)
            }
        }
        .confirmationDialog("Remove \(removing.map { EngineID.server($0.subject).title } ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { remove() }
        } message: {
            Text("This deletes the key from your Keychain. The key itself keeps working until you revoke it at the provider.\(removing.map { settings.succession(of: .server($0.subject), next: $0.next) } ?? "")")
        }
        .alert("The key could not be deleted", isPresented: Binding(get: { removalError != nil }, set: { if !$0 { removalError = nil } })) {} message: { Text(removalError ?? "") }
    }

    private var localApps: [String] {
        var urls = local.found.map(\.url)
        // One that is in use stays in the list while it is not running.
        if case .server(let url) = settings.engine, LocalServers.app(at: url) != nil, !urls.contains(url) { urls.append(url) }
        return urls.filter { !settings.servers.contains($0) }
    }

    private func rows(_ engines: [EngineID]) -> some View {
        ForEach(engines) { id in
            EngineRow(id: id, sheet: $sheet, removing: $removing)
        }
    }

    private func note(_ text: String) -> some View { Text(text).foregroundStyle(.secondary) }

    private func remove() {
        guard let removing else { return }
        do { try withAnimation(.smooth) { try settings.disconnect(removing.subject, next: removing.next) } } catch { removalError = error.localizedDescription }
    }
}

private struct EngineRow: View {
    var id: EngineID
    @Binding var sheet: EngineSheet?
    @Binding var removing: Removal<String>?

    var body: some View {
        // Reading the revision refreshes the status once a download ends.
        let _ = ModelDownloads.shared.revision
        let settings = Settings.shared
        let status = settings.status(of: id)
        let isSelected = settings.engine == id
        HStack(spacing: 12) {
            Button { select(status) } label: {
                HStack(spacing: 12) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 17))
                        .foregroundStyle(isSelected ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.tertiary))
                        .contentTransition(.symbolEffect(.replace))
                        .accessibilityHidden(true)
                    EngineIcon(engine: id, size: 20).foregroundStyle(status.isReady ? .primary : .secondary).frame(width: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(id.title)
                        Text(subtitle(status)).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    Spacer(minLength: 8)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!canSelect(status))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            controls(status)
        }
        .padding(.vertical, 2)
    }

    private func subtitle(_ status: EngineStatus) -> String {
        status.note ?? id.summary
    }

    /// Something that cannot answer cannot be chosen by accident.
    private func canSelect(_ status: EngineStatus) -> Bool { status.isReady || id == .local }

    private func select(_ status: EngineStatus) {
        guard status.isReady else { sheet = .localModels; return }
        withAnimation(.smooth(duration: 0.25)) { Settings.shared.engine = id }
    }

    @ViewBuilder private func controls(_ status: EngineStatus) -> some View {
        switch id {
        case .apple: EmptyView()
        case .local:
            Button(status.isReady ? LocalModel.named(Settings.shared.localModel).name : "Choose a Model…") { sheet = .localModels }
                .help("Download, switch or remove models")
        case .claude, .codex, .gemini, .grok:
            if status.isReady { ModelMenu(engine: id) } else if let tool = id.tool { Link("Get It", destination: tool.website).buttonStyle(.bordered) }
        case .server(let url):
            ModelMenu(engine: id)
            if Settings.shared.servers.contains(url) {
                Menu("More", systemImage: "ellipsis") {
                    Button("Change Key…") { sheet = .connect(url) }
                    Button("Remove…", role: .destructive) { removing = Removal(subject: url, next: Settings.shared.successor(of: id)) }
                }
                .labelStyle(.iconOnly).menuIndicator(.hidden).menuStyle(.button).buttonStyle(.borderless).fixedSize()
            }
        }
    }
}

/// The models of one engine, with the recommended one on top.
private struct ModelMenu: View {
    var engine: EngineID

    var body: some View {
        let settings = Settings.shared
        let models = ModelCatalog.shared.models(of: engine)
        let chosen = settings.chosenModel(of: engine)?.id, effort = settings.effort(of: engine)
        Menu {
            if let recommended = ModelList.recommended(for: engine, in: models) {
                item("Recommended (\(recommended.name))", isOn: chosen == nil) { settings.choose(nil, for: engine) }
                Divider()
            }
            ModelsByMaker(models: models, id: \.id) { model($0, chosen: chosen) }
            if let current = settings.cloudModel(of: engine), let effort {
                Section("Thinking") {
                    ForEach(current.efforts ?? [], id: \.self) { level in
                        item(level.title, isOn: level == effort) { settings.choose(level, for: engine) }
                    }
                }
                if current.hasFastMode == true {
                    Section("Speed") {
                        item("Fast (uses your plan's limit at least twice as quickly)", isOn: settings.usesFastMode) { settings.usesFastMode.toggle() }
                    }
                }
            }
        } label: {
            Text(models.isEmpty && chosen == nil ? "No models" : [settings.modelName(of: engine), effort?.title].compactMap(\.self).joined(separator: " · "))
                .lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: 230, alignment: .trailing)
        .fixedSize(horizontal: false, vertical: true)
        .disabled(models.isEmpty)
        .help("“Recommended” is a quick model that suits editing. It moves to newer versions by itself. More thinking makes answers slower and rarely changes a short text.")
        .accessibilityLabel("\(engine.title) model")
    }

    private func model(_ model: CloudModel, chosen: String?) -> some View {
        item(model.name, isOn: chosen == model.id) { Settings.shared.choose(model.id, for: engine) }
    }

    private func item(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { _ in action() }))
    }
}

/// OpenRouter lists hundreds of models, so its menu is sorted by the company that made them.
struct ModelsByMaker<Model: Hashable, Item: View>: View {
    var models: [Model]
    var id: (Model) -> String
    @ViewBuilder var item: (Model) -> Item

    var body: some View {
        if models.count > 30, models.allSatisfy({ id($0).contains("/") }) {
            let makers = Dictionary(grouping: models) { String(id($0).prefix { $0 != "/" }) }
            ForEach(makers.keys.sorted(), id: \.self) { maker in
                Menu(maker) { ForEach(makers[maker] ?? [], id: \.self) { item($0) } }
            }
        } else {
            ForEach(models, id: \.self) { item($0) }
        }
    }
}

private struct AddProviderRow: View {
    var isFirst: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "plus.circle.fill").font(.system(size: 17)).foregroundStyle(Theme.accent)
            Text(isFirst ? "Add an API Key…" : "Add Another…").foregroundStyle(Theme.accent)
            Spacer(minLength: 8)
            HStack(spacing: 10) {
                ForEach(Provider.all) { provider in
                    if let logo = provider.logo { LogoImage(logo: logo, size: 14) }
                }
            }
            .foregroundStyle(.secondary)
            .opacity(0.8)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
    }
}

// MARK: - Connecting a provider

/// Two steps: pick a provider, paste its key. A key counts as connected only after the provider has accepted it.
private struct ConnectSheet: View {
    /// Set when the key of a connected server is being changed.
    var url: String?
    @State private var provider: Provider?
    @State private var isCustom = false
    @State private var address = ""
    @State private var key = ""
    @State private var model = ""
    @State private var problem: String?
    @State private var attempt: Task<Void, Never>?
    @State private var isDone = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(url: String?) {
        self.url = url
        let known = url.flatMap(Provider.at)
        _provider = State(initialValue: known)
        _isCustom = State(initialValue: url != nil && known == nil)
        _address = State(initialValue: known == nil ? url ?? "" : "")
        _model = State(initialValue: url.flatMap { Settings.shared.chosenModel(of: .server($0))?.id } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Group {
                if provider != nil || isCustom { form.transition(slide(1)) } else { list.transition(slide(-1)) }
            }
            .padding(24)
            Divider()
            buttons.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 480)
        .tint(Theme.accent)
        .onDisappear { attempt?.cancel() }
    }

    private func slide(_ direction: CGFloat) -> AnyTransition { reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 24 * direction)) }

    private var list: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add an API key").font(.title2.weight(.semibold))
                Text("Choose who runs the model.").foregroundStyle(.secondary)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(Provider.all) { item in
                    ProviderTile(name: item.name, isConnected: Settings.shared.servers.contains(item.url)) {
                        if let logo = item.logo { LogoImage(logo: logo, size: 26) }
                    } action: { withAnimation(.smooth(duration: 0.3)) { provider = item } }
                }
                ProviderTile(name: "Other Server", isConnected: false) {
                    Image(systemName: "network").font(.system(size: 22))
                } action: { withAnimation(.smooth(duration: 0.3)) { isCustom = true } }
            }
        }
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 14) {
                Group {
                    if let logo = provider?.logo { LogoImage(logo: logo, size: 28) } else { Image(systemName: "network").font(.system(size: 24)) }
                }
                .frame(width: 52, height: 52)
                .background(.primary.opacity(0.06), in: .rect(cornerRadius: 13, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(provider?.name ?? "Other server").font(.title2.weight(.semibold))
                    if let provider {
                        Link(destination: provider.keyPage) {
                            Text("Create a key at \(provider.keyPage.host() ?? "") \(Image(systemName: "arrow.up.right"))")
                        }
                        .font(.callout)
                    } else {
                        Text(url ?? "Any server that speaks the OpenAI format").font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
            if isCustom, url == nil {
                Labeled("Address") { InputBox("Address", text: $address, prompt: "https://example.com/v1") }
            }
            Labeled(isCustom ? "API key (optional)" : "API key", hint: isCustom ? nil : "Kept in your Keychain and sent only to \(provider?.name ?? "this server").") {
                HStack(spacing: 8) {
                    InputBox("API key", text: $key, prompt: provider.map { $0.keyStart.isEmpty ? "Paste your key" : "\($0.keyStart)…" } ?? "Only if the server asks for one", isSecret: true)
                    Button("Paste") { key = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? key }
                }
            }
            if isCustom {
                Labeled("Model (optional)", hint: "Leave it empty to choose from the server's own list.") { InputBox("Model", text: $model, prompt: "Name of the model") }
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            }
        }
        .onChange(of: key) { problem = nil }
        .onChange(of: address) { problem = nil }
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if url == nil, provider != nil || isCustom {
                Button("Back") {
                    attempt?.cancel()
                    attempt = nil
                    withAnimation(.smooth(duration: 0.3)) { (provider, isCustom, key, problem) = (nil, false, "", nil) }
                }
                .disabled(isDone)
            }
            Spacer()
            if attempt != nil || isDone { StatusMark(isDone: isDone).frame(width: 20, height: 20) }
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            if provider != nil || isCustom {
                Button(isDone ? "Connected" : attempt != nil ? "Checking…" : "Connect", action: connect)
                    .buttonStyle(.borderedProminent).tint(Theme.button)
                    .keyboardShortcut(.defaultAction)
                    .disabled(attempt != nil || isDone || !isFilled)
            }
        }
    }

    private var server: String { provider?.url ?? address.trimmingCharacters(in: .whitespacesAndNewlines).trimmingSuffix("/") }
    private var isFilled: Bool { isCustom ? !server.isEmpty : !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func connect() {
        let server = server, key = key.trimmingCharacters(in: .whitespacesAndNewlines), typed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        do { _ = try ServerEngine.check(server, key: key) } catch { return problem = error.localizedDescription }
        problem = nil
        attempt = Task {
            defer { if !Task.isCancelled { attempt = nil } }
            do {
                var models = try await ServerEngine(url: server, model: isCustom ? typed : "", key: key).connect()
                try Task.checkCancellation()
                if !typed.isEmpty, isCustom, !models.contains(where: { $0.id == typed }) { models.insert(CloudModel(id: typed, name: typed, detail: ""), at: 0) }
                guard !models.isEmpty else { throw EngineError(isCustom ? "The server lists no models. Type the name of one." : "This key opens no models that write text.") }
                try Settings.shared.connect(server, key: key, models: models, model: isCustom && !typed.isEmpty ? typed : nil)
                withAnimation(.smooth) { isDone = true }
                try await Task.sleep(for: .seconds(1))
                dismiss()
            } catch {
                if !Task.isCancelled { withAnimation(.smooth) { problem = error.localizedDescription } }
            }
        }
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}

private struct ProviderTile<Icon: View>: View {
    var name: String
    var isConnected: Bool
    @ViewBuilder var icon: Icon
    var action: () -> Void
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        Button(action: action) {
            VStack(spacing: 9) {
                icon.frame(height: 28)
                Text(name).font(.callout.weight(.medium)).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 84)
            .background(.primary.opacity(isHovered ? 0.1 : 0.05), in: shape)
            .overlay { shape.strokeBorder(isHovered ? AnyShapeStyle(Theme.accent.opacity(0.7)) : AnyShapeStyle(.primary.opacity(0.08))) }
            .overlay(alignment: .topTrailing) {
                if isConnected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent).padding(8).accessibilityLabel("Connected") }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.smooth(duration: 0.15), value: isHovered)
    }
}

// MARK: - Models on this Mac

private struct LocalModelsSheet: View {
    @Bindable private var settings = Settings.shared
    private var downloads = ModelDownloads.shared
    @State private var removing: Removal<LocalModel>?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("On-device models").font(.title2.weight(.semibold))
                    Text("Download one to work offline and for free. Remove it at any time to get the space back.").foregroundStyle(.secondary)
                }
                VStack(spacing: 10) { ForEach(LocalModel.all) { card($0) } }
                Text("Claude and Codex understand better which word you meant.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(24)
            Divider()
            HStack {
                let used = LocalModel.all.filter(downloads.isReady).reduce(0) { $0 + $1.gigabytes }
                Text(used == 0 ? "Nothing downloaded" : "\(used.formatted(.number.precision(.fractionLength(1)))) GB in use").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(Theme.button)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 520)
        .tint(Theme.accent)
        .confirmationDialog("Remove \(removing?.subject.name ?? "")?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button("Remove", role: .destructive) { if let removing { remove(removing) } }
        } message: {
            Text("This frees \((removing?.subject.gigabytes ?? 0).formatted()) GB. You can download it again later.\(removing.map(succession) ?? "")")
        }
    }

    private func card(_ model: LocalModel) -> some View {
        let isUsed = settings.engine == .local && settings.localModel == model.id && downloads.isReady(model)
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        return HStack(spacing: 14) {
            LogoImage(logo: model.logo, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(model.name).font(.body.weight(.medium))
                    if model == .recommended {
                        Text("Best for this Mac").font(.caption.weight(.medium)).foregroundStyle(Theme.accent)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.accent.opacity(0.14), in: .capsule)
                    }
                }
                if let error = downloads.errors[model.id] {
                    Text(error).font(.callout).foregroundStyle(.orange)
                } else {
                    Text("\(model.strength) · \(model.gigabytes.formatted()) GB").font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            controls(model, isUsed: isUsed)
        }
        .padding(14)
        .background(.primary.opacity(0.05), in: shape)
        .overlay { shape.strokeBorder(isUsed ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(.primary.opacity(0.08)), lineWidth: isUsed ? 1.5 : 1) }
    }

    @ViewBuilder private func controls(_ model: LocalModel, isUsed: Bool) -> some View {
        if let progress = downloads.progress[model.id] {
            VStack(alignment: .trailing, spacing: 4) {
                ProgressView(value: progress).frame(width: 110)
                Text(progress, format: .percent.precision(.fractionLength(0))).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Button("Cancel") { downloads.cancel(model) }
        } else if downloads.isReady(model) {
            if isUsed {
                Label("In use", systemImage: "checkmark").foregroundStyle(Theme.accent)
            } else {
                Button("Use") {
                    withAnimation(.smooth) {
                        settings.localModel = model.id
                        settings.engine = .local
                    }
                }
            }
            Button("Remove", systemImage: "trash") { removing = Removal(subject: model, next: settings.successor(of: .local)) }
                .labelStyle(.iconOnly).buttonStyle(.borderless).help("Delete the downloaded files")
        } else {
            Button("Download") { downloads.start(model) }
        }
    }

    private func succession(_ removal: Removal<LocalModel>) -> String {
        let model = removal.subject
        guard settings.localModel == model.id, !LocalModel.all.contains(where: { $0 != model && $0.directory != nil }) else { return "" }
        return settings.engine == .local ? settings.succession(of: .local, next: removal.next) : ""
    }

    private func remove(_ removal: Removal<LocalModel>) {
        let model = removal.subject
        downloads.delete(model)
        guard settings.localModel == model.id else { return }
        if let other = LocalModel.all.first(where: { $0 != model && $0.directory != nil }) {
            settings.localModel = other.id
        } else if settings.engine == .local {
            // Nothing is left to answer, so the next engine that can takes over.
            settings.handOver(to: removal.next)
        }
    }
}
