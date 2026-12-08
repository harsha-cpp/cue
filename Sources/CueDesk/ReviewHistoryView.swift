import SwiftUI

struct ReviewHistoryView: View {
    @ObservedObject var workspace: InterviewWorkspace
    let openReview: () -> Void
    @State private var query = ""
    @State private var selected: [UUID] = []
    @State private var comparing = false
    @State private var action: HistoryAction?
    @State private var confirmsAction = false

    var body: some View {
        let history = workspace.history
        let comparison = selected.compactMap { id in history.first { $0.id == id } }
        VStack(alignment: .leading, spacing: 0) {
            if comparing && comparison.count == 2 {
                ReviewHistoryComparison(entries: comparison, back: { comparing = false }, open: open)
            } else if history.isEmpty {
                Text("Save a completed live or mock interview to start your local history.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
                Spacer()
            } else {
                historyList
            }
            if !workspace.issue.isEmpty {
                Notice(text: workspace.issue).padding(.horizontal, 16).padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { workspace.refreshHistory() }
        .onChange(of: history.map(\.id)) { _, available in
            selected.removeAll { !available.contains($0) }
            if selected.count < 2 { comparing = false }
        }
        .confirmationDialog(action?.title ?? "", isPresented: $confirmsAction) {
            switch action {
            case .delete(let entry):
                Button("Delete \(entry.title)", role: .destructive) {
                    if workspace.deleteSavedReview(entry) {
                        selected.removeAll { $0 == entry.id }
                    }
                }
            case .open(let id):
                Button("Open saved review", role: .destructive) {
                    if workspace.openSavedReview(id) { openReview() }
                }
            case nil:
                EmptyView()
            }
        } message: {
            switch action {
            case .delete(let entry):
                if entry.id == workspace.review?.id {
                    Text("This permanently removes the local history entry and closes the current review.")
                } else {
                    Text("This permanently removes the local history entry.")
                }
            case .open:
                Text("Save the current review to keep its changes before opening another version.")
            case nil:
                EmptyView()
            }
        }
    }

    private var historyList: some View {
        let matches = workspace.searchHistory(query)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search history", text: $query, prompt: Text("Search titles, questions, or notes"))
                    .textFieldStyle(.plain)
                if !query.isEmpty {
                    ToolButton(symbol: "xmark.circle.fill", help: "Clear search") { query = "" }
                }
            }
            .padding(8)
            .background(Color.workspaceCard, in: .rect(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.workspaceDivider))
            .padding(.horizontal, 16)
            .padding(.top, 14)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if matches.isEmpty {
                        Text("No matching reviews").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(matches) { entry in
                        historyRow(entry)
                    }
                }
                .padding(16)
            }

            Rectangle().fill(Color.workspaceDivider).frame(height: 1).accessibilityHidden(true)
            HStack {
                Text(selected.isEmpty ? "Select two reviews to compare" : "\(selected.count) of 2 selected")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Compare", systemImage: "rectangle.split.2x1") {
                    workspace.refreshHistory()
                    if workspace.issue.isEmpty { comparing = true }
                }
                .buttonStyle(PanelActionButtonStyle())
                .disabled(selected.count != 2)
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
    }

    private func historyRow(_ entry: SavedInterviewReview) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Toggle("Select \(entry.title) for comparison", isOn: selection(for: entry.id))
                .labelsHidden().toggleStyle(.checkbox)
                .disabled(!selected.contains(entry.id) && selected.count == 2)
            Button { open(entry.id) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title).font(.callout.weight(.semibold)).lineLimit(2)
                    HStack(spacing: 5) {
                        Text(entry.review.sessionTitle)
                        Text("·").accessibilityHidden(true)
                        Text(entry.review.completedAt, style: .date)
                        Text(entry.review.completedAt, style: .time)
                        Text("·").accessibilityHidden(true)
                        Text(entry.review.items.count == 1 ? "1 question" : "\(entry.review.items.count) questions")
                    }
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ToolButton(symbol: "trash", help: "Delete \(entry.title)") {
                action = .delete(entry)
                confirmsAction = true
            }
        }
        .padding(10)
        .background(Color.workspaceCard, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8)
            .strokeBorder(selected.contains(entry.id) ? Color.workspaceAccent : Color.workspaceDivider))
    }

    private func open(_ id: UUID) {
        if let current = workspace.review, !current.items.isEmpty,
           workspace.history.first(where: { $0.id == current.id })?.review != current {
            action = .open(id)
            confirmsAction = true
            return
        }
        if workspace.openSavedReview(id) { openReview() }
    }

    private func selection(for id: UUID) -> Binding<Bool> {
        Binding(
            get: { selected.contains(id) },
            set: { checked in
                if checked, selected.count < 2, !selected.contains(id) {
                    selected.append(id)
                } else if !checked {
                    selected.removeAll { $0 == id }
                }
            }
        )
    }
}

private enum HistoryAction {
    case delete(SavedInterviewReview)
    case open(UUID)

    var title: String {
        switch self {
        case .delete: "Delete saved review?"
        case .open: "Replace the current review?"
        }
    }
}

private struct ReviewHistoryComparison: View {
    let entries: [SavedInterviewReview]
    let back: () -> Void
    let open: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("Back to history", systemImage: "chevron.left", action: back)
                .buttonStyle(.borderless)
                .padding(.horizontal, 16).padding(.top, 12)
            ScrollView {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(entries) { entry in
                        comparisonColumn(entry)
                    }
                }
                .padding(12)
            }
        }
    }

    private func comparisonColumn(_ entry: SavedInterviewReview) -> some View {
        let answers = entry.review.items.filter { !$0.candidateAnswer.isEmpty || !$0.candidateSpeech.isEmpty }.count
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 0) {
                    Text(entry.review.completedAt, style: .date)
                    Text(entry.review.completedAt, style: .time)
                }
                .font(.caption).foregroundStyle(.secondary)
                Text("\(answers) of \(entry.review.items.count) answered").font(.caption).foregroundStyle(.secondary)
                Button("Open review") { open(entry.id) }.buttonStyle(.borderless)
            }
            ForEach(entry.review.items) { item in
                Divider()
                if item.candidateAnswer.isEmpty && item.candidateSpeech.isEmpty &&
                    item.suggestion.isEmpty && item.notes.isEmpty {
                    question(item.question)
                } else {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            if !item.candidateAnswer.isEmpty { detail("Your answer", item.candidateAnswer) }
                            if !item.candidateSpeech.isEmpty { detail("Your speech", item.candidateSpeech.joined(separator: "\n")) }
                            if !item.suggestion.isEmpty {
                                detail(entry.review.isPractice ? "Coach feedback" : "CueDesk suggestion", item.suggestion)
                            }
                            if !item.notes.isEmpty { detail("Your notes", item.notes) }
                        }
                        .padding(.top, 6)
                    } label: {
                        question(item.question)
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.workspaceCard, in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.workspaceDivider))
    }

    private func question(_ text: String) -> some View {
        Text(text).font(.caption.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
    }

    private func detail(_ heading: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(heading).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.caption).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
