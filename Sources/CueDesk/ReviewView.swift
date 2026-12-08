import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ReviewPane: View {
    @ObservedObject var workspace: InterviewWorkspace
    @ObservedObject var session: Session
    let openPractice: () -> Void

    var body: some View {
        if let review = Binding($workspace.review), !review.wrappedValue.items.isEmpty {
            ReviewDetail(review: review, workspace: workspace).id(review.wrappedValue.id)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "list.bullet.clipboard")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(Color.workspaceAccent)
                        .frame(width: 42, height: 42)
                        .background(Color.workspaceAccent.opacity(0.12), in: .rect(cornerRadius: 11))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("No questions to review yet")
                            .font(.system(size: 16, weight: .semibold))
                        Text("Questions appear here after a live session or mock interview.")
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 1)
                }
                Group {
                    if session.phase == .idle {
                        Button("Open mock interview", systemImage: "arrow.right", action: openPractice)
                    } else {
                        Button("Return to live session", systemImage: "waveform") { session.showPanel() }
                    }
                }
                .buttonStyle(PanelActionButtonStyle())
                .padding(.leading, 54)
            }
            .padding(.horizontal, 20)
            .padding(.top, 23)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

@MainActor
private final class ReviewCoach: ObservableObject {
    @Published var feedback = ""
    @Published var issue = ""
    @Published var loading = false
    private let channel = AnswerChannel()

    init() {
        channel.text = { [weak self] text, final in
            self?.feedback = text
            self?.loading = !final
        }
        channel.failed = { [weak self] message in
            self?.issue = message
            self?.loading = false
        }
    }

    func assess(_ prompt: String) {
        clear()
        loading = true
        channel.ask(prompt)
    }

    func clear() {
        channel.close()
        feedback = ""
        issue = ""
        loading = false
    }
}

private struct ReviewDetail: View {
    @Binding var review: InterviewReview
    @ObservedObject var workspace: InterviewWorkspace
    @StateObject private var coach = ReviewCoach()
    @State private var selected: Set<UUID> = []
    @State private var expandedQuestion: UUID?
    @State private var includeCandidateSpeech = false
    @State private var exportIssue = ""
    @State private var historyTitle: String
    @State private var savedReview: SavedInterviewReview?
    @State private var historyIssue = ""

    init(review: Binding<InterviewReview>, workspace: InterviewWorkspace) {
        _review = review
        self.workspace = workspace
        let saved = workspace.history.first { $0.id == review.wrappedValue.id }
        _savedReview = State(initialValue: saved)
        _historyTitle = State(initialValue: saved?.title ?? review.wrappedValue.sessionTitle)
        _expandedQuestion = State(initialValue: review.wrappedValue.items.first?.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    historyControls
                    VStack(alignment: .leading, spacing: 8) {
                        questionListHeader
                        ForEach($review.items) { $item in
                            questionCard($item)
                        }
                    }
                    coaching
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            footer
        }
        .onChange(of: selected) { _, _ in coach.clear() }
        .onChange(of: review.selectedItems(selected).map(\.notes)) { _, _ in coach.clear() }
        .onChange(of: includeCandidateSpeech) { _, _ in coach.clear() }
        .onDisappear { coach.clear() }
    }

    private var historyControls: some View {
        let cleanTitle = historyTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let unchanged = savedReview?.review == review && savedReview?.title == cleanTitle
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                TextField("History title", text: $historyTitle, prompt: Text("History title"))
                    .textFieldStyle(.roundedBorder)
                Button(savedReview == nil ? "Save to History" : "Save changes") {
                    doSaveToHistory(cleanTitle)
                }
                .disabled(cleanTitle.isEmpty || unchanged)
            }
            if !historyIssue.isEmpty {
                Notice(text: historyIssue)
            } else if unchanged {
                Label("Saved on this Mac", systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(.secondary)
            } else if savedReview == nil && review.items.contains(where: { !$0.candidateSpeech.isEmpty }) {
                Text("Saves this review and its speech excerpts on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func doSaveToHistory(_ title: String) {
        if let saved = workspace.saveReviewToHistory(review, title: title, expectedRevision: savedReview?.revision) {
            savedReview = saved
            historyIssue = ""
        } else {
            historyIssue = workspace.issue.isEmpty ? "CueDesk couldn’t save this review." : workspace.issue
        }
    }

    private var questionListHeader: some View {
        let count = review.items.count
        return HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(review.sessionTitle)
                    .font(.caption.weight(.medium)).foregroundStyle(Color.workspaceAccent)
                Text(count == 1 ? "1 question" : "\(count) questions")
                    .font(.system(size: 21, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 4)
            Button(selected.count == count ? "Clear selection" : "Select all") {
                if selected.count == count { selected.removeAll() }
                else { selected = Set(review.items.map(\.id)) }
            }
            .buttonStyle(.borderless)
            .font(.callout.weight(.medium))
            .foregroundStyle(Color.workspaceAccent)
        }
        .padding(.bottom, 5)
    }

    private func questionCard(_ item: Binding<ReviewItem>) -> some View {
        let value = item.wrappedValue
        let isExpanded = expandedQuestion == value.id
        let shape = RoundedRectangle(cornerRadius: 11)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Toggle("Select \(value.question)", isOn: selection(for: value.id))
                    .labelsHidden().toggleStyle(.checkbox)
                    .padding(.top, 1)
                Button {
                    expandedQuestion = isExpanded ? nil : value.id
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(value.question)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            }
            .padding(12)

            if isExpanded {
                rule
                questionDetails(item)
                    .padding(12)
            }
        }
        .background(Color.workspaceCard, in: shape)
        .overlay(shape.strokeBorder(selected.contains(value.id) ? Color.workspaceAccent.opacity(0.65) : .workspaceDivider))
    }

    private func questionDetails(_ item: Binding<ReviewItem>) -> some View {
        let value = item.wrappedValue
        return VStack(alignment: .leading, spacing: 12) {
            if !value.candidateAnswer.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your answer").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Text(value.candidateAnswer).font(.callout).textSelection(.enabled)
                }
            }
            if !value.suggestion.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(review.isPractice ? "Coach feedback" : "CueDesk suggestion")
                        .font(.caption.weight(.semibold)).foregroundStyle(Color.workspaceAccent)
                    AnswerBody(text: value.suggestion)
                }
            }
            VStack(alignment: .leading, spacing: 5) {
                Text("Your notes").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                TextField("Your notes", text: item.notes, prompt: Text("Add a note…"), axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .font(.callout)
                    .padding(8)
                    .background(Color.workspaceSurface, in: .rect(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.workspaceDivider))
            }
        }
    }

    private var coaching: some View {
        let spokenItems = review.selectedItems(selected).filter { !$0.candidateSpeech.isEmpty }
        let tooManySelected = selected.count > InterviewReview.coachingLimit
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Practice priorities")
                    .font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(coach.loading ? "Reviewing…" : "Get feedback", systemImage: "sparkle") {
                    if let prompt = review.coachingPrompt(selection: selected, includeCandidateSpeech: includeCandidateSpeech) {
                        coach.assess(prompt)
                    }
                }
                .disabled(selected.isEmpty || tooManySelected || coach.loading)
            }
            if !spokenItems.isEmpty {
                Toggle("Include speech for selected questions", isOn: $includeCandidateSpeech)
                    .toggleStyle(.switch).controlSize(.small)
                DisclosureGroup("Speech excerpts for these questions") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(spokenItems) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.question).font(.caption.weight(.semibold))
                                Text(item.coachingSpeechExcerpt).textSelection(.enabled)
                            }
                        }
                    }
                    .font(.callout).padding(.top, 5)
                }
            }
            if tooManySelected {
                Text("Select up to \(InterviewReview.coachingLimit) questions for feedback. You can export the full selection.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Feedback sends the selected questions, answers, and notes to your answer provider.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !coach.feedback.isEmpty { AnswerBody(text: coach.feedback) }
            if !coach.issue.isEmpty { Notice(text: coach.issue) }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 0) {
            rule
            if !exportIssue.isEmpty { Notice(text: exportIssue).padding(.horizontal, 16).padding(.top, 8) }
            HStack(spacing: 12) {
                Text(selected.isEmpty ? "Select questions to export" : "\(selected.count) selected")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Export selected…", systemImage: "square.and.arrow.up", action: export)
                    .buttonStyle(PanelActionButtonStyle())
                    .disabled(selected.isEmpty)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .background(Color.workspaceSurface)
    }

    private var rule: some View {
        Rectangle().fill(Color.workspaceDivider).frame(height: 1).accessibilityHidden(true)
    }

    private func selection(for id: UUID) -> Binding<Bool> {
        Binding(get: { selected.contains(id) }, set: { value in
            if value { selected.insert(id) } else { selected.remove(id) }
        })
    }

    private func export() {
        let host = NSApp.windows.first { $0 is MenuBarPanel }
        let level = host?.level
        host?.level = .floating
        defer { if let level { host?.level = level } }
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "cue-desk-interview-review.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try review.exportText(selection: selected).write(to: url, atomically: true, encoding: .utf8)
            exportIssue = ""
        } catch {
            exportIssue = "Couldn’t save the selected questions. \(error.localizedDescription)"
        }
    }
}

