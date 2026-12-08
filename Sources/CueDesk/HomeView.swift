import SwiftUI
import AppKit
import Combine

extension Round {
    var summary: String {
        switch self {
        case .technical: return "Concepts, coding and system design, with code, edge cases and complexity."
        case .hr: return "Behavioral answers in your own voice, grounded in your resume."
        }
    }
}

/// The menu bar panel's first screen. Starting a live interview is the one primary action;
/// preparation and the other tools sit below it.
struct HomeView: View {
    @ObservedObject var session: Session
    let editDocument: (DocumentSlot) -> Void
    var openWorkspace: (WorkspacePage) -> Void = { _ in }
    var openProvider: () -> Void = {}
    var activeProfileName: String?
    var registeredShortcuts: Set<CueDeskShortcut> = []
    @State private var showsOptions = false
    // Keeps the detected call app current while the panel is open.
    private let detection = Timer.publish(every: 2.5, on: .main, in: .common).autoconnect()

    private var idle: Bool { session.phase == .idle }
    private var editable: Bool { idle || session.phase == .paused }
    private var testing: Bool { session.preflightActive }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Color.workspaceDivider).frame(height: 1).accessibilityHidden(true)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if idle { startSection } else { activeSection }
                    keyboardShortcuts
                    sessionSection
                    prepareSection
                    toolsSection
                    Text("Call audio goes to ElevenLabs for transcription. Questions and the context you add go to your selected answer provider.")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
            }
        }
        .onAppear { if idle { session.refresh() } }
        .onReceive(detection) { _ in
            guard idle, !testing, NSApp.windows.contains(where: { $0 is MenuBarPanel && $0.isVisible }) else { return }
            session.refresh()
        }
    }

    private var keyboardShortcuts: some View {
        DisclosureGroup("Keyboard shortcuts") {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(CueDeskShortcut.allCases.filter { registeredShortcuts.contains($0) }, id: \.self) { shortcut in
                    HStack {
                        Text(shortcut.title)
                        Spacer()
                        Text(shortcut.display).font(.caption.monospaced())
                    }
                }
                Text("While the answer panel is open, ⌘N focuses the question field.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.top, 6)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            BrandMark(size: 26)
            VStack(alignment: .leading, spacing: 0) {
                Text("CueDesk").font(.system(size: 14.5, weight: .semibold))
                Text("Live interview assistant").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Provider connections…", action: openProvider)
                    .disabled(!idle || testing)
                Button("Try a sample session") { session.sample() }
                    .disabled(!idle || testing)
                Divider()
                Button("About CueDesk") {
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.orderFrontStandardAboutPanel(nil)
                }
                Button("Quit CueDesk") { NSApp.terminate(nil) }.keyboardShortcut("q")
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .tint(.secondary)
            .help("Settings")
            .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 16)
        .frame(height: 54)
    }

    // MARK: Start

    private var startSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button { session.start() } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle().fill(.white.opacity(0.16))
                        Image(systemName: "waveform").font(.system(size: 16, weight: .bold))
                    }
                    .frame(width: 38, height: 38)
                    .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Start live interview").font(.system(size: 15, weight: .semibold))
                        Text(startDetail).font(.system(size: 12)).opacity(0.85).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "return").font(.system(size: 12, weight: .semibold)).opacity(0.6)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 14).padding(.vertical, 12)
            }
            .buttonStyle(StartButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(testing)
            .accessibilityHint(startDetail)

            sourceHint
            if !session.issue.isEmpty { Notice(text: session.issue) }
        }
    }

    private var startDetail: String {
        let language = session.transcriptionLanguage.title
        if session.isAutomaticSource {
            guard let source = session.detectedSource else { return "Finds your call automatically · \(language)" }
            return "Listens to \(source.name) · \(language)"
        }
        return "Listens to \(session.captureScope ?? "the selected app") · \(language)"
    }

    @ViewBuilder private var sourceHint: some View {
        if session.isAutomaticSource && session.detectedSource == nil {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "info.circle").foregroundStyle(.secondary).accessibilityHidden(true)
                Text("Join your call first. CueDesk finds Zoom, Meet, Teams and other call apps on its own.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 11.5))
            Button("Use all system audio instead") {
                session.sourceID = AudioSource.system.id
                session.issue = ""
            }
            .buttonStyle(.link).font(.system(size: 11.5))
            .padding(.leading, 18)
        } else if !session.isAutomaticSource && session.captureScope == nil {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
                Text("The selected app isn’t running.").foregroundStyle(.secondary)
                Button("Detect automatically") {
                    session.sourceID = AudioSource.automaticID
                    session.issue = ""
                }
                .buttonStyle(.link)
            }
            .font(.system(size: 11.5))
        }
    }

    private var activeSection: some View {
        Card {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    StatusIndicator(phase: session.phase)
                    Text(session.isWritten ? "Written prompts" : (session.isSample ? "Sample session" : session.captureScope ?? "Live interview"))
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
                Spacer()
                Button("End") { session.stop() }
                    .controlSize(.large)
                Button("Show answers") { session.showPanel() }
                    .buttonStyle(PanelActionButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
            if !session.issue.isEmpty { Notice(text: session.issue).padding(.top, 10) }
        }
    }

    // MARK: Session

    private var sessionSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel("Session")
            Card(padding: 0) {
                row("Audio") {
                    sourcePicker
                    Button(testing ? "Stop" : "Test") {
                        if testing { session.endPreflight() } else { session.beginPreflight() }
                    }
                    .controlSize(.small)
                    .disabled(!idle && !testing)
                    .help("Play speech in your call app to check transcription")
                }
                preflightResult
                divider
                row("Language") {
                    Picker("Interview language", selection: $session.transcriptionLanguage) {
                        ForEach(TranscriptionLanguage.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    .disabled(!editable || testing)
                    Spacer(minLength: 0)
                }
                divider
                row("Round") {
                    Picker("Round", selection: $session.round) {
                        ForEach(Round.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .help(session.round.summary)
                }
                divider
                row("Answers") {
                    Picker("Answers", selection: $session.generationMode) {
                        Text("Automatic").tag(GenerationMode.automatic)
                        Text("On demand").tag(GenerationMode.manual)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .help(session.generationMode == .automatic
                          ? "Answers start after about three seconds of silence."
                          : "Answer a question when you choose, with ⌃⌥⌘Return.")
                }
                divider
                DisclosureGroup(isExpanded: $showsOptions) {
                    VStack(alignment: .leading, spacing: 8) {
                        Toggle("Include my microphone", isOn: $session.microphoneEnabled)
                            .disabled(session.isSample)
                        Text("Your voice goes to ElevenLabs on its own stream and helps follow-up answers.")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        TextField("Vocabulary hints", text: $session.context.vocabulary,
                                  prompt: Text("Names and terms, e.g. Kubernetes, Acme, p99"), axis: .vertical)
                            .lineLimit(1...3)
                            .textFieldStyle(.roundedBorder)
                            .disabled(!idle || testing)
                        if !session.context.vocabulary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Vocabulary hints add 20% to ElevenLabs transcription charges.")
                                .font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 8)
                } label: {
                    Text("Microphone and vocabulary").font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
        }
    }

    private var sourcePicker: some View {
        Picker("Audio source", selection: $session.sourceID) {
            Text(session.detectedSource.map { "Automatic · \($0.name)" } ?? "Automatic").tag(AudioSource.automaticID)
            Text(AudioSource.system.name).tag(AudioSource.system.id)
            let apps = session.sources.filter { $0.id != AudioSource.system.id }
            if !apps.isEmpty { Divider() }
            ForEach(apps) { Text($0.name).tag($0.id) }
            if !session.isAutomaticSource && !session.sources.contains(where: { $0.id == session.sourceID }) {
                Text("Unavailable app").tag(session.sourceID)
            }
        }
        .labelsHidden()
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(!editable || testing)
        .onChange(of: session.sourceID) { session.issue = "" }
    }

    @ViewBuilder private var preflightResult: some View {
        if testing || !session.preflightText.isEmpty || !session.preflightIssue.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if testing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.mini)
                        Text("Listening for speech in \(session.captureScope ?? "your call")…")
                        Spacer()
                        LevelMeter(level: session.preflightAudioLevel)
                    }
                    .foregroundStyle(.secondary)
                }
                if !session.preflightText.isEmpty {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: testing ? "ellipsis" : "checkmark.circle.fill")
                            .foregroundStyle(Color.workspaceAccent).accessibilityHidden(true)
                        Text("“\(session.preflightText)”").textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !session.preflightIssue.isEmpty { Notice(text: session.preflightIssue) }
            }
            .font(.system(size: 12))
            .padding(.horizontal, 12).padding(.bottom, 10)
        }
    }

    // MARK: Prepare

    private var prepareSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel("Prepare · optional")
            Card(padding: 0) {
                ForEach(DocumentSlot.allCases) { slot in
                    let file = slot == .resume ? session.resume : session.job
                    navigationRow(slot.rawValue, symbol: file.text.isEmpty ? "doc.badge.plus" : "doc.text.fill",
                                  detail: file.text.isEmpty ? "Add" : file.name, done: !file.text.isEmpty) {
                        editDocument(slot)
                    }
                    .disabled(!idle)
                    divider
                }
                navigationRow("Interview profile", symbol: "person.crop.rectangle",
                              detail: activeProfileName ?? "None") { openWorkspace(.profiles) }
                divider
                navigationRow("Story bank", symbol: "books.vertical",
                              detail: session.context.stories.isEmpty ? nil : "\(session.context.stories.count) selected") {
                    openWorkspace(.stories)
                }
                divider
                navigationRow("Technical scratchpad", symbol: "text.alignleft",
                              detail: session.context.scratchpad.isEmpty ? nil : "Added") { openWorkspace(.scratchpad) }
            }
        }
    }

    // MARK: Tools

    private var toolsSection: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionLabel("More tools")
            Grid(horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    ToolTile(title: "Mock interview", symbol: "person.wave.2") { openWorkspace(.practice) }
                        .disabled(!idle || testing)
                    ToolTile(title: "Written prompts", symbol: "text.viewfinder", action: session.startWritten)
                        .disabled(!idle || testing)
                }
                GridRow {
                    ToolTile(title: "Interview review", symbol: "checklist") { openWorkspace(.review) }
                    ToolTile(title: "History", symbol: "clock.arrow.circlepath") { openWorkspace(.history) }
                }
            }
        }
    }

    // MARK: Rows

    private var divider: some View {
        Rectangle().fill(Color.workspaceDivider.opacity(0.7)).frame(height: 1)
            .padding(.leading, 12)
            .accessibilityHidden(true)
    }

    private func row<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label).font(.system(size: 12.5)).foregroundStyle(.secondary)
                .frame(width: 70, alignment: .leading)
            content()
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 42)
    }

    private func navigationRow(_ title: String, symbol: String, detail: String?, done: Bool = false,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .foregroundStyle(done ? Color.workspaceAccent : .secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(title).font(.system(size: 13))
                Spacer(minLength: 8)
                if let detail {
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
