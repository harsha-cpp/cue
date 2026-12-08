import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// The live interview panel: one running feed of questions and answers, newest at the bottom.
/// The answer being written scrolls to the top of the panel so it reads from its first line.
struct LiveView: View {
    @ObservedObject var session: Session
    var showSetup: () -> Void = {}
    var hideForScreenSharing: (() -> Void)?
    var beginScreenSelection: (() -> (() -> Void))? = nil
    var registeredShortcuts: Set<CueDeskShortcut> = []

    @AppStorage("answerDepth") private var depth = AnswerDepth.detailed
    @AppStorage("answerTextSize") private var textSize = AnswerTextSize.large
    @StateObject private var regionCapture = PromptRegionCapture()
    @StateObject private var scrollIntent = ScrollIntent()
    @State private var captureTask: Task<Void, Never>?
    @State private var captureID: UUID?
    @State private var captureIssue = ""
    @State private var importingImage = false
    @State private var draft = ""
    @State private var reviewingCapture = false
    @State private var editingID: UUID?
    @State private var following = true
    @State private var jumpRequest = 0
    @State private var transcriptShown = false
    @FocusState private var inputFocused: Bool

    private static let feedSpace = "CueDesk.feed"
    private var live: Bool { session.phase == .listening }
    private var manual: Bool { session.generationMode == .manual }
    private var audioSession: Bool { !session.isWritten && !session.isSample }
    /// The card the feed follows: the answer being written, otherwise the newest question.
    private var focusID: UUID? { session.writingCardID ?? session.cards.last?.id }
    private var canImportPrompt: Bool { live && captureTask == nil && !importingImage }
    private var canSubmit: Bool { live && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Rectangle().fill(Color.workspaceDivider).frame(height: 1).accessibilityHidden(true)
            ZStack(alignment: .bottom) {
                if session.cards.isEmpty { emptyState } else { feed }
                if !following, focusID != nil { jumpButton }
            }
            .frame(maxHeight: .infinity)
            notices
            if session.repeatingQuestionFromMicrophone { repeatQuestionBar }
            if manual && audioSession && session.hasUnansweredDetectedQuestion { manualPrompt }
            if !session.isWritten { captionBar }
            inputBar
        }
        .background(shortcuts)
        .fileImporter(isPresented: $importingImage, allowedContentTypes: [.image]) { result in
            switch result {
            case .success(let url): importOCR { try await PromptOCR.readImage(at: url) }
            case .failure(let error): captureIssue = error.localizedDescription
            }
        }
        .onAppear { scrollIntent.start() }
        .onDisappear {
            cancelOCR()
            scrollIntent.stop()
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 8) {
            status
            Spacer(minLength: 6)
            Picker("Round", selection: $session.round) {
                ForEach(Round.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
            .help("Interview round for the next answers")
            HStack(spacing: 0) {
                ToolButton(symbol: session.phase == .paused ? "play.fill" : "pause.fill",
                           help: session.phase == .paused ? "Resume (⌃⌥⌘P)" : "Pause (⌃⌥⌘P)") {
                    if session.phase == .paused { session.start() } else { session.pause() }
                }
                .disabled(session.phase == .idle)
                ToolButton(symbol: "stop.fill", help: "End session (⌃⌥⌘S)") { session.stop() }
                if let hideForScreenSharing {
                    ToolButton(symbol: "eye.slash", help: "Hide for screen sharing (\(ScreenSharingShortcut.keys) to restore)",
                               action: hideForScreenSharing)
                }
                moreMenu
            }
        }
        .padding(.leading, 14).padding(.trailing, 6)
        .frame(height: 46)
        .background(WindowDragArea())
    }

    private var status: some View {
        HStack(spacing: 7) {
            Group {
                if session.phase == .connecting {
                    ProgressView().controlSize(.mini)
                } else {
                    Circle().fill(statusColor).frame(width: 8, height: 8)
                }
            }
            .frame(width: 12)
            .accessibilityHidden(true)
            Text(statusTitle).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).layoutPriority(1)
            if live && audioSession, let scope = session.captureScope {
                Text(scope).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    .help("Capturing \(scope)")
            }
            if live && audioSession {
                if session.silent { Chip(text: "No audio", tint: .orange).fixedSize() }
                else { LevelMeter(level: session.level) }
            }
            if session.isSample { Chip(text: "Sample") }
            if manual && audioSession { Chip(text: "On demand", tint: Color.workspaceAccent) }
        }
        .accessibilityElement(children: .combine)
    }

    private var statusTitle: String {
        switch session.phase {
        case .connecting: session.reconnecting ? "Reconnecting" : "Connecting"
        case .paused: "Paused"
        case .idle: "Ended"
        case .listening: session.isWritten ? "Written prompts" : "Listening"
        }
    }

    private var statusColor: Color {
        switch session.phase {
        case .listening: .green
        case .paused: .orange
        default: .secondary
        }
    }

    private var moreMenu: some View {
        Menu {
            if audioSession {
                Picker("Answers", selection: $session.generationMode) {
                    Text("Automatic").tag(GenerationMode.automatic)
                    Text("On demand").tag(GenerationMode.manual)
                }
            }
            Picker("Detail", selection: $depth) {
                Text("Full answer").tag(AnswerDepth.detailed)
                Text("Key points").tag(AnswerDepth.points)
                Text("Opening line").tag(AnswerDepth.opening)
            }
            Picker("Text size", selection: $textSize) {
                ForEach(AnswerTextSize.allCases) { Text($0.rawValue).tag($0) }
            }
            Divider()
            if audioSession {
                Button("Send latest question") { session.answerLatestQuestion() }.disabled(!live)
                Button(session.repeatingQuestionFromMicrophone ? "Send repeated question" : "Repeat question by voice") {
                    session.toggleQuestionRepeat()
                }
                .disabled(!live || (session.repeatingQuestionFromMicrophone && !session.questionRepeatReady))
                Toggle("Include my microphone", isOn: $session.microphoneEnabled)
                Button("Show transcript") { transcriptShown = true }
            }
            Button("Copy latest answer", action: copyLatest)
                .disabled(session.cards.last?.answer.isEmpty ?? true)
            Divider()
            Menu("Keyboard shortcuts") {
                ForEach(CueDeskShortcut.allCases.filter { registeredShortcuts.contains($0) }, id: \.self) { shortcut in
                    Text("\(shortcut.title)  \(shortcut.display)")
                }
                Text("Type a question  ⌘N")
            }
            Button("Session setup…", action: showSetup)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .tint(.secondary)
        .padding(.horizontal, 6)
        .help("More")
        .accessibilityLabel("More options")
    }

    private var repeatQuestionBar: some View {
        HStack {
            Image(systemName: "mic.fill").foregroundStyle(Color.workspaceAccent)
            Text(session.questionRepeatFinishing ? "Finishing transcription…" : session.questionRepeatReady
                 ? "Repeat the question aloud. Press \(CueDeskShortcut.repeatQuestion.display) to send."
                 : "Connecting your microphone…")
            Spacer(minLength: 4)
            if session.questionRepeatReady && !session.questionRepeatFinishing {
                Button("Send") { session.toggleQuestionRepeat() }
            }
        }
        .font(.system(size: 12)).padding(.horizontal, 14).padding(.vertical, 8)
        .background(Color.workspaceAccent.opacity(0.08))
    }

    // MARK: Feed

    private var feed: some View {
        GeometryReader { outer in
            let viewport = outer.size.height
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(session.cards.enumerated()), id: \.element.id) { index, card in
                            if index > 0 {
                                Rectangle().fill(Color.workspaceDivider.opacity(0.7)).frame(height: 1)
                                    .padding(.horizontal, 18).accessibilityHidden(true)
                            }
                            QAEntry(card: card, live: live, sample: session.isSample,
                                    latest: card.id == session.cards.last?.id,
                                    depth: depth, size: textSize, evidence: evidenceSources(for: card),
                                    editingID: $editingID,
                                    retry: { session.retryAnswer(id: card.id) },
                                    edit: { session.editQuestion(id: card.id, text: $0) },
                                    refine: { session.refineAnswer(id: card.id, instruction: $0) })
                                // The last card fills the panel so a new question can scroll to the top.
                                .frame(minHeight: card.id == session.cards.last?.id ? max(viewport - 8, 0) : nil,
                                       alignment: .top)
                                .background {
                                    if card.id == focusID {
                                        GeometryReader { geometry in
                                            Color.clear.preference(key: FocusFrameKey.self,
                                                                   value: geometry.frame(in: .named(Self.feedSpace)))
                                        }
                                    }
                                }
                                .id(card.id)
                        }
                    }
                }
                .coordinateSpace(.named(Self.feedSpace))
                .onPreferenceChange(FocusFrameKey.self) { frame in
                    // Only the reader's own scrolling changes whether the feed follows new answers.
                    guard scrollIntent.isRecent else { return }
                    following = frame.maxY > 56 && frame.minY < viewport - 56
                }
                .onChange(of: focusID) { _, id in
                    guard following, let id else { return }
                    withAnimation(.snappy(duration: 0.32)) { proxy.scrollTo(id, anchor: .top) }
                }
                .onChange(of: jumpRequest) {
                    guard let focusID else { return }
                    following = true
                    withAnimation(.snappy(duration: 0.32)) { proxy.scrollTo(focusID, anchor: .top) }
                }
                .onChange(of: viewport) {
                    // The last card's height depends on the viewport, so anchor again after a resize.
                    guard following, let focusID else { return }
                    proxy.scrollTo(focusID, anchor: .top)
                }
                .onAppear {
                    // Wait one pass so the last card has its full height before anchoring to it.
                    DispatchQueue.main.async {
                        if following, let focusID { proxy.scrollTo(focusID, anchor: .top) }
                    }
                }
            }
        }
    }

    private var jumpButton: some View {
        Button { jumpRequest += 1 } label: {
            Label(session.writing ? "Live answer" : "Latest question", systemImage: "arrow.down")
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 12).padding(.vertical, 7)
                .foregroundStyle(Color.workspaceActionText)
                .background(Color.workspaceAccent, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
        }
        .buttonStyle(.plain)
        .padding(.bottom, 12)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func evidenceSources(for card: AnswerCard) -> [CandidateEvidenceSource] {
        guard card.round == .hr else { return [] }
        return [CandidateEvidenceSource(name: "Résumé", text: session.resume.text)] +
            session.context.stories.map { CandidateEvidenceSource(name: $0.title, text: $0.evidenceText) }
    }

    // MARK: Empty state

    private var emptyState: some View {
        let (title, detail): (String, String) = switch session.phase {
        case .connecting where session.reconnecting: ("Reconnecting…", "Your questions and answers are kept.")
        case .connecting: ("Connecting to \(session.captureScope ?? "your call")…", "This usually takes a second or two.")
        case .paused where session.isWritten: ("Paused", "Resume to send a written prompt.")
        case .paused: ("Paused", "Resume when you’re ready to keep listening.")
        case .listening where session.isWritten: ("Ask a written question", "Type or paste it below, or capture it from your screen with +.")
        case .listening where session.isSample: ("Sample session", "Choose Next question to see an answer.")
        case .listening where manual: ("Listening · on demand", "When a question is asked, choose Answer or press ⌃⌥⌘Return.")
        case .listening: ("Listening for a question", "Answers appear here as soon as the interviewer finishes asking.")
        case .idle: ("Session ended", "Start a new session from the menu bar.")
        }
        return VStack(spacing: 10) {
            Image(systemName: session.isWritten ? "text.viewfinder" : "waveform")
                .font(.system(size: 28, weight: .medium))
                .foregroundStyle(live ? Color.workspaceAccent : Color.secondary)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: live && audioSession)
                .padding(.bottom, 4)
                .accessibilityHidden(true)
            Text(title).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.center)
            Text(detail).font(.system(size: 12.5)).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).frame(maxWidth: 280)
            if session.phase == .paused {
                Button("Resume") { session.start() }
                    .buttonStyle(PanelActionButtonStyle()).padding(.top, 4)
            } else if session.isWritten && live {
                Button("Capture from screen", systemImage: "text.viewfinder", action: captureRegion)
                    .disabled(!canImportPrompt).padding(.top, 4)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Bottom

    @ViewBuilder private var notices: some View {
        if session.phase == .paused && !session.cards.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "pause.circle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text(session.isWritten ? "Paused. Resume to send prompts." : "Paused. CueDesk isn’t listening.")
                    .font(.system(size: 12.5))
                Spacer(minLength: 6)
                Button("Resume") { session.start() }
                    .buttonStyle(PanelActionButtonStyle())
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Color.orange.opacity(0.08))
        }
        if !session.issue.isEmpty {
            Notice(text: session.issue).padding(.horizontal, 12).padding(.bottom, 8)
        }
        if !captureIssue.isEmpty {
            Notice(text: captureIssue).padding(.horizontal, 12).padding(.bottom, 8)
        }
    }

    private var manualPrompt: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("New question").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.workspaceAccent)
                Text(session.latestDetectedQuestion).font(.system(size: 13)).lineLimit(2)
            }
            Spacer(minLength: 6)
            Button("Answer") {
                following = true
                session.answerLatestQuestion()
            }
            .buttonStyle(PanelActionButtonStyle())
            .disabled(!live)
            .help("Answer the latest question (⌃⌥⌘Return)")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(Color.workspaceAccent.opacity(0.08))
    }

    private var captionBar: some View {
        let heard = session.partial.isEmpty ? session.transcriptTurns.last?.text : session.partial
        let placeholder = !live ? "" : (session.noSpeech ? "Audio detected. Waiting for speech…" : "Waiting for the interviewer…")
        return HStack(spacing: 8) {
            Image(systemName: "captions.bubble").font(.system(size: 11))
                .foregroundStyle(.tertiary).accessibilityHidden(true)
            Text(heard ?? placeholder)
                .font(.system(size: 12))
                .foregroundStyle(session.partial.isEmpty ? .tertiary : .secondary)
                .lineLimit(1).truncationMode(.head)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Heard: \(heard ?? placeholder)")
            if session.isSample {
                Button("Next question") {
                    following = true
                    session.nextSample()
                }
                .buttonStyle(.borderless).font(.system(size: 11.5, weight: .semibold))
                .disabled(!live)
            } else if live, heard != nil {
                Button("Answer this") {
                    following = true
                    session.answerLatestQuestion()
                }
                .buttonStyle(.borderless).font(.system(size: 11.5, weight: .semibold))
                .help("Answer the latest question (⌃⌥⌘Return)")
            }
            Button { transcriptShown.toggle() } label: {
                Image(systemName: "text.alignleft").font(.system(size: 11.5))
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Transcript")
            .accessibilityLabel("Show transcript")
            .popover(isPresented: $transcriptShown, arrowEdge: .top) { TranscriptPanel(session: session) }
        }
        .padding(.horizontal, 14)
        .frame(height: 32)
        .background(Color.primary.opacity(0.03))
        .overlay(alignment: .top) {
            Rectangle().fill(Color.workspaceDivider.opacity(0.7)).frame(height: 1).accessibilityHidden(true)
        }
    }

    private var inputBar: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return VStack(alignment: .leading, spacing: 6) {
            if reviewingCapture {
                Text("Check the captured text, then press Return to answer it.")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            HStack(alignment: .center, spacing: 6) {
                Menu {
                    Button("Capture screen area", action: captureRegion).disabled(!canImportPrompt)
                    Button("Import a screenshot…") { importingImage = true }.disabled(!canImportPrompt)
                    Button("Read image from clipboard", action: readClipboard).disabled(!canImportPrompt)
                    if captureTask != nil {
                        Divider()
                        Button("Cancel image capture", action: cancelOCR)
                    }
                } label: {
                    Image(systemName: captureTask == nil ? "plus" : "text.viewfinder")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .tint(.secondary)
                .disabled(!live)
                .help("Add a question from your screen")
                .accessibilityLabel("Add a question from your screen")
                TextField(session.isWritten ? "Type or paste a question" : "Ask your own question…",
                          text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...6)
                    .focused($inputFocused)
                    .onSubmit(submitDraft)
                    .onExitCommand { clearDraft() }
                    .disabled(!live)
                Button(action: submitDraft) {
                    Image(systemName: "arrow.up.circle.fill").font(.system(size: 19))
                }
                .buttonStyle(.plain)
                .foregroundStyle(canSubmit ? Color.workspaceAccent : Color.secondary.opacity(0.35))
                .disabled(!canSubmit)
                .help("Answer this question")
                .accessibilityLabel("Answer this question")
            }
            .padding(.leading, 8).padding(.trailing, 6).padding(.vertical, 6)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.75), in: shape)
            .overlay(shape.strokeBorder(inputFocused ? Color.workspaceAccent.opacity(0.55) : Color.workspaceDivider))
        }
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 10)
    }

    /// Hidden buttons that give the panel its keyboard shortcuts.
    private var shortcuts: some View {
        ZStack {
            Button("Ask a question") { focusInput() }.keyboardShortcut("n")
            Button("Copy latest answer", action: copyLatest).keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Regenerate latest answer") {
                guard live, let card = session.cards.last else { return }
                if case .interrupted = card.status { session.retryAnswer(id: card.id) }
                else { session.editQuestion(id: card.id, text: card.question) }
            }
            .keyboardShortcut("r")
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    // MARK: Actions

    private func focusInput() {
        guard live else { return }
        NSApp.windows.first { $0 is MenuBarPanel }?.makeKey()
        DispatchQueue.main.async { inputFocused = true }
    }

    private func clearDraft() {
        draft = ""
        reviewingCapture = false
        inputFocused = false
    }

    private func submitDraft() {
        let question = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, live else { return }
        following = true
        session.ask(question)
        clearDraft()
    }

    private func copyLatest() {
        guard let answer = session.cards.last?.answer, !answer.isEmpty else { return }
        copyToPasteboard(answer)
    }

    private func captureRegion() {
        guard canImportPrompt else { return }
        let restore = beginScreenSelection?()
        importOCR(restore: restore) { try await regionCapture.recognizeSelection() }
    }

    private func readClipboard() {
        guard canImportPrompt else { return }
        do {
            let data = try PromptOCR.clipboardImage()
            importOCR { try await PromptOCR.readImage(data) }
        } catch {
            captureIssue = error.localizedDescription
        }
    }

    private func importOCR(restore: (() -> Void)? = nil, operation: @escaping () async throws -> String?) {
        guard live, captureTask == nil else { restore?(); return }
        captureIssue = ""
        let job = UUID()
        captureID = job
        captureTask = Task {
            defer {
                if captureID == job {
                    captureTask = nil
                    captureID = nil
                }
                restore?()
            }
            do {
                let recognized = try await operation()
                try Task.checkCancellation()
                if let recognized, live {
                    draft = recognized
                    reviewingCapture = true
                    focusInput()
                }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { captureIssue = error.localizedDescription }
            }
        }
    }

    private func cancelOCR() {
        captureTask?.cancel()
        regionCapture.cancel()
    }
}

// MARK: - Question and answer

private struct QAEntry: View {
    let card: AnswerCard
    let live: Bool
    let sample: Bool
    let latest: Bool
    let depth: AnswerDepth
    let size: AnswerTextSize
    let evidence: [CandidateEvidenceSource]
    @Binding var editingID: UUID?
    let retry: () -> Void
    let edit: (String) -> Void
    let refine: (String) -> Void
    @State private var hovering = false
    @State private var editText = ""
    @State private var copied = false
    @FocusState private var editFocused: Bool

    private var editing: Bool { editingID == card.id }
    private var complete: Bool { card.status == .complete }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            question
            answer
            if complete && (latest || hovering) { actions }
        }
        .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder private var question: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Text("Q")
                .font(.system(size: size.question - 1, weight: .bold, design: .rounded))
                .foregroundStyle(Color.workspaceAccent)
                .accessibilityHidden(true)
            if editing {
                VStack(alignment: .trailing, spacing: 8) {
                    TextField("Question", text: $editText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.system(size: size.question, weight: .medium))
                        .lineLimit(1...6)
                        .focused($editFocused)
                        .onSubmit(saveEdit)
                        .onExitCommand { editingID = nil }
                    HStack(spacing: 8) {
                        Button("Cancel") { editingID = nil }
                        Button("Update answer", action: saveEdit)
                            .buttonStyle(.borderedProminent)
                            .disabled(editText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !live)
                    }
                    .controlSize(.small)
                }
            } else {
                Text(card.question)
                    .font(.system(size: size.question, weight: .medium))
                    .foregroundStyle(Color.primary.opacity(0.78))
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .background(Color.primary.opacity(0.045), in: shape)
        .accessibilityElement(children: editing ? .contain : .combine)
        .accessibilityLabel(editing ? "Edit question" : "Question: \(card.question)")
    }

    @ViewBuilder private var answer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !card.answer.isEmpty {
                AnswerBody(text: card.answer, depth: depth, evidenceSources: evidence, size: size)
                    .equatable()
            }
            switch card.status {
            case .streaming:
                HStack(spacing: 7) {
                    ProgressView().controlSize(.mini)
                    Text(card.answer.isEmpty ? "Writing an answer…" : "Writing…")
                }
                .font(.system(size: 12)).foregroundStyle(.secondary)
            case .queued:
                Label("Up next", systemImage: "clock")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            case .interrupted(let reason):
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle").foregroundStyle(.orange).accessibilityHidden(true)
                    Text(reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 6)
                    Button("Retry", action: retry).controlSize(.small).disabled(!live)
                }
                .font(.system(size: 12))
            case .complete:
                EmptyView()
            }
        }
        .padding(.horizontal, 4)
    }

    private var actions: some View {
        let technical = card.round == .technical
        return HStack(spacing: 2) {
            ActionChip(title: copied ? "Copied" : "Copy", symbol: copied ? "checkmark" : "doc.on.doc") {
                copyToPasteboard(card.answer)
                copied = true
                Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
            }
            if live && !sample {
                ActionChip(title: "Shorter", symbol: "text.append") {
                    refine("Give only a short spoken answer and the most important detail.")
                }
                ActionChip(title: "Redo", symbol: "arrow.clockwise") { edit(card.question) }
                Menu {
                    Button(technical ? "Explain the trade-off" : "Clarify my role") {
                        refine(technical
                               ? "Explain the main trade-off, what it costs and when the alternative would fit better."
                               : "Clarify what I personally did and which result my supplied example supports.")
                    }
                    Button("Add an example") {
                        refine(technical
                               ? "Include one short, concrete example that illustrates the current answer."
                               : "Use one relevant example from my résumé or saved stories. Flag any missing details.")
                    }
                    Divider()
                    Button("Correct the question…") {
                        editText = card.question
                        editingID = card.id
                        DispatchQueue.main.async { editFocused = true }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .tint(.secondary)
                .padding(.horizontal, 6)
                .help("More ways to change this answer")
                .accessibilityLabel("More ways to change this answer")
            }
        }
        .padding(.leading, 0)
    }

    private func saveEdit() {
        let text = editText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, live else { return }
        editingID = nil
        edit(text)
    }
}

private struct ActionChip: View {
    let title: String
    let symbol: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(hovering ? .primary : .secondary)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color.primary.opacity(hovering ? 0.07 : 0), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Transcript

private struct TranscriptPanel: View {
    @ObservedObject var session: Session
    @State private var speaker = TranscriptSpeaker.interviewer

    var body: some View {
        let microphone = speaker == .candidate && session.microphoneEnabled
        let lines = microphone ? session.candidateTurns : session.transcriptTurns
        let partial = microphone ? "" : session.partial
        let answerable = !microphone && session.phase == .listening && !session.isSample
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Transcript").font(.system(size: 13, weight: .semibold))
                Spacer()
                if session.microphoneEnabled {
                    Picker("Speaker", selection: $speaker) {
                        ForEach(TranscriptSpeaker.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.small).fixedSize()
                }
            }
            if microphone && !session.microphoneIssue.isEmpty {
                Text(session.microphoneIssue).font(.caption).foregroundStyle(.orange)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(lines.suffix(80)) { turn in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(turn.text).frame(maxWidth: .infinity, alignment: .leading)
                                if answerable {
                                    Button("Answer") { session.answerTranscript(turn.id) }
                                        .buttonStyle(.borderless)
                                        .font(.system(size: 11, weight: .semibold))
                                }
                            }
                        }
                        if !partial.isEmpty { Text(partial).foregroundStyle(.tertiary) }
                        if lines.isEmpty && partial.isEmpty {
                            Text("Nothing transcribed yet.").foregroundStyle(.tertiary)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .font(.system(size: 12.5))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 280)
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: lines.last?.id) { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: speaker) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .padding(14)
        .frame(width: 340)
    }
}

private enum TranscriptSpeaker: String, CaseIterable, Identifiable {
    case interviewer = "Interviewer"
    case candidate = "You"

    var id: Self { self }
}

// MARK: - Scroll tracking

private struct FocusFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

/// Notes when the reader scrolls the panel, so growing answers never count as the reader leaving the latest one.
@MainActor private final class ScrollIntent: ObservableObject {
    private var lastScroll = Date.distantPast
    private var monitor: Any?

    var isRecent: Bool { Date().timeIntervalSince(lastScroll) < 0.8 }

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            MainActor.assumeIsolated {
                if event.window is MenuBarPanel { self?.lastScroll = Date() }
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
