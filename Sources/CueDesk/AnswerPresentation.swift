import Foundation

enum AnswerDepth: String, CaseIterable, Identifiable {
    case opening = "Opening"
    case points = "Points"
    case detailed = "Details"

    var id: Self { self }
}

enum AnswerNoteKind: String, CaseIterable {
    case assumption
    case clarification
    case evidence
}

struct AnswerNote: Equatable {
    let kind: AnswerNoteKind
    let text: String

    fileprivate init?(value: String) {
        let display = value.replacingOccurrences(of: "**", with: "")
        guard let colon = display.firstIndex(of: ":"),
              let kind = AnswerNoteKind(rawValue: display[..<colon].trimmingCharacters(in: .whitespaces).lowercased()) else {
            return nil
        }
        let text = display[display.index(after: colon)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        self.kind = kind
        self.text = text
    }

    func source(in sources: [CandidateEvidenceSource]) -> String? {
        guard kind == .evidence else { return nil }
        var excerpt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Accept a quoted excerpt before the optional explanation of which claim it supports.
        for (open, close) in [("“", "”"), ("\"", "\""), ("[", "]")] where excerpt.hasPrefix(open) {
            let rest = excerpt.dropFirst()
            if let end = rest.firstIndex(where: { String($0) == close }) { excerpt = String(rest[..<end]); break }
        }
        let normalized = Self.normalize(excerpt)
        guard normalized.count >= 12, normalized.split(separator: " ").count >= 3 else { return nil }
        let bounded = " " + normalized + " "
        return sources.first { (" " + Self.normalize($0.text) + " ").contains(bounded) }?.name
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    }
}

struct CandidateEvidenceSource: Equatable {
    let name: String
    let text: String
}

struct AnswerPresentation {
    let content: [AnswerBlock]
    let notes: [AnswerNote]

    init(_ answer: String) {
        var content = [AnswerBlock]()
        var notes = [AnswerNote]()
        for block in AnswerLayout.blocks(in: answer) {
            let text: String
            switch block {
            case .opening(let value), .paragraph(let value), .point(_, let value):
                text = value
            case .heading, .code:
                content.append(block)
                continue
            }
            if let note = AnswerNote(value: text) {
                notes.append(note)
            } else {
                content.append(block)
            }
        }
        if let first = content.first, case .paragraph(let text) = first {
            content[0] = .opening(text)
        }
        self.content = content
        self.notes = notes
    }

    func blocks(at depth: AnswerDepth) -> [AnswerBlock] {
        switch depth {
        case .detailed:
            return content
        case .opening:
            if let opening = content.first(where: {
                if case .opening = $0 { return true }
                if case .paragraph = $0 { return true }
                if case .point = $0 { return true }
                return false
            }) {
                let phrase: String
                switch opening {
                case .opening(let value), .paragraph(let value), .point(_, let value): phrase = value
                default: return [opening]
                }
                return [.opening(Self.firstSentence(phrase))]
            }
            return Array(content.prefix(1))
        case .points:
            let points = content.filter {
                if case .opening = $0 { return true }
                if case .point = $0 { return true }
                return false
            }
            return points.isEmpty ? Array(content.prefix(1)) : points
        }
    }

    private static func firstSentence(_ value: String) -> String {
        // Tokenizer accounts for abbreviations and decimals common in technical answers.
        let text = value as NSString
        var first = text as String
        text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .bySentences) { sentence, _, _, stop in
            if let sentence, !sentence.isEmpty {
                first = sentence
                stop.pointee = true
            }
        }
        return first.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
