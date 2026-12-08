import SwiftUI

@MainActor
struct ProviderSettingsView: View {
    let language: TranscriptionLanguage
    let close: () -> Void

    @State private var apiKey = ""
    @State private var agentID = ""
    @State private var savedAgentID = ""
    @State private var hasSavedKey = false
    @State private var answerProvider = AnswerProvider.elevenLabs
    @State private var savedAnswerProvider = AnswerProvider.elevenLabs
    @State private var fireworksAPIKey = ""
    @State private var hasSavedFireworksKey = false
    @State private var fireworksModel = ""
    @State private var savedFireworksModel = ""
    @State private var hasSavedSettings = false
    @State private var hasReadIssue = false
    @State private var loading = true
    @State private var saving = false
    @State private var confirmRemoval = false
    @State private var checkTask: Task<Void, Never>?
    @State private var checked: [ProviderCheck: CheckResult] = [:]
    @State private var notice = ""
    @State private var issue = ""

    private let store = ProviderConfigurationStore()

    private enum CheckResult: Sendable {
        case ready
        case failed(String)
    }

    private var hasManagedKey: Bool {
        ProviderConfigurationStore.isManaged("ELEVENLABS_API_KEY")
    }

    private var hasManagedAgent: Bool {
        ProviderConfigurationStore.isManaged("ELEVENLABS_AGENT_ID")
    }

    private var fireworksModelPlaceholder: String {
        if !hasSavedFireworksKey, fireworksAPIKey.isEmpty,
           let model = ProcessInfo.processInfo.environment["FIREWORKS_MODEL"], !model.isEmpty {
            return model
        }
        return ProviderConfiguration.defaultFireworksModel
    }

    private var draft: ProviderConfiguration {
        ProviderConfiguration(apiKey: apiKey, agentID: agentID,
                              answerProvider: answerProvider, fireworksAPIKey: fireworksAPIKey,
                              fireworksModel: fireworksModel)
    }

    private var hasChanges: Bool {
        !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || agentID != savedAgentID ||
            !fireworksAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
            fireworksModel != savedFireworksModel || answerProvider != savedAnswerProvider
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                ToolButton(symbol: "chevron.left", help: "Back", action: close)
                    .disabled(saving)
                Text("Provider connections").font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 51)
            Divider()

            Form {
                Section {
                    if hasManagedKey {
                        LabeledContent("API key", value: "Managed by environment")
                    } else {
                        SecureField(hasSavedKey ? "Replace saved API key" : "API key", text: $apiKey)
                            .textContentType(.password)
                    }
                } header: {
                    Text("ElevenLabs transcription")
                } footer: {
                    Text("This connection transcribes call audio and mock interview recordings.")
                }
                .disabled(loading || saving || checkTask != nil)

                Section {
                    Picker("Provider", selection: $answerProvider) {
                        ForEach(AnswerProvider.allCases) { provider in
                            Text(provider.title).tag(provider)
                        }
                    }
                    if answerProvider == .fireworks {
                        SecureField(hasSavedFireworksKey ? "Replace Fireworks API key" : "Fireworks API key",
                                    text: $fireworksAPIKey)
                            .textContentType(.password)
                        TextField("Fireworks model", text: $fireworksModel, prompt: Text(fireworksModelPlaceholder))
                            .autocorrectionDisabled()
                    } else if hasManagedAgent {
                        LabeledContent("Agent ID", value: "Managed by environment")
                    } else {
                        TextField("Agent ID (optional)", text: $agentID).autocorrectionDisabled()
                    }
                    if hasSavedSettings || hasReadIssue {
                        Button("Remove saved settings…", role: .destructive) { confirmRemoval = true }
                    }
                } header: {
                    Text("Answers and coaching")
                } footer: {
                    if answerProvider == .fireworks {
                        Text("A saved key uses GLM-5.3-Flash unless you specify another model.")
                    } else {
                        Text("With no agent ID, CueDesk can create a private agent.")
                    }
                }
                .disabled(loading || saving || checkTask != nil)

                Section {
                    ForEach(ProviderCheck.allCases, id: \.self) { check in
                        if let result = checked[check] {
                            switch result {
                            case .ready:
                                Label(check.title + checkStatus(check),
                                      systemImage: "checkmark.circle")
                                    .foregroundStyle(Color.workspaceAccent)
                            case .failed(let detail):
                                VStack(alignment: .leading, spacing: 3) {
                                    Label(check.title, systemImage: "exclamationmark.circle")
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if checkTask == nil {
                        Button("Test connection", systemImage: "network") {
                            test([.transcription, answerProvider == .fireworks ? .sampleAnswer : .answers])
                        }
                            .disabled(loading || saving)
                        if answerProvider == .elevenLabs {
                            Button("Test sample answer", systemImage: "text.bubble") { test([.sampleAnswer]) }
                                .disabled(loading || saving)
                        }
                    } else {
                        HStack {
                            ProgressView("Checking connection…").controlSize(.small)
                            Spacer()
                            Button("Cancel", action: cancelTest)
                        }
                    }
                } footer: {
                    Text("Test a draft before saving it. The sample answer sends a stock prompt. Both checks leave your audio and interview documents on your Mac.")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)

            if !issue.isEmpty { Notice(text: issue).padding(.horizontal, 14).padding(.bottom, 8) }
            Divider()
            HStack {
                if loading {
                    ProgressView("Reading provider settings…").controlSize(.small)
                } else if !notice.isEmpty {
                    Text(notice).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(saving ? "Saving…" : "Save settings") { save(removing: false) }
                    .buttonStyle(PanelActionButtonStyle())
                    .disabled(loading || saving || checkTask != nil || !hasChanges)
            }
            .padding(14)
        }
        .task { await load() }
        .onChange(of: draft) { _, _ in checked = [:] }
        .onDisappear {
            apiKey = ""
            fireworksAPIKey = ""
            cancelTest()
        }
        .confirmationDialog("Remove CueDesk’s saved provider settings?", isPresented: $confirmRemoval) {
            Button("Remove settings", role: .destructive) { save(removing: true) }
        } message: {
            Text("This clears the settings entered here. Environment and administrator settings stay available.")
        }
    }

    private func checkStatus(_ check: ProviderCheck) -> String {
        if check == .sampleAnswer { return " received" }
        return " connected"
    }

    private func load() async {
        defer { loading = false }
        do {
            let configuration = try await Task.detached { [store] in try store.load() }.value
            if !Task.isCancelled { show(configuration) }
        } catch {
            if !Task.isCancelled {
                hasReadIssue = true
                issue = error.localizedDescription
            }
        }
    }

    private func save(removing: Bool) {
        guard !saving, !loading, checkTask == nil else { return }
        saving = true
        issue = ""
        notice = ""
        let pending = draft
        Task {
            defer { saving = false }
            do {
                let configuration = try await Task.detached { [store] in
                    let next: ProviderConfiguration
                    if removing {
                        next = ProviderConfiguration()
                    } else {
                        next = try Self.proposedConfiguration(store: store, draft: pending)
                    }
                    try store.save(next)
                    return next
                }.value
                await LocalBackend.shared.reloadConfiguration()
                checked = [:]
                show(configuration)
                notice = removing ? "Saved settings removed." : "Settings saved."
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    private func show(_ configuration: ProviderConfiguration) {
        hasReadIssue = false
        apiKey = ""
        fireworksAPIKey = ""
        hasSavedKey = !configuration.apiKey.isEmpty
        hasSavedFireworksKey = !(configuration.fireworksAPIKey ?? "").isEmpty
        hasSavedSettings = !configuration.isEmpty
        agentID = configuration.agentID
        savedAgentID = configuration.agentID
        answerProvider = configuration.selectedAnswerProvider()
        savedAnswerProvider = answerProvider
        fireworksModel = configuration.fireworksModel ?? ""
        savedFireworksModel = fireworksModel
    }

    private nonisolated static func proposedConfiguration(store: ProviderConfigurationStore,
                                                          draft: ProviderConfiguration) throws -> ProviderConfiguration {
        let previous = try store.load()
        let key = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let fireworks = draft.fireworksAPIKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return try ProviderConfiguration.validated(
            apiKey: key.isEmpty ? previous.apiKey : key, agentID: draft.agentID,
            answerProvider: draft.answerProvider,
            fireworksAPIKey: fireworks.isEmpty ? previous.fireworksAPIKey : fireworks,
            fireworksModel: draft.fireworksModel
        )
    }

    private func test(_ checks: [ProviderCheck]) {
        guard checkTask == nil else { return }
        issue = ""
        for check in checks { checked[check] = nil }
        let pending = draft
        let useDraft = hasChanges
        checkTask = Task {
            defer { if !Task.isCancelled { checkTask = nil } }
            do {
                let backend: LocalBackend
                if useDraft {
                    let configuration = try await Task.detached { [store] in
                        try Self.proposedConfiguration(store: store, draft: pending)
                    }.value
                    try Task.checkCancellation()
                    backend = LocalBackend(loadConfiguration: { configuration })
                } else {
                    backend = .shared
                }
                await withTaskGroup(of: (ProviderCheck, CheckResult).self) { group in
                    for check in checks {
                        group.addTask { [language] in
                            do {
                                try await check.verify(timeout: check == .sampleAnswer ? .seconds(32) : .seconds(19)) { check in
                                    try await backend.socket(check.route, language: language)
                                }
                                return (check, .ready)
                            } catch let error as ProviderFailure {
                                return (check, .failed(error.localizedDescription))
                            } catch let error as CueError {
                                return (check, .failed(error.localizedDescription))
                            } catch {
                                return (check, .failed("The service didn’t finish the test. Check your network and provider settings."))
                            }
                        }
                    }
                    for await (check, result) in group where !Task.isCancelled { checked[check] = result }
                }
                if useDraft { await backend.reloadConfiguration() }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func cancelTest() {
        checkTask?.cancel()
        checkTask = nil
    }
}
