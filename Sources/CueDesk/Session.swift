import SwiftUI

enum Phase: String { case idle = "Ready", connecting = "Connecting", listening = "Listening", paused = "Paused" }

enum GenerationMode: String, CaseIterable, Identifiable {
    case automatic = "Automatic"
    case manual = "Manual"
    var id: Self { self }
}

struct TranscriptTurn: Identifiable, Equatable {
    let id: Int
    let text: String
    let at: Date
}

struct TranscriptionActivity {
    private var audibleSamples = 0
    private var quietSamples = 0

    mutating func record(samples: Int, audible: Bool) -> Bool {
        if audible {
            audibleSamples = min(8 * AudioPacket.sampleRate, audibleSamples + samples)
            quietSamples = 0
        } else {
            quietSamples = min(2 * AudioPacket.sampleRate, quietSamples + samples)
            if quietSamples >= 2 * AudioPacket.sampleRate { audibleSamples = 0 }
        }
        return audibleSamples >= 8 * AudioPacket.sampleRate
    }
}

@MainActor final class Session: ObservableObject {
    @Published var phase = Phase.idle
    @Published var round = Round.technical
    @Published var generationMode = GenerationMode.automatic
    @Published var transcriptionLanguage: TranscriptionLanguage {
        didSet {
            guard transcriptionLanguage != oldValue else { return }
            preferences.set(transcriptionLanguage.rawValue, forKey: "interviewLanguage")
            endPreflight()
            questionDetection = QuestionDetection(language: transcriptionLanguage)
            preflightText = ""
            preflightIssue = ""
            preflightAudioLevel = 0
            resetAnswerConversation()
        }
    }
    @Published var sources = [AudioSource.system]
    @Published var sourceID: String {
        didSet {
            guard sourceID != oldValue else { return }
            endPreflight()
            preflightText = ""
            preflightIssue = ""
            preflightAudioLevel = 0
        }
    }
    @Published var resume = Attachment() {
        didSet { if resume != oldValue { resetAnswerConversation() } }
    }
    @Published var job = Attachment() {
        didSet { if job != oldValue { resetAnswerConversation() } }
    }
    @Published var context = InterviewContext() {
        didSet { if context != oldValue { resetAnswerConversation() } }
    }
    @Published var issue = ""
    @Published private(set) var transcriptTurns: [TranscriptTurn] = []
    var transcript: [String] { transcriptTurns.map(\.text) }
    @Published var partial = ""
    var cards: [AnswerCard] { answerState.cards }
    var writing: Bool { answerState.active != nil }
    var writingCardID: UUID? { answerState.active?.cardID }
    @Published var isSample = false
    @Published private(set) var isWritten = false
    @Published var level = 0.0
    @Published var silent = false
    @Published private(set) var noSpeech = false
    @Published private(set) var latestDetectedQuestion = ""
    @Published private(set) var reconnecting = false
    @Published private(set) var preflightActive = false
    @Published private(set) var preflightText = ""
    @Published private(set) var preflightAudioLevel = 0.0
    @Published private(set) var preflightIssue = ""
    @Published var microphoneEnabled = false {
        didSet {
            guard microphoneEnabled != oldValue else { return }
            if microphoneEnabled, phase == .listening, !isSample, !isWritten {
                if candidateReader == nil { startCandidateAudio() }
            } else if !microphoneEnabled {
                if !repeatingQuestionFromMicrophone { stopCandidateAudio() }
                candidateTurns = []
                microphoneIssue = ""
            }
            resetAnswerConversation()
        }
    }
    @Published private(set) var candidateTurns: [TranscriptTurn] = []
    var microphoneTranscript: [String] { candidateTurns.map(\.text) }
    @Published private(set) var microphoneIssue = ""
    @Published private(set) var repeatingQuestionFromMicrophone = false
    @Published private(set) var questionRepeatReady = false
    @Published private(set) var questionRepeatFinishing = false
    var hasUnansweredDetectedQuestion: Bool {
        guard let id = detectedQuestions.last?.id else { return false }
        guard let card = answerState.card(for: id) else { return true }
        if case .interrupted = card.status { return true }
        return false
    }
    /// The call app Automatic would capture right now, refreshed with `sources`.
    @Published private(set) var detectedSource: AudioSource?
    /// The source this session is capturing, once it has started.
    @Published private(set) var activeSource: AudioSource?
    var isAutomaticSource: Bool { sourceID == AudioSource.automaticID }
    var captureScope: String? {
        activeSource?.name ?? (isAutomaticSource ? detectedSource?.name : sources.first { $0.id == sourceID }?.name)
    }
    var showPanel: () -> Void = {}
    var hidePanel: () -> Void = {}
    var onStop: ((InterviewReview) -> Void)?

    private enum Purpose { case call, preflight }

    private let capture: AudioCapturing
    private let microphone: CandidateAudioCapturing
    private let answers: AnswerChannel
    private let preferences: UserDefaults
    private let discoverSources: () -> [AudioSource]
    private let isPlaying: (AudioSource) -> Bool
    private let openTranscription: ([String], TranscriptionLanguage) async throws -> URLSessionWebSocketTask
    private let reconnectDelays: [Duration]
    private let questionQuietInterval: Duration
    private var scribe: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var routeWatch: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var retry: Task<Void, Never>?
    private var preflightLimit: Task<Void, Never>?
    private var questionWait: Task<Void, Never>?
    private var submitAfterCommit = false
    private var answerTask: Task<Void, Never>?
    @Published private var answerState = AnswerQueue()
    private var historyBoundary = 0
    private var sampleStream: Task<Void, Never>?
    private var candidateReader: Task<Void, Never>?
    private var candidateWriter: Task<Void, Never>?
    private var candidateRetry: Task<Void, Never>?
    private var candidateWatchdog: Task<Void, Never>?
    private var candidateSocket: URLSessionWebSocketTask?
    private var candidateEpoch = UUID()
    private var candidateRecoveryAttempt = 0
    private var candidateConnectedAt: ContinuousClock.Instant?
    private var repeatFragments: [String] = []
    private var repeatPartial = ""
    private var repeatFinish: Task<Void, Never>?
    private var epoch = UUID()
    private var recoveryAttempt = 0
    private var connectedAt: ContinuousClock.Instant?
    private var questionDetection: QuestionDetection
    private var transcriptionActivity = TranscriptionActivity()
    private let clock = ContinuousClock()
    private var lastAudio = ContinuousClock.now
    private var lastLevelAt: ContinuousClock.Instant?
    private var turnSequence = 0
    private var lastQuestionFingerprint = ""
    private var possibleReplay: (question: String, expires: ContinuousClock.Instant)?
    private var detectedQuestions: [DetectedQuestion] = []
    var recordedQuestions: [Int: String] {
        Dictionary(uniqueKeysWithValues: detectedQuestions.map { question in
            (question.id, answerState.card(for: question.id)?.question ?? question.text)
        })
    }
    private var sampleNumber = 0
    private var samplePairs: [Int: (round: Round, answer: String)] = [:]

    init(capture: AudioCapturing = CallCapture(), answers: AnswerChannel? = nil,
         openTranscription: (() async throws -> URLSessionWebSocketTask)? = nil,
         microphone: CandidateAudioCapturing? = nil,
         reconnectDelays: [Duration] = [.milliseconds(350), .seconds(2), .seconds(5), .seconds(10), .seconds(20)],
         questionQuietInterval: Duration = .seconds(3),
         preferences: UserDefaults = .standard,
         discoverSources: @escaping () -> [AudioSource] = AudioDevices.sources,
         isPlaying: @escaping (AudioSource) -> Bool = AudioDevices.isPlaying) {
        self.capture = capture
        self.microphone = microphone ?? MicrophoneCapture()
        self.answers = answers ?? AnswerChannel()
        self.preferences = preferences
        self.discoverSources = discoverSources
        self.isPlaying = isPlaying
        let language = preferences.string(forKey: "interviewLanguage").flatMap(TranscriptionLanguage.init(rawValue:))
            ?? .english
        transcriptionLanguage = language
        questionDetection = QuestionDetection(language: language)
        sourceID = preferences.string(forKey: "callAudioSource")
            ?? preferences.string(forKey: "source").flatMap { $0 == "*" ? nil : $0 } ?? ""
        self.reconnectDelays = reconnectDelays
        self.questionQuietInterval = questionQuietInterval
        if let openTranscription {
            self.openTranscription = { _, _ in try await openTranscription() }
        } else {
            self.openTranscription = { terms, language in
                try await LocalBackend.shared.socket("transcription", keyterms: terms, language: language)
            }
        }
        self.answers.text = { [weak self] value, final in
            guard let self else { return }
            answerState.publish(value, final: final)
            if final { finishAnswer() }
        }
        self.answers.failed = { [weak self] error in
            guard let self else { return }
            answerState.interrupt(error)
            issue = error
            finishAnswer()
        }
        refresh()
    }

    func refresh() {
        let next = discoverSources()
        if next != sources { sources = next }
        let detected = CallAppDetection.choose(from: next, playing: isPlaying)
        if detected != detectedSource { detectedSource = detected }
    }

    private func resolvedSource() -> AudioSource? {
        isAutomaticSource ? detectedSource : sources.first { $0.id == sourceID }
    }

    private var missingSourceMessage: String {
        isAutomaticSource
            ? "CueDesk couldn’t find your call. Join the meeting first, or choose All system audio."
            : "Select an available call app, then start again."
    }

    func start(showInterface: Bool = true) {
        guard phase == .idle || phase == .paused else { return }
        if isSample { phase = .listening; startNextAnswer(); return }
        if isWritten { resumeWritten(showInterface: showInterface); return }
        endPreflight()
        refresh()
        guard let source = resolvedSource() else {
            issue = missingSourceMessage
            return
        }
        preferences.set(sourceID, forKey: "callAudioSource")
        activeSource = source
        issue = ""
        recoveryAttempt = 0
        phase = .connecting
        if showInterface { showPanel() }
        answers.warm()
        connect(source, purpose: .call)
    }

    func startWritten() {
        guard phase == .idle else { return }
        endPreflight()
        isWritten = true
        resumeWritten(showInterface: true)
    }

    private func resumeWritten(showInterface: Bool) {
        issue = ""
        reconnecting = false
        phase = .listening
        answers.warm()
        if showInterface { showPanel() }
        startNextAnswer()
    }

    func beginPreflight() {
        guard phase == .idle, !preflightActive else { return }
        preflightIssue = ""
        preflightText = ""
        preflightAudioLevel = 0
        refresh()
        guard let source = resolvedSource() else {
            preflightIssue = isAutomaticSource
                ? "No call app was found. Join your meeting or play audio in it, then test again."
                : "Select an available audio source to test."
            return
        }
        preflightActive = true
        connect(source, purpose: .preflight)
        let token = epoch
        preflightLimit = Task {
            try? await Task.sleep(for: .seconds(25))
            guard !Task.isCancelled, epoch == token, preflightActive else { return }
            preflightIssue = preflightText.isEmpty
                ? "No speech was transcribed. Check the selected audio source and play spoken audio."
                : "Speech was detected. Play a complete sentence to verify transcription."
            endPreflight()
        }
    }

    func endPreflight() {
        endPreflight(keepTranscript: false)
    }

    private func endPreflight(keepTranscript: Bool) {
        guard preflightActive else { return }
        preflightActive = false
        if !keepTranscript { preflightText = "" }
        preflightLimit?.cancel()
        preflightLimit = nil
        stopCallTransport()
    }

    private func connect(_ source: AudioSource, purpose: Purpose) {
        let token = epoch
        watchdog = Task {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, epoch == token else { return }
            callFailed("Transcription did not connect. Check your network connection, then resume.", purpose: purpose, token: token)
        }
        reader = Task {
            do {
                let terms = TranscriptionVocabulary.keyterms(context.vocabulary)
                let socket = try await openTranscription(terms, transcriptionLanguage)
                guard token == epoch, !Task.isCancelled else { socket.cancel(); return }
                scribe = socket
                var started = false
                while !Task.isCancelled {
                    let event = try await SessionWire.receive(socket)
                    guard token == epoch else { return }
                    let value = (event["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    switch event["message_type"] as? String {
                    case "session_started" where !started:
                        started = true
                        do { try beginCapture(source, socket: socket, purpose: purpose, token: token) }
                        catch {
                            callFailed(error.localizedDescription, purpose: purpose, token: token, retryable: false)
                            return
                        }
                        watchdog?.cancel()
                        if purpose == .call {
                            connectedAt = clock.now
                            if reconnecting { issue = "" }
                            reconnecting = false
                            phase = .listening
                            watchRoute(source, socket: socket, token: token)
                            scheduleQuestion()
                            startNextAnswer()
                            if microphoneEnabled { startCandidateAudio() }
                        }
                    case "partial_transcript" where started:
                        if purpose == .preflight {
                            if !value.isEmpty { preflightText = value }
                        } else if value != partial {
                            if !value.isEmpty { markRecognizedSpeech() }
                            partial = value
                            scheduleQuestion()
                        }
                    case "committed_transcript" where started:
                        if purpose == .preflight {
                            if !value.isEmpty { preflightText = value; endPreflight(keepTranscript: true); return }
                        } else { commit(value) }
                    default:
                        if let error = ProviderFailure(event: event) { throw error }
                    }
                }
            } catch {
                let failure = error as? ProviderFailure
                callFailed(failure?.message ?? "Live transcription disconnected. Check your network, then resume.",
                           purpose: purpose, token: token, retryable: failure?.retryable ?? true,
                           retryAfter: failure?.retryAfter)
            }
        }
    }

    private func beginCapture(_ source: AudioSource, socket: URLSessionWebSocketTask, purpose: Purpose, token: UUID) throws {
        writer?.cancel()
        let chunks = try capture.start(source: source)
        markRecognizedSpeech()
        lastAudio = clock.now
        lastLevelAt = nil
        writer = Task(priority: .userInitiated) { [weak self] in
            do {
                try await AudioPacket.transmit(chunks, to: socket) { [weak self] packet in
                    let signal = packet.measure()
                    return self?.recordAudio(level: signal.level, audible: signal.audible, samples: packet.samples,
                                             purpose: purpose, token: token) ?? false
                }
                if !Task.isCancelled {
                    self?.callFailed("The call audio stream stopped.", purpose: purpose, token: token)
                }
            } catch {
                if !Task.isCancelled { self?.callFailed(error.localizedDescription, purpose: purpose, token: token) }
            }
        }
    }

    private func recordAudio(level value: Double, audible: Bool, samples: Int, purpose: Purpose, token: UUID) -> Bool {
        guard token == epoch, !Task.isCancelled else { return false }
        if purpose == .preflight {
            if preflightAudioLevel != value { preflightAudioLevel = value }
            return true
        }
        let now = clock.now
        if audible {
            lastAudio = now
            if silent { silent = false }
        }
        if let lastLevelAt {
            if lastLevelAt.duration(to: now) >= .milliseconds(115), abs(level - value) >= 0.01 {
                level = value
                self.lastLevelAt = now
            }
        } else {
            level = value
            lastLevelAt = now
        }
        let noRecognizedSpeech = transcriptionActivity.record(samples: samples, audible: audible)
        if noSpeech != noRecognizedSpeech { noSpeech = noRecognizedSpeech }
        return true
    }

    private func markRecognizedSpeech() {
        transcriptionActivity = TranscriptionActivity()
        if noSpeech { noSpeech = false }
    }

    private func callFailed(_ message: String, purpose: Purpose, token: UUID, retryable: Bool = true,
                            retryAfter: Duration? = nil) {
        guard token == epoch, !Task.isCancelled else { return }
        if purpose == .preflight {
            preflightIssue = message
            endPreflight()
            return
        }
        if let connectedAt, connectedAt.duration(to: clock.now) >= .seconds(25) { recoveryAttempt = 0 }
        processDetectedQuestions(automatic: false)
        questionDetection.resetFragments()
        stopCallTransport()
        if retryable, recoveryAttempt < reconnectDelays.count, (retryAfter ?? .zero) <= .seconds(30) {
            if !lastQuestionFingerprint.isEmpty {
                possibleReplay = (lastQuestionFingerprint, clock.now.advanced(by: .seconds(12)))
            }
            let delay = max(reconnectDelays[recoveryAttempt], retryAfter ?? .zero)
            recoveryAttempt += 1
            reconnecting = true
            phase = .connecting
            issue = "Connection interrupted. Reconnecting (\(recoveryAttempt)/\(reconnectDelays.count))…"
            let reconnectToken = epoch
            retry = Task {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, epoch == reconnectToken else { return }
                refresh()
                let previous = activeSource.flatMap { active in sources.first { $0.id == active.id } }
                guard let source = isAutomaticSource ? previous ?? resolvedSource() : resolvedSource() else {
                    callFailed("The selected call app is unavailable. Reopen it or choose another source.",
                               purpose: .call, token: reconnectToken)
                    return
                }
                activeSource = source
                connect(source, purpose: .call)
            }
        } else {
            reconnecting = false
            phase = .paused
            issue = message
        }
    }

    private func watchRoute(_ initial: AudioSource, socket: URLSessionWebSocketTask, token: UUID) {
        var previous = initial
        var output = AudioDevices.output
        var input = AudioDevices.input
        let automatic = isAutomaticSource && initial.id != AudioSource.system.id
        routeWatch = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, epoch == token else { return }
                let isSilent = lastAudio.duration(to: clock.now) > .seconds(8)
                if silent != isSilent { silent = isSilent }
                let nextOutput = AudioDevices.output
                let nextInput = AudioDevices.input
                if input != nextInput, microphoneEnabled { startCandidateAudio() }
                input = nextInput
                let available = initial.id == AudioSource.system.id ? [AudioSource.system] : discoverSources()
                var current = available.first { $0.id == previous.id }
                if automatic, current == nil || isSilent,
                   let detected = CallAppDetection.choose(from: available, playing: isPlaying),
                   detected.id != previous.id, current == nil || isPlaying(detected) {
                    // The first pick went quiet while another call app plays, or it closed.
                    current = detected
                }
                guard let current else {
                    callFailed("The selected call app closed. Reopen it or select another source and resume.",
                               purpose: .call, token: token)
                    return
                }
                if output != nextOutput || previous != current {
                    do { try beginCapture(current, socket: socket, purpose: .call, token: token) }
                    catch { callFailed(error.localizedDescription, purpose: .call, token: token); return }
                    previous = current
                    output = nextOutput
                    if activeSource != current { activeSource = current }
                }
            }
        }
    }

    func toggleQuestionRepeat() {
        guard phase == .listening, !isWritten, !isSample else { return }
        if !repeatingQuestionFromMicrophone {
            repeatingQuestionFromMicrophone = true
            questionRepeatReady = candidateConnectedAt != nil
            issue = ""
            microphoneIssue = ""
            if candidateReader == nil { startCandidateAudio() }
            return
        }
        guard questionRepeatReady, !questionRepeatFinishing else { return }
        questionRepeatFinishing = true
        repeatFinish = Task {
            // Let the configured voice-activity detector commit the last spoken phrase.
            try? await Task.sleep(for: .milliseconds(950))
            guard !Task.isCancelled, phase == .listening, repeatingQuestionFromMicrophone else { return }
            let finalFragments = repeatPartial.isEmpty || repeatFragments.last == repeatPartial
                ? repeatFragments : repeatFragments + [repeatPartial]
            let text = finalFragments.joined(separator: " ")
            repeatFinish = nil
            clearQuestionRepeat()
            if !microphoneEnabled { stopCandidateAudio() }
            guard !text.isEmpty else {
                issue = "No microphone speech was captured. Repeat the question or type it."
                return
            }
            discardPendingCallQuestion()
            ask(text)
        }
    }

    private func clearQuestionRepeat() {
        repeatFinish?.cancel()
        repeatFinish = nil
        repeatingQuestionFromMicrophone = false
        questionRepeatReady = false
        questionRepeatFinishing = false
        repeatFragments = []
        repeatPartial = ""
    }

    private func startCandidateAudio(resetRecovery: Bool = true) {
        stopCandidateAudio()
        if resetRecovery { candidateRecoveryAttempt = 0 }
        microphoneIssue = ""
        let token = candidateEpoch
        candidateWatchdog = Task {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            candidateFailed("Microphone transcription did not connect.", token: token)
        }
        candidateReader = Task {
            do {
                // A separate authenticated connection keeps the candidate voice out of live question detection.
                let socket = try await openTranscription(TranscriptionVocabulary.keyterms(context.vocabulary),
                                                         transcriptionLanguage)
                guard candidateEpoch == token, !Task.isCancelled else { socket.cancel(); return }
                candidateSocket = socket
                while !Task.isCancelled {
                    let event = try await SessionWire.receive(socket)
                    guard candidateEpoch == token else { return }
                    switch event["message_type"] as? String {
                    case "session_started" where candidateWriter == nil:
                        candidateWatchdog?.cancel()
                        candidateWatchdog = nil
                        do {
                            let packets = try await microphone.start()
                            guard candidateEpoch == token, !Task.isCancelled else { return }
                            candidateConnectedAt = clock.now
                            if repeatingQuestionFromMicrophone { questionRepeatReady = true }
                            writeCandidatePackets(packets, socket: socket, token: token)
                        } catch {
                            candidateFailed(error.localizedDescription, token: token, retryable: false)
                            return
                        }
                    case "partial_transcript" where repeatingQuestionFromMicrophone:
                        repeatPartial = (event["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    case "committed_transcript":
                        if let text = (event["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !text.isEmpty {
                            if repeatingQuestionFromMicrophone {
                                if repeatFragments.last != text { repeatFragments.append(text) }
                                repeatPartial = ""
                                continue
                            }
                            let at = Date()
                            if let latest = candidateTurns.last, latest.text == text, at.timeIntervalSince(latest.at) < 2 {
                                continue
                            }
                            turnSequence += 1
                            candidateTurns.append(TranscriptTurn(id: turnSequence, text: text, at: at))
                            if candidateTurns.count > 150 { candidateTurns.removeFirst() }
                        }
                    default:
                        if let error = ProviderFailure(event: event) { throw error }
                    }
                }
            } catch {
                let failure = error as? ProviderFailure
                candidateFailed(error.localizedDescription, token: token, retryable: failure?.retryable ?? true,
                                retryAfter: failure?.retryAfter)
            }
        }
    }

    private func writeCandidatePackets(_ packets: AsyncThrowingStream<Data, Error>, socket: URLSessionWebSocketTask, token: UUID) {
        candidateWriter = Task(priority: .userInitiated) { [weak self] in
            do {
                try await AudioPacket.transmit(packets, to: socket)
                if !Task.isCancelled { self?.candidateFailed("The microphone audio stream stopped.", token: token) }
            } catch {
                if !Task.isCancelled { self?.candidateFailed(error.localizedDescription, token: token) }
            }
        }
    }

    private func candidateFailed(_ message: String, token: UUID, retryable: Bool = true,
                                 retryAfter: Duration? = nil) {
        guard candidateEpoch == token, !Task.isCancelled else { return }
        if let candidateConnectedAt, candidateConnectedAt.duration(to: clock.now) >= .seconds(25) {
            candidateRecoveryAttempt = 0
        }
        if repeatingQuestionFromMicrophone {
            clearQuestionRepeat()
            issue = message
        }
        stopCandidateAudio()
        guard retryable, phase == .listening, microphoneEnabled,
              candidateRecoveryAttempt < reconnectDelays.count, (retryAfter ?? .zero) <= .seconds(30) else {
            microphoneIssue = message
            return
        }
        let delay = max(reconnectDelays[candidateRecoveryAttempt], retryAfter ?? .zero)
        candidateRecoveryAttempt += 1
        microphoneIssue = "Microphone connection interrupted. Reconnecting…"
        let reconnectToken = candidateEpoch
        candidateRetry = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, candidateEpoch == reconnectToken else { return }
            candidateRetry = nil
            startCandidateAudio(resetRecovery: false)
        }
    }

    private func stopCandidateAudio() {
        if repeatingQuestionFromMicrophone { questionRepeatReady = false }
        candidateEpoch = UUID()
        candidateReader?.cancel()
        candidateWriter?.cancel()
        candidateRetry?.cancel()
        candidateWatchdog?.cancel()
        candidateSocket?.cancel(with: .goingAway, reason: nil)
        candidateReader = nil
        candidateWriter = nil
        candidateRetry = nil
        candidateWatchdog = nil
        candidateSocket = nil
        candidateConnectedAt = nil
        microphone.stop()
    }

    func commit(_ value: String) {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, phase == .listening else { return }
        let hadPartial = !partial.isEmpty
        if hadPartial { partial = "" }
        markRecognizedSpeech()
        let at = Date()
        let accepted = questionDetection.append(value, id: turnSequence + 1, at: at)
        if accepted {
            turnSequence += 1
            transcriptTurns.append(TranscriptTurn(id: turnSequence, text: value, at: at))
            if transcriptTurns.count > 150 { transcriptTurns.removeFirst() }
        }
        if submitAfterCommit {
            submitAfterCommit = false
            answerLatestQuestion()
        } else if accepted || hadPartial {
            scheduleQuestion()
        }
    }

    private func scheduleQuestion() {
        questionWait?.cancel()
        guard partial.isEmpty, questionDetection.hasPending else { return }
        let quietAfterTranscript = clock.now.advanced(by: questionQuietInterval)
        questionWait = Task {
            var deadline = quietAfterTranscript
            repeat {
                try? await Task.sleep(until: deadline, clock: clock)
                guard !Task.isCancelled, phase == .listening, partial.isEmpty else { return }
                deadline = lastAudio.advanced(by: questionQuietInterval)
            } while deadline > clock.now
            questionWait = nil
            guard !repeatingQuestionFromMicrophone, !questionDetection.pendingEndsWithUnfinishedQuestion else { return }
            processDetectedQuestions(automatic: generationMode == .automatic)
        }
    }

    func discardPendingCallQuestion() {
        questionWait?.cancel()
        questionWait = nil
        submitAfterCommit = false
        partial = ""
        questionDetection.resetFragments()
    }

    @discardableResult
    private func processDetectedQuestions(automatic: Bool) -> [Int] {
        var discovered: [Int] = []
        for change in questionDetection.takeChanges(mergeRequestsInTurn: true) {
            switch change {
            case .question(let question):
                let key = fingerprint(question.text)
                if let possibleReplay, possibleReplay.expires > clock.now, possibleReplay.question == key { continue }
                possibleReplay = nil
                lastQuestionFingerprint = key
                detectedQuestions.append(question)
                discovered.append(question.id)
                latestDetectedQuestion = answerState.card(for: question.id)?.question ?? question.text
            case .amendment(let id, let text, let transcriptIDs):
                amendQuestion(id, text: text, transcriptIDs: transcriptIDs, automatic: automatic)
            }
        }
        if automatic { enqueueDetectedQuestions(discovered) }
        return discovered
    }

    private func amendQuestion(_ id: Int, text: String, transcriptIDs: [Int], automatic: Bool) {
        guard let index = detectedQuestions.firstIndex(where: { $0.id == id }) else { return }
        let previous = detectedQuestions[index].text
        detectedQuestions[index].text = text
        detectedQuestions[index].transcriptIDs = transcriptIDs

        var amended = text
        if let card = answerState.card(for: id) {
            if card.question != previous, text.hasPrefix(previous) {
                amended = card.question + text.dropFirst(previous.count)
            }
            if phase == .listening, amended != card.question {
                replaceAnswer(card.id, question: amended, in: card.round, automatic: automatic)
            }
        }
        if detectedQuestions.last?.id == id { latestDetectedQuestion = amended }
    }

    func answerLatestQuestion() {
        guard phase == .listening, !isWritten, !repeatingQuestionFromMicrophone else { return }
        if !partial.isEmpty {
            submitAfterCommit = true
            return
        }
        questionWait?.cancel()
        let discovered = processDetectedQuestions(automatic: false)
        guard let question = detectedQuestions.last else {
            issue = "No completed interview question is available yet."
            return
        }
        answerDetected(question)
        if generationMode == .automatic { enqueueDetectedQuestions(discovered, except: question.id) }
    }

    func answerTranscript(_ id: Int) {
        guard phase == .listening, let turn = transcriptTurns.first(where: { $0.id == id }) else { return }
        questionWait?.cancel()
        let discovered = processDetectedQuestions(automatic: false)
        let question = detectedQuestions.first(where: { $0.id == id })
            ?? detectedQuestions.last(where: { $0.transcriptIDs.contains(id) })
            ?? DetectedQuestion(id: turn.id, text: turn.text, askedAt: turn.at, transcriptIDs: [id])
        answerDetected(question)
        if generationMode == .automatic { enqueueDetectedQuestions(discovered, except: question.id) }
    }

    private func enqueueDetectedQuestions(_ discovered: [Int], except selectedID: Int? = nil) {
        for id in discovered where id != selectedID {
            if let question = detectedQuestions.last(where: { $0.id == id }) {
                answerDetected(question, automatic: true)
            }
        }
    }

    private func answerDetected(_ question: DetectedQuestion, automatic: Bool = false) {
        guard phase == .listening else { return }
        if let card = answerState.card(for: question.id) {
            if !automatic { retryAnswer(id: card.id) }
            return
        }
        let sample = isSample ? samplePairs[question.id] : nil
        addCard(AnswerCard(question: question.text, round: sample?.round ?? round, questionID: question.id,
                           askedAt: question.askedAt, sampleAnswer: sample?.answer,
                           language: isSample ? .english : transcriptionLanguage), automatic: automatic)
    }

    private func fingerprint(_ question: String) -> String {
        question.localizedLowercase
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    func ask(_ question: String, replace: Bool = false) {
        let clean = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .listening, !clean.isEmpty else { return }
        if replace, let existing = cards.last {
            replaceAnswer(existing.id, question: clean, in: existing.round)
        } else {
            addCard(AnswerCard(question: clean, round: round, language: transcriptionLanguage), automatic: false)
        }
    }

    private func addCard(_ card: AnswerCard, automatic: Bool) {
        if !automatic { issue = "" }
        answerState.add(card, automatic: automatic)
        startNextAnswer()
    }

    func retryAnswer(id: UUID) {
        guard phase == .listening, answerState.request(id) else { return }
        issue = ""
        startNextAnswer()
    }

    func editQuestion(id: UUID, text: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .listening, !clean.isEmpty, let card = answerState[id] else { return }
        replaceAnswer(id, question: clean, in: card.round)
    }

    func refineAnswer(id: UUID, instruction: String) {
        let clean = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .listening, !clean.isEmpty, let card = answerState[id], !card.finalizedAnswer.isEmpty else { return }
        enqueueAnswer(for: id, instruction: clean)
    }

    private func replaceAnswer(_ id: UUID, question: String, in round: Round, automatic: Bool = false) {
        if id == writingCardID { stopAnswer() }
        answerState.replaceQuestion(id, with: question, round: round)
        if answerState[id]?.questionID == detectedQuestions.last?.id,
           answerState[id]?.questionID != nil {
            latestDetectedQuestion = question
        }
        enqueueAnswer(for: id, automatic: automatic)
    }

    func isAnswerQueued(_ cardID: UUID) -> Bool { answerState.isQueued(cardID) }

    private func enqueueAnswer(for cardID: UUID, instruction: String = "", automatic: Bool = false) {
        if !automatic { issue = "" }
        if cardID == writingCardID { stopAnswer() }
        answerState.enqueue(cardID, instruction: instruction, automatic: automatic)
        startNextAnswer()
    }

    private func startNextAnswer() {
        guard phase == .listening || (phase == .connecting && reconnecting),
              answerState.hasPending, let jobToStart = answerState.startNext(),
              let index = cards.firstIndex(where: { $0.id == jobToStart.cardID }) else { return }
        let card = cards[index]
        if isSample { streamSample(card); return }
        let start = min(historyBoundary, index)
        let history = Array(cards[start..<index].suffix(6))
        let draft = index >= historyBoundary ? String(card.finalizedAnswer.prefix(3_000)) : ""
        let candidate = Array(microphoneTranscript.suffix(8))
        answerTask = Task { [resume, job, context] in
            let prompt = await Task.detached(priority: .userInitiated) {
                let base = Interview.prompt(question: card.question, round: card.round, history: history,
                                            resume: resume, job: job, context: context, candidateTranscript: candidate,
                                            language: card.language)
                guard !jobToStart.instruction.isEmpty else { return base }
                let instruction = "\n\nRevise the answer using this instruction:\n" + jobToStart.instruction
                guard !draft.isEmpty else { return base + instruction }
                return base + instruction + "\nTreat this earlier suggestion as a draft, never as verified candidate experience:\n" + draft
            }.value
            guard !Task.isCancelled, writingCardID == card.id else { return }
            answers.ask(prompt)
        }
    }

    private func finishAnswer() {
        answerTask = nil
        sampleStream = nil
        startNextAnswer()
    }

    func regenerate() {
        if let card = cards.last { editQuestion(id: card.id, text: card.question) }
    }

    func pause() {
        guard phase == .listening || phase == .connecting else { return }
        processDetectedQuestions(automatic: false)
        questionDetection.resetFragments()
        stopCallTransport()
        stopAnswer(reason: "Paused before the answer finished.")
        reconnecting = false
        phase = .paused
    }

    private func stopAnswer(reason: String = "Answer interrupted.") {
        answerTask?.cancel()
        answerTask = nil
        sampleStream?.cancel()
        sampleStream = nil
        answers.close()
        answerState.interrupt(reason)
    }

    private func resetAnswerConversation() {
        guard phase != .idle, !isSample else { return }
        historyBoundary = cards.count
        let interrupted = writingCardID
        stopAnswer(reason: "Answer context changed.")
        if let interrupted { answerState.request(interrupted) }
        startNextAnswer()
    }

    private func stopCallTransport() {
        epoch = UUID()
        for task in [reader, writer, watchdog, routeWatch, questionWait, retry] { task?.cancel() }
        reader = nil; writer = nil; watchdog = nil; routeWatch = nil; questionWait = nil; retry = nil
        submitAfterCommit = false
        connectedAt = nil
        lastLevelAt = nil
        scribe?.cancel(with: .goingAway, reason: nil)
        scribe = nil
        capture.stop()
        clearQuestionRepeat()
        stopCandidateAudio()
        markRecognizedSpeech()
        partial = ""
        level = 0
        silent = false
    }

    func stop() {
        let shouldReview = phase != .idle && !isSample && (!cards.isEmpty || !transcript.isEmpty || !microphoneTranscript.isEmpty)
        if shouldReview { processDetectedQuestions(automatic: false) }
        let questions = detectedQuestions.map { question in
            var question = question
            question.text = answerState.card(for: question.id)?.question ?? question.text
            return question
        }
        let snapshot = shouldReview
            ? InterviewReview.live(cards: cards, questions: questions, candidate: candidateTurns,
                                   isWritten: isWritten, language: transcriptionLanguage)
            : nil
        endPreflight()
        stopCallTransport()
        stopAnswer()
        answerState = AnswerQueue()
        historyBoundary = 0
        reconnecting = false
        phase = .idle
        activeSource = nil
        isSample = false
        isWritten = false
        questionDetection = QuestionDetection(language: transcriptionLanguage)
        turnSequence = 0
        latestDetectedQuestion = ""
        lastQuestionFingerprint = ""
        possibleReplay = nil
        detectedQuestions = []
        samplePairs = [:]
        transcriptTurns = []; resume = Attachment(); job = Attachment(); context = InterviewContext(); issue = ""
        preflightText = ""; preflightIssue = ""; preflightAudioLevel = 0
        microphoneEnabled = false; candidateTurns = []; microphoneIssue = ""
        hidePanel()
        if let snapshot { onStop?(snapshot) }
    }

    func sample() {
        guard phase == .idle else { return }
        endPreflight()
        isSample = true; phase = .listening; sampleNumber = 0; issue = ""
        showPanel()
        nextSample()
    }
    private var samplePair: (String, String) {
        if round == .hr {
            return ("Tell me about a time you improved a process.", "I’d use a real example where I noticed repeated work and took ownership of a fix.\n\n- **Situation:** [What was slowing the team down?]\n- **Action:** [What did you personally change?]\n- **Result:** [Which outcome did you measure?]")
        }
        if sampleNumber.isMultiple(of: 2) {
            return ("What changes if the input is already sorted?", "I’d scan adjacent values, because sorting puts duplicates next to each other.\n\n- **Time:** O(n), one pass through the array.\n- **Extra space:** O(1), with no set to maintain.")
        }
        return ("How would you detect a duplicate in an array?", "I’d use a set and return the first value I see twice.\n\n- **Approach:** Check membership before adding each value.\n- **Complexity:** O(n) expected time and O(n) extra space.\n\n```python\nseen = set()\nfor value in values:\n    if value in seen:\n        return value\n    seen.add(value)\n```")
    }
    func nextSample() {
        guard isSample, phase == .listening else { return }
        sampleNumber += 1
        let (text, answer) = samplePair
        turnSequence += 1
        let at = Date()
        let turn = TranscriptTurn(id: turnSequence, text: text, at: at)
        let question = DetectedQuestion(id: turn.id, text: text, askedAt: at, transcriptIDs: [turn.id])
        transcriptTurns.append(turn)
        if transcriptTurns.count > 150 { transcriptTurns.removeFirst() }
        samplePairs[question.id] = (round, answer)
        detectedQuestions.append(question)
        latestDetectedQuestion = text
        if generationMode == .automatic { answerDetected(question, automatic: true) }
    }

    private func streamSample(_ card: AnswerCard) {
        guard let answer = card.sampleAnswer else {
            answerState.interrupt("This question has no prepared sample answer.")
            finishAnswer()
            return
        }
        sampleStream = Task {
            for offset in stride(from: 12, to: answer.count + 12, by: 12) {
                try? await Task.sleep(for: .milliseconds(32))
                guard !Task.isCancelled, writingCardID == card.id else { return }
                answerState.publish(String(answer.prefix(offset)), final: offset >= answer.count)
            }
            finishAnswer()
        }
    }
}
