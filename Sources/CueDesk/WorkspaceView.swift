import AppKit
import SwiftUI

struct WorkspaceView: View {
    let page: WorkspacePage
    @ObservedObject var workspace: InterviewWorkspace
    @ObservedObject var session: Session
    let open: (WorkspacePage) -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                ToolButton(symbol: "chevron.left", help: "Back", action: close)
                Text(page.title)
                    .font(.system(size: 16, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 51)
            Rectangle().fill(Color.workspaceDivider).frame(height: 1)
                .accessibilityHidden(true)
            switch page {
            case .profiles: ProfilesPane(workspace: workspace, session: session, done: close)
            case .stories: StoryBankPane(workspace: workspace, session: session)
            case .scratchpad: ScratchpadPane(session: session, done: close)
            case .practice: PracticePane(workspace: workspace, session: session) { open(.review) }
            case .review:
                ReviewPane(workspace: workspace, session: session) { open(.practice) }
            case .history:
                ReviewHistoryView(workspace: workspace) { open(.review) }
            }
            if (page == .profiles || page == .stories) && !workspace.issue.isEmpty {
                Notice(text: workspace.issue).padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.workspaceSurface)
        .tint(.workspaceAccent)
    }
}

private struct ProfilesPane: View {
    @ObservedObject var workspace: InterviewWorkspace
    @ObservedObject var session: Session
    let done: () -> Void
    @State private var name = ""
    @State private var deleting: InterviewProfile?
    private var canEdit: Bool { session.phase == .idle }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    if workspace.profiles.isEmpty {
                        Text("Save a role once and reuse its documents, round, and technical context.").foregroundStyle(.secondary)
                    }
                    ForEach(workspace.profiles) { profile in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(profile.name).fontWeight(.medium)
                                let details = [profile.context.role, profile.round.rawValue,
                                               profile.transcriptionLanguage?.title ?? ""].filter { !$0.isEmpty }
                                Text(details.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Use") { workspace.applyProfile(profile, to: session); done() }
                                .disabled(!canEdit)
                            ToolButton(symbol: "trash", help: "Delete \(profile.name)") { deleting = profile }
                        }
                    }
                } header: { Text("Saved profiles") }

                Section {
                    TextField("Profile name", text: $name, prompt: Text("e.g. Data analyst"))
                    TextField("Target role", text: $session.context.role)
                    Button("Save current setup") { workspace.saveProfile(name: name, replacing: nil, session: session) }
                        .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if let active = workspace.profiles.first(where: { $0.id == workspace.activeProfileID }) {
                        Button("Update \(active.name)") {
                            workspace.saveProfile(name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? active.name : name,
                                                  replacing: active.id, session: session)
                        }
                    }
                } header: { Text("Current setup") } footer: {
                    Text("Saving stores the imported résumé and job description in your local library.")
                }
                .disabled(!canEdit)
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .confirmationDialog("Delete saved profile?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                Button("Delete profile", role: .destructive) {
                    if let deleting { workspace.removeProfile(deleting.id) }
                    deleting = nil
                }
            }
    }
}

private struct StoryBankPane: View {
    @ObservedObject var workspace: InterviewWorkspace
    @ObservedObject var session: Session
    @State private var draft: InterviewStory?
    @State private var deleting: InterviewStory?

    var body: some View {
        if draft != nil {
            editor
        } else {
            Form {
                Section {
                    if workspace.stories.isEmpty {
                        Text("Add real examples for behavioral questions, including what you did and how it turned out.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(workspace.stories) { story in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 4) {
                                Text(story.title).fontWeight(.medium)
                                Spacer(minLength: 8)
                                Button("Edit") { draft = story }
                                ToolButton(symbol: "trash", help: "Delete \(story.title)") { deleting = story }
                            }
                            Toggle("Use in this session", isOn: Binding(
                                get: { session.context.stories.contains { $0.id == story.id } },
                                set: { workspace.selectStory(story, enabled: $0, session: session) }))
                                .toggleStyle(.switch)
                        }
                    }
                    Button("Add a story", systemImage: "plus") { draft = InterviewStory() }
                } header: { Text("Situations, actions and results") } footer: {
                    Text("Only selected stories are included as interview context. Stories are saved in your local library.")
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .confirmationDialog("Delete story?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
                    Button("Delete story", role: .destructive) {
                        if let deleting { workspace.removeStory(deleting.id, from: session) }
                        deleting = nil
                    }
                }
        }
    }

    @ViewBuilder private var editor: some View {
        if let draftBinding = Binding($draft) {
            VStack(spacing: 0) {
                Form {
                    TextField("Title", text: draftBinding.title, prompt: Text("e.g. Resolved a reporting outage"))
                    storyField("Situation", prompt: "What was happening?", text: draftBinding.situation)
                    storyField("Task", prompt: "What were you responsible for?", text: draftBinding.task)
                    storyField("Action", prompt: "What did you do?", text: draftBinding.action)
                    storyField("Result", prompt: "What happened afterward?", text: draftBinding.result)
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
                Divider()
                HStack {
                    Button("Cancel") { draft = nil }
                    Spacer()
                    Button("Save story") {
                        if workspace.saveStory(draftBinding.wrappedValue, to: session) { draft = nil }
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(draftBinding.wrappedValue.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(14)
            }
        }
    }

    private func storyField(_ title: String, prompt: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).fontWeight(.medium)
            TextField(prompt, text: text, axis: .vertical).lineLimit(1...4)
        }
    }
}

private struct ScratchpadPane: View {
    @ObservedObject var session: Session
    let done: () -> Void
    @State private var scratchpad = ""
    @State private var language = ""
    @State private var dialect = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Paste a schema, code snippet, sample input, or constraints. CueDesk uses this context on the next question.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 8) {
                TextField("Preferred coding language", text: $language)
                TextField("SQL dialect", text: $dialect)
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $scratchpad).font(.system(.callout, design: .monospaced))
                    .scrollContentBackground(.hidden).padding(5)
                    .accessibilityLabel("Technical scratchpad text")
                if scratchpad.isEmpty {
                    Text("Schema, constraints or code")
                        .font(.system(.callout, design: .monospaced)).foregroundStyle(.tertiary)
                        .padding(.horizontal, 10).padding(.vertical, 6).allowsHitTesting(false)
                }
            }
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            HStack {
                Text("Up to 7,500 characters are sent for each answer.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Use scratchpad") {
                    session.context.scratchpad = scratchpad
                    session.context.language = language
                    session.context.sqlDialect = dialect
                    done()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .onAppear {
            scratchpad = session.context.scratchpad
            language = session.context.language
            dialect = session.context.sqlDialect
        }
    }
}

private struct PracticePane: View {
    @ObservedObject var workspace: InterviewWorkspace
    @ObservedObject var session: Session
    let openReview: () -> Void
    @StateObject private var practice = PracticeSession()
    @StateObject private var voice = PracticeVoiceInput()
    @State private var round: Round = .technical
    @State private var speechLanguage: TranscriptionLanguage = .english
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    settings
                    switch practice.state {
                    case .idle:
                        Text("Practice up to four questions with follow-ups that use your answers.")
                            .font(.callout).foregroundStyle(.secondary)
                    case .waiting:
                        if practice.issue.isEmpty {
                            ProgressView(practice.items.isEmpty && practice.currentQuestion.isEmpty
                                         ? "Preparing your first question…" : "Preparing feedback…")
                        } else {
                            Notice(text: practice.issue)
                            Button("Retry") { practice.retry() }
                        }
                    case .answering:
                        questionEditor
                    case .finished:
                        Text("Mock interview complete").font(.headline)
                        Text("Review your answers and the coach’s feedback.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            Divider()
            footer.padding(14)
        }
        .onAppear {
            let reviewWorkspace = workspace
            practice.onReview = { [weak reviewWorkspace] review in reviewWorkspace?.review = review }
            if practice.state == .idle {
                round = session.round
                speechLanguage = session.transcriptionLanguage
            }
        }
        .onChange(of: practice.items.count) { _, _ in draft = "" }
        .onChange(of: voice.recording) { _, recording in
            guard practice.state == .answering, let recording else { return }
            appendRecording(recording.text)
        }
        .onChange(of: practice.readAloud) { _, enabled in if !enabled { practice.stopSpeaking() } }
        .onReceive(NotificationCenter.default.publisher(for: .stopPracticeVoiceInput)) { _ in
            practice.stopSpeaking()
            voice.stop()
        }
        .onDisappear {
            voice.cancel()
            _ = practice.finish()
        }
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Round", selection: $round) {
                ForEach(Round.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(practice.state != .idle)
            Picker("Interview language", selection: $speechLanguage) {
                ForEach(TranscriptionLanguage.allCases, id: \.self) { language in
                    Text(language.title).tag(language)
                }
            }
            .disabled(practice.state != .idle)
            Toggle("Read questions aloud", isOn: $practice.readAloud)
                .toggleStyle(.switch)
            let role = session.context.role
            let context = role.isEmpty ? session.job.name : role
            if !context.isEmpty {
                Label(context, systemImage: "briefcase").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var questionEditor: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Question \(practice.items.count + 1) of \(practice.questionLimit)")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                ToolButton(symbol: "speaker.wave.2", help: "Replay question") { practice.speakQuestion() }
                    .disabled(voice.isActive)
            }
            Text(practice.currentQuestion)
                .font(.system(size: 19, weight: .semibold))
                .textSelection(.enabled)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $draft)
                    .scrollContentBackground(.hidden)
                    .padding(5).frame(minHeight: 106)
                    .accessibilityLabel("Your mock interview answer")
                if draft.isEmpty {
                    Text("Type your answer or record it below.")
                        .foregroundStyle(.tertiary).padding(.horizontal, 10).padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
            }
            .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            voiceControls
        }
    }

    private var voiceControls: some View {
        VStack(alignment: .leading, spacing: 7) {
            switch voice.state {
            case .idle:
                Button("Record answer", systemImage: "mic") {
                    practice.stopSpeaking()
                    voice.start(language: speechLanguage)
                }
                Text("Recording sends microphone audio to ElevenLabs. Review the transcript before submitting.")
                    .font(.caption).foregroundStyle(.secondary)
            case .connecting:
                HStack {
                    ProgressView("Connecting microphone…").controlSize(.small)
                    Spacer()
                    Button("Cancel") { voice.stop() }
                }
            case .recording:
                Button("Stop recording", systemImage: "stop.circle") { voice.stop() }
            case .finishing:
                ProgressView("Finishing transcript…").controlSize(.small)
            }
            if voice.isActive, !voice.transcript.isEmpty {
                Text(voice.transcript)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .accessibilityLabel("Live transcript. \(voice.transcript)")
            }
            if !voice.issue.isEmpty { Notice(text: voice.issue) }
        }
    }

    @ViewBuilder private var footer: some View {
        switch practice.state {
        case .idle:
            HStack {
                Text("Your submitted answers and job context go to your answer provider.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Start practice") {
                    practice.start(round: round, role: session.context.role, job: session.job.text,
                                   language: session.context.language, dialect: session.context.sqlDialect,
                                   speechLanguage: speechLanguage)
                }
                .buttonStyle(PanelActionButtonStyle()).keyboardShortcut(.defaultAction)
                .disabled(session.phase != .idle || session.preflightActive)
            }
        case .answering, .waiting:
            HStack {
                Button("Finish early", action: finish)
                    .disabled(!practice.hasAnswers || voice.isActive)
                Spacer()
                if practice.state == .answering {
                    Button("Submit answer") { practice.submit(draft) }
                        .buttonStyle(PanelActionButtonStyle()).keyboardShortcut(.defaultAction)
                        .disabled(voice.isActive || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        case .finished:
            Button("Open review", action: finish)
                .buttonStyle(PanelActionButtonStyle()).keyboardShortcut(.defaultAction)
        }
    }

    private func finish() {
        voice.cancel()
        if practice.finish() != nil { openReview() }
    }

    private func appendRecording(_ text: String) {
        let existing = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        draft = existing.isEmpty ? text : existing + "\n\n" + text
    }
}
