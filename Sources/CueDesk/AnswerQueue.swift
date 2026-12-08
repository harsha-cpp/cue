import Foundation

struct AnswerQueue {
    struct Job {
        let cardID: UUID
        let instruction: String
        var automatic: Bool
    }

    private(set) var cards: [AnswerCard] = []
    private(set) var active: Job?
    private var pending: [Job] = []
    private var interrupted: [UUID: Job] = [:]

    var hasPending: Bool { active == nil && !pending.isEmpty }

    subscript(id: UUID) -> AnswerCard? { cards.first { $0.id == id } }

    func card(for questionID: Int) -> AnswerCard? {
        cards.first { $0.questionID == questionID }
    }

    func isQueued(_ id: UUID) -> Bool { pending.contains { $0.cardID == id } }

    mutating func add(_ card: AnswerCard, automatic: Bool) {
        cards.append(card)
        enqueue(card.id, automatic: automatic)
    }

    mutating func enqueue(_ id: UUID, instruction: String = "", automatic: Bool = false) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        pending.removeAll { $0.cardID == id }
        interrupted.removeValue(forKey: id)
        cards[index].status = .queued
        insert(Job(cardID: id, instruction: instruction, automatic: automatic))
    }

    @discardableResult
    mutating func request(_ id: UUID) -> Bool {
        if let index = pending.firstIndex(where: { $0.cardID == id }) {
            guard pending[index].automatic else { return false }
            var job = pending.remove(at: index)
            job.automatic = false
            insert(job)
            return true
        }
        if let job = interrupted[id] {
            enqueue(id, instruction: job.instruction)
            return true
        }
        return false
    }

    mutating func replaceQuestion(_ id: UUID, with question: String, round: Round) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        if cards[index].question != question || cards[index].round != round {
            cards[index].question = question
            cards[index].round = round
            cards[index].answer = ""
            cards[index].finalizedAnswer = ""
        }
    }

    mutating func startNext() -> Job? {
        guard active == nil, let job = pending.first,
              let index = cards.firstIndex(where: { $0.id == job.cardID }) else { return nil }
        pending.removeFirst()
        active = job
        cards[index].status = .streaming
        return job
    }

    mutating func publish(_ text: String, final: Bool) {
        guard let job = active, let index = cards.firstIndex(where: { $0.id == job.cardID }) else { return }
        cards[index].answer = text.isEmpty ? cards[index].finalizedAnswer : text
        if final {
            cards[index].finalizedAnswer = text
            cards[index].status = .complete
            active = nil
        }
    }

    mutating func interrupt(_ reason: String) {
        guard let job = active, let index = cards.firstIndex(where: { $0.id == job.cardID }) else { return }
        if !cards[index].finalizedAnswer.isEmpty {
            cards[index].answer = cards[index].finalizedAnswer
        }
        cards[index].status = .interrupted(reason)
        interrupted[job.cardID] = job
        active = nil
    }

    private mutating func insert(_ job: Job) {
        let index = job.automatic ? nil : pending.firstIndex(where: \.automatic)
        pending.insert(job, at: index ?? pending.endIndex)
    }
}
