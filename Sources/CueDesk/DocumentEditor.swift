import SwiftUI
import UniformTypeIdentifiers

enum DocumentSlot: String, CaseIterable, Identifiable {
    case resume = "Resume", job = "Job description"
    var id: Self { self }
}

struct DocumentEditor: View {
    let slot: DocumentSlot
    let save: (Attachment) -> Void
    let close: () -> Void
    @State private var value: Attachment
    @State private var problem = ""
    @State private var loading = false
    @State private var dropping = false

    init(slot: DocumentSlot, original: Attachment, save: @escaping (Attachment) -> Void, close: @escaping () -> Void) {
        self.slot = slot; self.save = save; self.close = close; _value = State(initialValue: original)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(action: close) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).frame(width: 22, height: 22)
                }
                .buttonStyle(.borderless).foregroundStyle(.secondary).help("Back")
                Text(slot.rawValue).font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Choose File…", action: chooseFile).controlSize(.small)
            }
            .padding(.horizontal, 12).frame(height: 44)
            Divider()

            Text("Paste the text, choose a file, or drop a PDF, DOCX or text file below.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 10)

            ZStack(alignment: .topLeading) {
                TextEditor(text: $value.text)
                    .font(.system(size: 13))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                if value.text.isEmpty {
                    Text("Paste text here, or drop a file.")
                        .foregroundStyle(.tertiary).padding(.horizontal, 13).padding(.vertical, 8)
                        .allowsHitTesting(false)
                }
                if loading {
                    ProgressView("Reading file…").frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(Color(nsColor: .textBackgroundColor), in: shape)
            .overlay(shape.strokeBorder(dropping ? Color.brand : Color.primary.opacity(0.12), lineWidth: dropping ? 2 : 1))
            .padding(.horizontal, 16)
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                load(url)
                return true
            } isTargeted: { dropping = $0 }

            HStack(spacing: 6) {
                if !problem.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(problem)
                } else if !value.name.isEmpty && !value.text.isEmpty {
                    Image(systemName: "doc.text")
                    Text(value.name).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                if !value.text.isEmpty { Text("\(value.text.count.formatted()) characters").monospacedDigit() }
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.horizontal, 16).frame(height: 32)

            Divider()
            HStack(spacing: 8) {
                Button("Clear") { value = Attachment(); problem = "" }.disabled(value.text.isEmpty)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") {
                    if value.name.isEmpty { value.name = "Pasted text" }
                    save(value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Attachment() : value)
                    close()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(.horizontal, 18).padding(.vertical, 14)
        }
        .disabled(loading)
    }

    private func chooseFile() {
        let host = NSApp.windows.first { $0 is MenuBarPanel }
        let level = host?.level
        host?.level = .floating
        defer { if let level { host?.level = level } }
        NSApp.activate(ignoringOtherApps: true)
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.pdf, .plainText] + ["docx", "md"].compactMap { UTType(filenameExtension: $0) }
        guard picker.runModal() == .OK, let url = picker.url else { return }
        load(url)
    }

    private func load(_ url: URL) {
        loading = true; problem = ""
        Task {
            do { value = try await Task.detached(priority: .userInitiated) { try Attachment.read(url) }.value }
            catch { problem = error.localizedDescription }
            loading = false
        }
    }
}
