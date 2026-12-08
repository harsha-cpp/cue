import SwiftUI
import AppKit

/// Reading sizes for live answers. Large is the default so answers read at a glance during a call.
enum AnswerTextSize: String, CaseIterable, Identifiable {
    case regular = "Regular"
    case large = "Large"
    case extraLarge = "Extra Large"

    var id: Self { self }
    var opening: CGFloat { switch self { case .regular: 15 case .large: 17 case .extraLarge: 20 } }
    var body: CGFloat { switch self { case .regular: 13.5 case .large: 15 case .extraLarge: 17.5 } }
    var question: CGFloat { switch self { case .regular: 13 case .large: 14 case .extraLarge: 16 } }
    var code: CGFloat { switch self { case .regular: 12 case .large: 12.5 case .extraLarge: 14 } }
}

struct AnswerBody: View, Equatable {
    let text: String
    var depth = AnswerDepth.detailed
    var evidenceSources: [CandidateEvidenceSource] = []
    var size = AnswerTextSize.regular

    var body: some View {
        let answer = AnswerPresentation(text)
        let blocks = answer.blocks(at: depth)
        let guidance = answer.notes.filter { $0.kind != .evidence }
        let evidence = answer.notes.filter { $0.kind == .evidence }
        VStack(alignment: .leading, spacing: size.body * 0.7) {
            ForEach(guidance.indices, id: \.self) { index in
                let note = guidance[index]
                noteCard(title: note.kind == .assumption ? "Assumption" : "Clarify first",
                         text: note.text, icon: "exclamationmark.bubble",
                         tint: Color(nsColor: .systemOrange))
            }
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .opening(let text):
                    // The line to say first: largest and strongest on the card.
                    prose(text, spacing: size.opening * 0.22)
                        .font(.system(size: size.opening, weight: .semibold))
                        .foregroundStyle(.primary)
                case .paragraph(let text):
                    prose(text).font(.system(size: size.body))
                case .heading(let text):
                    prose(text).font(.system(size: size.body - 1, weight: .semibold)).accessibilityAddTraits(.isHeader)
                case .point(let marker, let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(marker)
                            .font(.system(size: size.body, weight: .bold)).foregroundStyle(Color.brand)
                            .frame(minWidth: 10, alignment: .leading).accessibilityHidden(true)
                        prose(text).font(.system(size: size.body))
                    }
                    .accessibilityElement(children: .combine)
                case .code(let language, let text):
                    CodeBlock(language: language, code: text, fontSize: size.code)
                }
            }
            ForEach(evidence.indices, id: \.self) { index in
                let note = evidence[index]
                if let source = note.source(in: evidenceSources) {
                    noteCard(title: source == "Résumé" ? "From your résumé" : "From \(source)",
                             text: note.text, icon: "checkmark.seal", tint: .brand)
                } else {
                    noteCard(title: "Check this detail", text: note.text,
                             icon: "questionmark.circle", tint: Color(nsColor: .systemOrange))
                }
            }
        }
        .textSelection(.enabled)
    }

    private func noteCard(title: String, text: String, icon: String, tint: Color) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon).font(.system(size: 13, weight: .medium))
                .foregroundStyle(tint)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.caption.weight(.semibold))
                prose(text).foregroundStyle(.secondary).font(.system(size: size.body - 1.5))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .combine)
    }

    private func prose(_ value: String, spacing: CGFloat? = nil) -> some View {
        let markdown = try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        return Text(markdown ?? AttributedString(value)).lineSpacing(spacing ?? size.body * 0.28)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct CodeBlock: View {
    let language: String
    let code: String
    var fontSize: CGFloat = 12
    @State private var copied = false
    @AppStorage("answerCodeWrap") private var wraps = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Text(CodeLanguage.displayName(for: language))
                Spacer()
                Button {
                    wraps.toggle()
                } label: {
                    Image(systemName: "arrow.turn.down.left")
                        .foregroundStyle(wraps ? Color.brand : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(wraps ? "Turn line wrapping off" : "Wrap long lines")
                .accessibilityLabel(wraps ? "Turn line wrapping off" : "Wrap long lines")
                Button {
                    copyToPasteboard(code)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(1.2)); copied = false }
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(copied ? "Code copied" : "Copy snippet")
            }
            .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            .padding(.horizontal, 10).frame(height: 30)
            Divider().opacity(0.6)
            if wraps {
                formattedCode.fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal) { formattedCode.fixedSize() }
            }
        }
        .background(Color.primary.opacity(0.04), in: shape)
        .overlay(shape.strokeBorder(Color.primary.opacity(0.08)))
    }

    private var formattedCode: some View {
        Text(CodeHighlighting.render(code, language: language))
            .font(.system(size: fontSize, design: .monospaced))
            .lineSpacing(2.5)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
    }
}

enum CodeLanguage {
    static func displayName(for name: String) -> String {
        switch name.lowercased() {
        case "": return "Code"
        case "sql", "postgres", "postgresql", "mysql", "sqlite": return "SQL"
        case "js", "javascript": return "JavaScript"
        case "ts", "typescript": return "TypeScript"
        case "cpp", "c++": return "C++"
        case "cs", "csharp", "c#": return "C#"
        case "json": return "JSON"
        case "yaml", "yml": return "YAML"
        default: return name.capitalized
        }
    }
}

enum CodeHighlighting {
    enum Kind: Int { case comment = 1, string, number, keyword }

    struct Token: Equatable {
        let text: String
        let kind: Kind?
    }

    private static let sql = makePattern(
        comments: #"/\*[\s\S]*?\*/|--[^\n]*"#,
        words: "select from where group having order by asc desc limit offset fetch insert update delete into values returning join inner left right full outer cross on as distinct count sum avg min max exists not null is and or in between case when then else end union all with recursive row_number over partition create table index view drop alter coalesce cast true false qualify filter interval"
    )
    private static let scripting = makePattern(
        comments: #"#[^\n]*"#,
        words: "and as assert await break case class continue def del do elif else except false finally for from global if import in is lambda match nonlocal none not or pass raise return true try while with yield end function then export local let"
    )
    private static let general = makePattern(
        comments: #"/\*[\s\S]*?\*/|//[^\n]*"#,
        words: "as async await bool break case catch char class const continue default defer do else enum export extends false final float for function go guard if implements import in int interface let match new nil null package private public protected return select self static string struct super switch this throw throws true try type typeof union undefined using val var void while with yield func fn"
    )

    static func tokens(_ code: String, language: String) -> [Token] {
        let pattern: NSRegularExpression?
        switch language.lowercased() {
        case "sql", "postgres", "postgresql", "mysql", "sqlite": pattern = sql
        case "python", "py", "ruby", "rb", "bash", "sh", "shell", "zsh", "yaml", "yml": pattern = scripting
        case "swift", "js", "javascript", "jsx", "ts", "typescript", "tsx", "go", "java", "kotlin",
             "c", "cpp", "c++", "cs", "csharp", "c#", "rust", "rs", "json": pattern = general
        default: pattern = nil
        }
        guard let pattern, code.utf16.count <= 45_000 else { return [Token(text: code, kind: nil)] }
        let text = code as NSString
        var cursor = 0
        var tokens = [Token]()
        for match in pattern.matches(in: code, range: NSRange(location: 0, length: text.length)) {
            if match.range.location > cursor {
                let plain = text.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                tokens.append(Token(text: plain, kind: nil))
            }
            let kind = (1..<match.numberOfRanges).first { match.range(at: $0).location != NSNotFound }.flatMap(Kind.init)
            tokens.append(Token(text: text.substring(with: match.range), kind: kind))
            cursor = NSMaxRange(match.range)
        }
        if cursor < text.length { tokens.append(Token(text: text.substring(from: cursor), kind: nil)) }
        return tokens
    }

    static func render(_ code: String, language: String) -> AttributedString {
        var result = AttributedString()
        for token in tokens(code, language: language) {
            var part = AttributedString(token.text)
            let color: Color?
            switch token.kind {
            case .comment: color = .secondary
            case .string: color = Color(nsColor: .systemGreen)
            case .number: color = Color(nsColor: .systemOrange)
            case .keyword: color = Color(nsColor: .systemBlue)
            case nil: color = nil
            }
            part[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = color
            result.append(part)
        }
        return result
    }

    private static func makePattern(comments: String, words: String) -> NSRegularExpression? {
        let keywords = words.split(separator: " ").joined(separator: "|")
        let strings = #""(?:\\.|[^"\\])*"|'(?:\\.|''|[^'\\])*'"#
        let numbers = #"\b(?:0x[0-9a-f]+|\d+(?:\.\d+)?)\b"#
        return try? NSRegularExpression(pattern: "(\(comments))|(\(strings))|(\(numbers))|(\\b(?:\(keywords))\\b)",
                                        options: .caseInsensitive)
    }
}
