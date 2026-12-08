import Foundation

enum AnswerBlock: Equatable {
    case opening(String)
    case paragraph(String)
    case heading(String)
    case point(marker: String, text: String)
    case code(language: String, text: String)
}

enum AnswerLayout {
    static func blocks(in answer: String) -> [AnswerBlock] {
        let lines = answer.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var blocks: [AnswerBlock] = []
        var paragraph = [String]()
        var code: [String]?
        var language = ""

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            let text = paragraph.joined(separator: " ")
            blocks.append(blocks.isEmpty ? .opening(text) : .paragraph(text))
            paragraph.removeAll(keepingCapacity: true)
        }

        func flushCode() {
            if let code {
                let content = code.joined(separator: "\n").trimmingTrailingNewlines()
                if !content.isEmpty { blocks.append(.code(language: language, text: content)) }
            }
            code = nil
            language = ""
        }

        for (index, raw) in lines.enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if let fence = line.range(of: "\u{60}\u{60}\u{60}", options: .anchored) {
                if code != nil {
                    flushCode()
                } else {
                    flushParagraph()
                    language = String(line[fence.upperBound...]).trimmingCharacters(in: .whitespaces)
                    code = []
                }
            } else if code != nil {
                // A partial closing fence can arrive alone in a streamed chunk.
                if !(line == "\u{60}" || line == "\u{60}\u{60}") || index != lines.count - 1 { code?.append(raw) }
            } else if line.isEmpty {
                flushParagraph()
            } else if let heading = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) {
                flushParagraph()
                let name = String(line[heading.upperBound...])
                if !name.isEmpty { blocks.append(.heading(name)) }
            } else if let point = listPoint(line) {
                flushParagraph()
                blocks.append(point)
            } else if !["-", "*", "+", "•", "\u{60}", "\u{60}\u{60}"].contains(line),
                      line.range(of: #"^(?:#{1,6}|\d+[.)])$"#, options: .regularExpression) == nil {
                paragraph.append(line)
            }
        }
        flushParagraph()
        flushCode()
        return blocks
    }

    private static func listPoint(_ line: String) -> AnswerBlock? {
        guard let match = line.range(of: #"^(?:[-*+•]|\d+[.)])\s+"#, options: .regularExpression) else { return nil }
        let prefix = line[match].trimmingCharacters(in: .whitespaces)
        let marker = prefix.first?.isNumber == true ? prefix : "•"
        let text = String(line[match.upperBound...])
        return text.isEmpty ? nil : .point(marker: marker, text: text)
    }
}

private extension String {
    func trimmingTrailingNewlines() -> String {
        String(reversed().drop(while: \.isNewline).reversed())
    }
}
