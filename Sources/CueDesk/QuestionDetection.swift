import Foundation

enum InterviewSpeech {
    enum Kind: Equatable { case chatter, context, unfinished, request, other }

    private static let sentenceBreak = try! NSRegularExpression(pattern: #"(?<=[.!?।॥])\s+(?=[¿¡\p{L}\p{N}])"#)
    private static let filler = SpeechPattern(#"^(?:(?:well|so|yes|yeah|okay|ok|alright|all right|right|now|next|and|then|also|great|perfect|please|um|uh|erm|as a follow[- ]up)\b[\s,:\-]+)+"#)
    private static let chatter = SpeechPattern("^(?:before we (?:start|begin|get started)[, ]+)?(?:" + [
        #"(?:hi|hello|hey|good (?:morning|afternoon|evening))(?: there| everyone)?"#,
        #"(?:thanks|thank you)(?: so much| very much)?(?: for (?:joining(?: (?:us|me|today))?|your time|waiting|that|sharing that|explaining))?"#,
        #"(?:sounds|looks) (?:good|great)|great|perfect|good|sure|yes|yeah|got it|i see|makes sense|um|uh|erm|hmm|mhm|uh huh"#,
        #"how (?:are you(?: doing)?|is it going)(?: today)?|how was your (?:weekend|day|morning)"#,
        #"(?:shall|can|should) we (?:start|begin|move on|take a break|(?:give it|wait) (?:another|a) (?:minute|second|moment))(?: now)?|let(?:'s| us) (?:get started|move on)"#,
        #"(?:can|could|would|do) (?:you|everyone|we) (?:still )?(?:hear|see) (?:me|us|(?:my|our|the) (?:screen|slides|video|camera|screen share)|what i(?:'m| am) sharing)(?: (?:clearly|now|okay|ok|all right))?(?: on your end)?(?: now)?"#,
        #"(?:am i|are you|is everyone) (?:still )?on mute|(?:is|was) (?:my|your|the) (?:mic|microphone|camera|audio|video|screen share) (?:on|off|working|muted|visible)"#,
        #"(?:can|could|would|will|shall|should|may) (?:you|i|we) (?:please )?(?:share|stop sharing|unmute|mute|turn on|turn off|switch on|switch off|check|enable|disable) (?:(?:your|my|the) (?:screen|camera|audio|mic|microphone|video)|(?:yourself|myself))(?: (?:quickly|first|now))?"#,
        #"(?:can|could) you (?:please )?(?:repeat (?:that|the question)|say that again)"#,
        #"(?:(?:can|could|would) you )?(?:please )?(?:zoom (?:in|out)|speak (?:up|louder)|scroll (?:up|down))(?: a (?:little|bit))?"#,
        #"(?:would you like|do you want|want) me to (?:paste|put|send) (?:it|that|this|the question|the link) (?:in|into|to) (?:the )?chat"#,
        #"(?:does that make sense|is that clear|are you ready(?: to (?:start|begin))?|have we lost you|are you still there|can you still hear me)(?: so far)?"#,
        #"(?:do you mean|are you asking(?: me)?|am i supposed to|should i (?:answer|start|continue))\b.*"#,
        #"(?:my name is .+|i'll be your interviewer(?: today)?|that(?:'s| is) (?:all for now|everything i had)|let me know if you can (?:hear|see) me)"#,
        #"(?:you have|we have|there are) (?:about )?\w+ minutes? (?:left|remaining)"#
    ].joined(separator: "|") + ")[.!?, ]*$")

    private static let directQuestion = SpeechPattern(#"^(?:(?:what|why|which|who|whom|whose|how)\b|(?:when|where)(?:'s| (?:exactly|in|on|can|could|would|should|will|do|does|did|is|are|was|were|has|have|had|might)\b)|(?:can|could|would|should|will|have|has|had|are|is|were|was|do|does|did) (?:you|we|i|it|there|they|he|she|an?|the|our|your|this|that|these|those|either|both|each|all|any|some)\b|(?:any|thoughts on|your take on)\b)"#)
    private static let command = SpeechPattern(#"^(?:(?:quickly|briefly|specifically) )?(?:tell (?:me|us)|walk (?:me|us) through|talk (?:me |us )?through|take (?:me|us) through|go over|give (?:me|us)|share (?:an? |your |some |with )|elaborate|explain|describe|implement|write|design|compare|solve|find|discuss|show (?:me|us)|outline|derive|build|calculate|clarify|define|demonstrate|review|provide|list|sort|reverse|analy[sz]e|optimi[sz]e)\b"#)
    private static let indirect = SpeechPattern(#"^(?:(?:i|we)(?:'d| would) (?:like|love) (?:to (?:hear|know|understand|see)|you to)|(?:i'm|i am|we're|we are) (?:curious|interested) (?:about|in|how|what|why|whether)|let(?:'s| us) (?:start|begin) with (?:your (?:background|experience|current role|last project)|a brief introduction)\b|(?:a|an|one|another) (?:concrete |specific |quick |real |brief )?(?:example|scenario|trade-?off|option|approach)\b|your (?:biggest|greatest|main|top|most (?:challenging|recent|successful)|reasoning|approach|experience with|role in|contribution|first step)\b|(?:same (?:question|problem)|do (?:it|that) (?:again|with|without|in|using)|try (?:it|that) (?:again|with|without|in|using))\b|(?:time|space) complexity$)"#)
    private static let context = SpeechPattern(#"^(?:given\b|assum(?:e|ing)\b|suppose\b|imagine\b|consider\b|say (?:you|we|the)\b|let(?:'s| us) (?:say|assume|imagine|suppose)\b|for (?:this|the following|our) (?:scenario|question|exercise|example|problem)\b|you (?:have|are given|need to|cannot|can\x27t|must|mustn\x27t|may only|should only)\b|(?:there (?:is|are)|we have) (?:an?|two|three|some|several|multiple)\b|(?:the|each|our) (?:table|array|input|list|schema|dataset|service|system|record|row|column|traffic|request|query|solution|results?|output|expected output|main constraint)\b|(?:it|we) (?:needs? to|must|has to|cannot|can\x27t)\b|(?:use only|make sure|keep in mind|note that|return only|do not|don't)\b|(?:if|when|unless|provided|using|including|without|and with|where)\b)"#)
    private static let setupLead = SpeechPattern(#"^(?:in|for|with|under)\b"#)
    private static let embeddedClause = SpeechPattern(#"\b(?:(?:what|why|when|where|which|who|how) (?:would|could|can|should|will|do|does|did|is|are|happens?|have|has)|(?:can|could|would|will|should) (?:you|we))\b"#)
    private static let shortFollowUp = SpeechPattern(#"^(?:if|unless|using|without)\b"#)
    private static let shortDirectQuestion = SpeechPattern(#"^(?:why|how|when|where|who|which one|what else)$"#)
    private static let letterSequence = SpeechPattern(#"^(?:like[ ,]+)?[\"“”']?\p{L}(?:[ ,]+\p{L}){2,}[\"“”'.!?]*$"#)
    private static let topicCueLead = SpeechPattern(#"^(?:i|we)(?:[ ,]+(?:i|we))*(?:[ ,]+(?:can|could|will)|'ll) (?:explain|describe|demonstrate|run|show|(?:talk|walk) you through) (?:you )?"#)
    private static let nonTopicSubject = SpeechPattern(#"^(?:it|this|that|them|now|(?:my|our|the) (?:screen|slides|audio|camera|mic|microphone|video))(?: (?:now|right now|first|quickly|in a moment))?$"#)
    private static let reported = SpeechPattern(#"^(?:(?:he|she|they|the interviewer|my manager|someone) (?:asked|said|wanted|wondered)|(?:i|we) (?:know|explained|remember|told|described|said)|(?:let me|i(?:'ll| will)) (?:explain|describe|show|tell))\b"#)
    private static let incompleteStem = SpeechPattern("^(?:" + [
        #"(?:how|what|why|where|when|which|who)(?: (?:if|about|is|are|was|would|could|can|do|does|did|should|will|has|have))?(?: (?:you|we|it|the|there|the candidate))?"#,
        #"(?:can|could|would|should|do|did|will) (?:you|we|i|it|they)(?: (?:please )?(?:explain|show|describe|tell us|tell me|compare|use))?"#,
        #"(?:quickly |briefly )?(?:walk (?:me|us) through|take (?:me|us) through|tell (?:me|us)|explain|describe|show (?:me|us)|talk (?:me |us )?through|compare|implement|write|design)(?: (?:how|what|why|when|where))?"#
    ].joined(separator: "|") + ")$")
    private static let strongDangling = SpeechPattern(#"\b(?:and|or|but|because|using|such as|instead of|in terms of|whether|what if|the difference between|if|given that|time when|the|a|an)$"#)
    private static let weakDangling = SpeechPattern(#"\b(?:with|about|to|from|for|of|than)$"#)
    private static let incompleteVerb = SpeechPattern(#"^(?:(?:what|who|how|where|when|why) (?:would|could|can|should|will|do|does|did) |(?:could|would|can|should|will) )(?:you|we|they|it) (?:please )?(?:compare|explain|describe|show|use|build|design|implement|handle|improve|avoid|write|find)$"#)
    private static let sentencePunctuation = CharacterSet(charactersIn: " .!?,…")
    private static let trailingConstraint = SpeechPattern(#"^(?:you (?:cannot|can't|must|mustn't|may only|should only)|(?:it|we) (?:must|has to|cannot|can't)|use only|return only|make sure|do not|don't|without|(?:the|each) (?:results?|output|input|solution) (?:must|should|can(?:not|'t))|the (?:input|array|list|dataset) is (?:already sorted|sorted|unsorted|empty|read[- ]only|immutable))\b"#)
    private static let newScenario = SpeechPattern(#"^(?:given|assume|assuming|suppose|imagine|consider|say (?:you|we|the)|let(?:'s| us) (?:say|assume|imagine|suppose)|you (?:have|are given)|for (?:the following|this) (?:scenario|exercise|problem|example))\b"#)

    static func isTrailingConstraint(_ text: String, language: TranscriptionLanguage = .english) -> Bool {
        if let rules = LocalizedInterviewSpeech.rules(for: language) { return rules.isTrailingConstraint(text) }
        return trailingConstraint.matches(withoutFiller(text))
    }

    static func startsScenario(_ text: String, language: TranscriptionLanguage = .english) -> Bool {
        if let rules = LocalizedInterviewSpeech.rules(for: language) { return rules.startsScenario(text) }
        return newScenario.matches(withoutFiller(text))
    }

    private static func withoutFiller(_ text: String) -> String {
        filler.removing(from: text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func sentences(in value: String) -> [String] {
        let input = value as NSString
        let matches = sentenceBreak.matches(in: value, range: NSRange(location: 0, length: input.length))
        var start = 0
        var result: [String] = []
        for match in matches {
            result.append(input.substring(with: NSRange(location: start, length: match.range.location - start)))
            start = NSMaxRange(match.range)
        }
        result.append(input.substring(from: start))
        return result
    }

    static func classify(_ text: String, language: TranscriptionLanguage = .english) -> Kind {
        if let rules = LocalizedInterviewSpeech.rules(for: language) { return rules.classify(text) }
        let normalized = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let question = filler.removing(from: normalized)
        let words = question.trimmingCharacters(in: sentencePunctuation)
        guard words.contains(where: \.isLetter) else { return .chatter }
        let topic = topicCueLead.removing(from: words)
        let namesTopic = topic != words && topic.contains(where: \.isLetter) && !nonTopicSubject.matches(topic)
        if chatter.matches(normalized) || (normalized != question && chatter.matches(question)) ||
            letterSequence.matches(question) || (!namesTopic && reported.matches(words)) { return .chatter }
        let markedQuestion = question.hasSuffix("?")
        if markedQuestion && shortDirectQuestion.matches(words) { return .request }
        if incompleteStem.matches(words) { return .unfinished }

        let contextual = context.matches(words)
        var hasEmbeddedRequest = false
        if contextual || setupLead.matches(words) {
            let clause = words.split(separator: ",").dropFirst().lazy
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { directQuestion.matches($0) || command.matches($0) || indirect.matches($0) }
            if let request = clause ?? embeddedClause.tail(from: words) {
                if incompleteStem.matches(request) || (!markedQuestion && incompleteVerb.matches(request)) {
                    return .unfinished
                }
                hasEmbeddedRequest = true
            } else if let last = words.split(separator: ",").dropFirst().last,
                      incompleteStem.matches(last.trimmingCharacters(in: .whitespaces)) {
                return .unfinished
            }
        }
        let hasRequest = namesTopic || hasEmbeddedRequest ||
            (markedQuestion && (!contextual || shortFollowUp.matches(words))) ||
            directQuestion.matches(words) || command.matches(words) || indirect.matches(words)
        if hasRequest && (strongDangling.matches(words) ||
                          (!markedQuestion && (weakDangling.matches(words) || incompleteVerb.matches(words)))) {
            return .unfinished
        }
        if hasRequest { return .request }
        return contextual ? .context : .other
    }
}

struct DetectedQuestion: Identifiable, Equatable {
    let id: Int
    var text: String
    let askedAt: Date
    var transcriptIDs: [Int]

    fileprivate mutating func append(_ text: String, ids: [Int]) {
        self.text += " " + text
        for id in ids where !transcriptIDs.contains(id) { transcriptIDs.append(id) }
    }
}

struct QuestionDetection {
    enum Change: Equatable {
        case question(DetectedQuestion)
        case amendment(questionID: Int, text: String, transcriptIDs: [Int])
    }

    private typealias Sentence = (text: String, kind: InterviewSpeech.Kind)
    private struct Commit {
        var id: Int
        var transcriptIDs: [Int]
        let at: Date
        let sentences: [Sentence]
    }

    private static let amendmentWindow: TimeInterval = 4
    private let language: TranscriptionLanguage
    private var pending: [Commit] = []
    private var latest: (fingerprint: String, at: Date)?
    private var nextID = 1
    private var prefix = ""
    private var prefixIDs: [Int] = []
    private var prefixTime = Date.distantPast
    private var unfinished = false
    private var previousQuestion: DetectedQuestion?
    private var acceptsOpeningConstraint = true

    init(language: TranscriptionLanguage = .english) {
        self.language = language
    }

    var hasPending: Bool { !pending.isEmpty }
    var pendingEndsWithUnfinishedQuestion: Bool {
        pending.reversed().lazy.compactMap { utterance in
            utterance.sentences.last { $0.kind != .chatter }?.kind
        }.first == .unfinished
    }
    var pendingEndsWithExplicitQuestion: Bool {
        for utterance in pending.reversed() {
            guard let sentence = utterance.sentences.last(where: { $0.kind != .chatter }) else { continue }
            return sentence.kind == .request && sentence.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")
        }
        return false
    }

    mutating func append(_ text: String, id: Int? = nil, at now: Date = Date()) -> Bool {
        let fingerprint = text.lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: " .!?,…¿¡।॥"))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !fingerprint.isEmpty else { return false }
        if let latest, fingerprint == latest.fingerprint,
           !pending.isEmpty || now.timeIntervalSince(latest.at) < 2 { return false }
        let transcriptID = id ?? nextID
        nextID = max(nextID, transcriptID + 1)
        let sentences = InterviewSpeech.sentences(in: text).map { ($0, InterviewSpeech.classify($0, language: language)) }
        var commit = Commit(id: transcriptID, transcriptIDs: [transcriptID], at: now, sentences: sentences)
        if let latest, now.timeIntervalSince(latest.at) < 0.3, !pending.isEmpty,
           latest.fingerprint.split(separator: " ").count >= 4, fingerprint.hasPrefix(latest.fingerprint + " ") {
            // Some recognizers emit a short commit and immediately send an expanded replacement.
            let original = pending.removeLast()
            commit.id = original.id
            commit.transcriptIDs = original.transcriptIDs + [transcriptID]
        }
        latest = (fingerprint, now)
        pending.append(commit)
        if pending.count > 48 { pending.removeFirst() }
        return true
    }

    mutating func takeQuestion(at now: Date = Date()) -> String? {
        for change in takeChanges(at: now).reversed() {
            if case .question(let question) = change { return question.text }
        }
        return nil
    }

    mutating func takeChanges(at now: Date = Date(), mergeRequestsInTurn: Bool = false) -> [Change] {
        let utterances = pending
        pending.removeAll(keepingCapacity: true)
        let turnHasRequest = mergeRequestsInTurn && utterances.contains { utterance in
            utterance.sentences.contains { $0.kind == .request }
        }
        var current: DetectedQuestion?
        var amendment: DetectedQuestion?
        var changes: [Change] = []
        for utterance in utterances {
            if utterance.at.timeIntervalSince(prefixTime) > 9 { clearPrefix() }
            let containsRequest = utterance.sentences.contains { $0.kind == .request }
            for (sentence, classification) in utterance.sentences {
                var kind = classification
                if kind == .other {
                    if unfinished, InterviewSpeech.classify(join(prefix, sentence, continuation: true), language: language) == .request {
                        kind = .request
                    } else if containsRequest || turnHasRequest {
                        // One turn can include declarative setup and constraints.
                        kind = .context
                    }
                }
                switch kind {
                case .chatter, .other: continue
                case .context:
                    if let question = current, prefix.isEmpty,
                       mergeRequestsInTurn || question.id == utterance.id ||
                       (!containsRequest && !InterviewSpeech.startsScenario(sentence, language: language) &&
                        utterance.at.timeIntervalSince(question.askedAt) <= Self.amendmentWindow) {
                        current?.append(sentence, ids: utterance.transcriptIDs)
                    } else if prefix.isEmpty, !containsRequest, InterviewSpeech.isTrailingConstraint(sentence, language: language) {
                        // A standalone constraint can introduce the first question or amend a recent one.
                        // After the ownership window, the text remains available in the transcript.
                        if !mergeRequestsInTurn, var question = previousQuestion, current == nil,
                           utterance.at.timeIntervalSince(question.askedAt) <= Self.amendmentWindow {
                            question.append(sentence, ids: utterance.transcriptIDs)
                            previousQuestion = question
                            amendment = question
                        } else if acceptsOpeningConstraint && current == nil {
                            savePrefix(sentence, from: utterance)
                        }
                    } else {
                        savePrefix(sentence, from: utterance)
                    }
                case .unfinished:
                    savePrefix(sentence, from: utterance)
                    unfinished = true
                case .request:
                    if let edited = amendment {
                        changes.append(.amendment(questionID: edited.id, text: edited.text, transcriptIDs: edited.transcriptIDs))
                        amendment = nil
                    }
                    if !mergeRequestsInTurn, let question = current, question.id != utterance.id {
                        changes.append(.question(question))
                        current = nil
                    }
                    let text = join(prefix, sentence, continuation: unfinished)
                    let ids = prefixIDs + utterance.transcriptIDs.filter { !prefixIDs.contains($0) }
                    if current != nil {
                        current?.append(text, ids: ids)
                    } else {
                        current = DetectedQuestion(id: utterance.id, text: text, askedAt: utterance.at, transcriptIDs: ids)
                    }
                    clearPrefix()
                }
            }
        }
        if now.timeIntervalSince(prefixTime) > 9 { clearPrefix() }
        if let amended = amendment {
            changes.append(.amendment(questionID: amended.id, text: amended.text, transcriptIDs: amended.transcriptIDs))
        }
        if let current {
            changes.append(.question(current))
            previousQuestion = current
            acceptsOpeningConstraint = false
        }
        return changes
    }

    mutating func resetFragments() {
        pending.removeAll()
        latest = nil
        previousQuestion = nil
        acceptsOpeningConstraint = false
        clearPrefix()
    }

    private mutating func savePrefix(_ text: String, from utterance: Commit) {
        prefix = String(join(prefix, text, continuation: unfinished).suffix(1_500))
        for id in utterance.transcriptIDs where !prefixIDs.contains(id) { prefixIDs.append(id) }
        prefixTime = utterance.at
    }

    private mutating func clearPrefix() {
        prefix = ""
        prefixIDs = []
        prefixTime = .distantPast
        unfinished = false
    }

    private func join(_ prefix: String, _ text: String, continuation: Bool) -> String {
        guard !prefix.isEmpty else { return text }
        let lead = continuation ? prefix.trimmingCharacters(in: CharacterSet(charactersIn: " .,!?…।॥")) : prefix
        return lead + " " + text
    }
}

struct SpeechPattern {
    let expression: NSRegularExpression

    init(_ pattern: String) {
        expression = try! NSRegularExpression(pattern: pattern)
    }

    func matches(_ text: String) -> Bool {
        expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func removing(from text: String) -> String {
        expression.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    func tail(from text: String) -> String? {
        guard let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range, in: text) else { return nil }
        return String(text[range.lowerBound...])
    }
}
