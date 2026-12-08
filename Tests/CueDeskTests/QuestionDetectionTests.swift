import XCTest
@testable import CueDesk

final class QuestionDetectionTests: XCTestCase {
    func testInterviewRequestsAndConversationLogistics() {
        let utterances: [(String, InterviewSpeech.Kind)] = [
            ("How did your team decide what to cut?", .request),
            ("Could I get a concrete example of that", .request),
            ("Briefly explain how materialized views work.", .request),
            ("Would a hash index be useful here", .request),
            ("In PostgreSQL could you implement this without a CTE", .request),
            ("Your approach to resolving scope changes.", .request),
            ("Another option instead?", .request),
            ("Why?", .request),
            ("What is", .unfinished),
            ("Tell me about a time when.", .unfinished),
            ("And how would you compare", .unfinished),
            ("How could we use this together and?", .unfinished),
            ("In PostgreSQL, how would you", .unfinished),
            ("In PostgreSQL could you explain", .unfinished),
            ("Given two tables, write", .unfinished),
            ("Use only standard ANSI SQL.", .context),
            ("The results should be ordered by date.", .context),
            ("You cannot change the order of the input.", .context),
            ("When the primary goes offline.", .context),
            ("Thanks for joining us.", .chatter),
            ("Before we get started, can you see my screen now?", .chatter),
            ("Can you hear me okay on your end?", .chatter),
            ("Can you see the slides clearly on your end now?", .chatter),
            ("Shall we give it another minute?", .chatter),
            ("Can I share my screen?", .chatter),
            ("Could you zoom in a little?", .chatter),
            ("Want me to paste that into the chat?", .chatter),
            ("Can you see why this query would count every row?", .request),
            ("Let's start with your background.", .request),
            ("When can you start?", .request),
            ("When are duplicate rows acceptable?", .request),
            ("What is the foreign key for?", .request),
            ("Sort a list of integers without allocating a new list.", .request)
        ]
        for (utterance, expected) in utterances {
            XCTAssertEqual(InterviewSpeech.classify(utterance), expected, utterance)
        }
    }

    func testWaitsForInterruptedQuestionAndKeepsConstraints() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        var detector = QuestionDetection()

        XCTAssertTrue(detector.append("Given two large tables with repeated keys.", at: now))
        XCTAssertNil(detector.takeQuestion(at: now))
        XCTAssertTrue(detector.append("Could you explain", at: now.addingTimeInterval(1)))
        XCTAssertFalse(detector.pendingEndsWithExplicitQuestion)
        XCTAssertNil(detector.takeQuestion(at: now.addingTimeInterval(1.5)))
        XCTAssertTrue(detector.append("which SQL join you would use?", at: now.addingTimeInterval(2)))
        XCTAssertTrue(detector.pendingEndsWithExplicitQuestion)
        XCTAssertTrue(detector.append("Use only standard ANSI SQL.", at: now.addingTimeInterval(2.1)))
        XCTAssertFalse(detector.pendingEndsWithExplicitQuestion)
        XCTAssertEqual(detector.takeQuestion(at: now.addingTimeInterval(2.2)),
                       "Given two large tables with repeated keys. Could you explain which SQL join you would use? Use only standard ANSI SQL.")
    }

    func testKeepsStartOfNextQuestionAcrossSettledBurst() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        var detector = QuestionDetection()

        XCTAssertTrue(detector.append("How does an index work? How would you compare", at: now))
        XCTAssertFalse(detector.pendingEndsWithExplicitQuestion)
        XCTAssertEqual(detector.takeQuestion(at: now), "How does an index work?")
        XCTAssertTrue(detector.append("a covering index with a partial index?", at: now.addingTimeInterval(2)))
        XCTAssertEqual(detector.takeQuestion(at: now.addingTimeInterval(2)),
                       "How would you compare a covering index with a partial index?")
    }

    func testSuppressesImmediateAmendmentWithoutDiscardingLaterRepeat() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        let full = "How would you aggregate orders with duplicate keys?"
        var detector = QuestionDetection()

        XCTAssertTrue(detector.append("How would you aggregate orders", at: now))
        XCTAssertTrue(detector.append(full, at: now.addingTimeInterval(0.2)))
        XCTAssertEqual(detector.takeQuestion(at: now.addingTimeInterval(0.2)), full)
        XCTAssertFalse(detector.append(full, at: now.addingTimeInterval(0.4)))
        XCTAssertTrue(detector.append(full, at: now.addingTimeInterval(2.3)))
        XCTAssertEqual(detector.takeQuestion(at: now.addingTimeInterval(2.3)), full)
    }

    func testTerminalQuestionMetadataIgnoresTrailingLogistics() {
        var detector = QuestionDetection()

        XCTAssertTrue(detector.append("My name is Alex. How would you reduce contention? Please zoom in a little."))
        XCTAssertTrue(detector.pendingEndsWithExplicitQuestion)
        XCTAssertEqual(detector.takeQuestion(), "How would you reduce contention?")

        XCTAssertTrue(detector.append("What does snapshot isolation guarantee? Can you see my screen?"))
        XCTAssertTrue(detector.pendingEndsWithExplicitQuestion)
        XCTAssertEqual(detector.takeQuestion(), "What does snapshot isolation guarantee?")
    }

    func testLateConstraintAmendsItsQuestionAndLeavesLaterScenarioIndependent() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        var detector = QuestionDetection()
        let first = "How do you reverse a list?"
        XCTAssertTrue(detector.append(first, id: 21, at: now))
        XCTAssertEqual(detector.takeChanges(at: now), [
            .question(DetectedQuestion(id: 21, text: first, askedAt: now, transcriptIDs: [21]))
        ])

        XCTAssertTrue(detector.append("Use only constant extra space.", id: 22, at: now.addingTimeInterval(2)))
        XCTAssertTrue(detector.append("Suppose we have an orders table.", id: 23, at: now.addingTimeInterval(3)))
        let nextAt = now.addingTimeInterval(3.5)
        XCTAssertTrue(detector.append("What is a database index?", id: 24, at: nextAt))
        XCTAssertEqual(detector.takeChanges(at: nextAt), [
            .amendment(questionID: 21, text: first + " Use only constant extra space.", transcriptIDs: [21, 22]),
            .question(DetectedQuestion(id: 24, text: "Suppose we have an orders table. What is a database index?",
                                       askedAt: nextAt, transcriptIDs: [23, 24]))
        ])
    }

    func testDetachedConstraintsExpireAndCannotCrossReconnect() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        var detector = QuestionDetection()
        XCTAssertTrue(detector.append("How do you reverse a list?", id: 5, at: now))
        XCTAssertEqual(detector.takeQuestion(at: now), "How do you reverse a list?")
        XCTAssertTrue(detector.append("Use only constant extra space.", id: 6, at: now.addingTimeInterval(6)))
        XCTAssertTrue(detector.takeChanges(at: now.addingTimeInterval(6)).isEmpty)

        let newQuestion = "What is a database index?"
        XCTAssertTrue(detector.append(newQuestion, id: 7, at: now.addingTimeInterval(7)))
        XCTAssertEqual(detector.takeQuestion(at: now.addingTimeInterval(7)), newQuestion)
        XCTAssertTrue(detector.append("Could you walk me through", id: 8, at: now.addingTimeInterval(7.5)))
        detector.resetFragments()
        XCTAssertTrue(detector.append("You must handle duplicates.", id: 9, at: now.addingTimeInterval(8)))
        XCTAssertTrue(detector.append(newQuestion, id: 10, at: now.addingTimeInterval(8.5)))
        XCTAssertEqual(detector.takeChanges(at: now.addingTimeInterval(8.5)), [
            .question(DetectedQuestion(id: 10, text: newQuestion, askedAt: now.addingTimeInterval(8.5),
                                       transcriptIDs: [10]))
        ])
    }

    func testStandaloneConstraintCanIntroduceTheFirstQuestion() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        var detector = QuestionDetection()
        XCTAssertTrue(detector.append("Use only constant extra space.", id: 8, at: now))
        XCTAssertTrue(detector.takeChanges(at: now).isEmpty)
        let questionAt = now.addingTimeInterval(1)
        XCTAssertTrue(detector.append("How would you remove duplicates?", id: 9, at: questionAt))
        XCTAssertEqual(detector.takeChanges(at: questionAt), [
            .question(DetectedQuestion(id: 9, text: "Use only constant extra space. How would you remove duplicates?",
                                       askedAt: questionAt, transcriptIDs: [8, 9]))
        ])
    }

    func testExpandedTranscriptAndIndependentRequestsKeepTheirIDs() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        var detector = QuestionDetection()
        XCTAssertTrue(detector.append("How would you aggregate orders", id: 51, at: now))
        let full = "How would you aggregate orders with duplicate keys?"
        let expandedAt = now.addingTimeInterval(0.2)
        XCTAssertTrue(detector.append(full, id: 52, at: expandedAt))
        let other = "Why does this index slow down writes?"
        let otherAt = now.addingTimeInterval(0.4)
        XCTAssertTrue(detector.append(other, id: 53, at: otherAt))
        XCTAssertEqual(detector.takeChanges(at: otherAt), [
            .question(DetectedQuestion(id: 51, text: full, askedAt: expandedAt, transcriptIDs: [51, 52])),
            .question(DetectedQuestion(id: 53, text: other, askedAt: otherAt, transcriptIDs: [53]))
        ])
    }

    func testLocalizedRequestsAndCallLogistics() {
        let examples: [(TranscriptionLanguage, String, InterviewSpeech.Kind)] = [
            (.spanish, "¿Podrías explicar cómo funciona una caché?", .request),
            (.spanish, "Cuéntame sobre tu último proyecto.", .request),
            (.spanish, "Cuándo puedes empezar", .request),
            (.spanish, "¿Por qué?", .request),
            (.spanish, "¿Me escuchas bien?", .chatter),
            (.spanish, "¿Pueden ver mi pantalla?", .chatter),
            (.spanish, "¿Podrías explicar", .unfinished),
            (.spanish, "Dadas dos tablas de pedidos.", .context),
            (.spanish, "Usa solo memoria constante.", .context),
            (.spanish, "Dadas dos tablas, ¿cómo las combinarías?", .request),
            (.spanish, "Cuando tengamos los datos.", .context),
            (.french, "Pourquoi cet index ralentit les écritures", .request),
            (.french, "Décrivez une situation où vous avez résolu un conflit.", .request),
            (.french, "Comment ?", .request),
            (.french, "Un autre exemple, s’il vous plaît.", .request),
            (.french, "Vous m’entendez bien ?", .chatter),
            (.french, "Est-ce que vous voyez mon écran ?", .chatter),
            (.french, "Pourriez-vous expliquer…", .unfinished),
            (.french, "Supposons qu’on dispose de deux tables.", .context),
            (.french, "Utilisez seulement une mémoire auxiliaire constante.", .context),
            (.french, "Étant donné deux tables, comment feriez-vous la jointure ?", .request),
            (.german, "Wie implementieren Sie einen Cache", .request),
            (.german, "Wie kehren Sie eine Liste um", .request),
            (.german, "Beschreiben Sie einen Konflikt, den Sie gelöst haben.", .request),
            (.german, "Wieso?", .request),
            (.german, "Ein konkretes Beispiel, bitte.", .request),
            (.german, "Können Sie mich jetzt hören?", .chatter),
            (.german, "Können Sie meinen Bildschirm sehen?", .chatter),
            (.german, "Könnten Sie erklären", .unfinished),
            (.german, "Angenommen, es gibt zwei Tabellen.", .context),
            (.german, "Verwenden Sie nur konstanten zusätzlichen Speicher.", .context),
            (.german, "Angenommen, es gibt zwei Tabellen, wie würden Sie sie verknüpfen?", .request),
            (.hindi, "इंडेक्स कैसे काम करता है", .request),
            (.hindi, "अपने पिछले प्रोजेक्ट के बारे में बताइए।", .request),
            (.hindi, "क्यों?", .request),
            (.hindi, "एक और उदाहरण दीजिए ना।", .request),
            (.hindi, "क्या आप मुझे सुन सकते हैं?", .chatter),
            (.hindi, "क्या आपको मेरी आवाज़ साफ़ सुनाई दे रही है?", .chatter),
            (.hindi, "क्या आप मेरी स्क्रीन देख सकते हैं?", .chatter),
            (.hindi, "क्या आप मुझे बता सकते हैं कि", .unfinished),
            (.hindi, "मान लीजिए हमारे पास दो टेबल हैं।", .context),
            (.hindi, "केवल स्थिर अतिरिक्त मेमोरी का उपयोग करें।", .context),
            (.hindi, "मान लीजिए हमारे पास दो टेबल हैं, आप उन्हें कैसे जोड़ेंगे?", .request)
        ]
        for (language, utterance, expected) in examples {
            XCTAssertEqual(InterviewSpeech.classify(utterance, language: language), expected, "\(language.rawValue): \(utterance)")
        }
    }

    func testLocalizedFragmentsContinueTheSameQuestion() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        let examples: [(TranscriptionLanguage, String, String)] = [
            (.spanish, "¿Podrías explicar", "cómo funciona un índice?"),
            (.french, "Pourriez-vous expliquer…", "le fonctionnement d’un index"),
            (.german, "Könnten Sie erklären", "was ein Index macht?"),
            (.hindi, "क्या आप मुझे बता सकते हैं कि", "इंडेक्स कैसे काम करता है?")
        ]
        for (language, first, second) in examples {
            var detector = QuestionDetection(language: language)
            XCTAssertTrue(detector.append(first, id: 1, at: now))
            XCTAssertTrue(detector.takeChanges(at: now).isEmpty, language.rawValue)
            let next = now.addingTimeInterval(1)
            XCTAssertTrue(detector.append(second, id: 2, at: next))
            let text = first.trimmingCharacters(in: CharacterSet(charactersIn: "…,!?।")) + " " + second
            XCTAssertEqual(detector.takeChanges(at: next), [
                .question(DetectedQuestion(id: 2, text: text, askedAt: next, transcriptIDs: [1, 2]))
            ], language.rawValue)
        }
    }

    func testLocalizedConstraintsAmendThePriorTurnWithoutAttachingToNewScenario() {
        let now = Date(timeIntervalSinceReferenceDate: 100)
        let examples: [(TranscriptionLanguage, String, String, String, String)] = [
            (.spanish, "¿Cómo invertirías una lista?", "Usa solo memoria constante.", "Dadas dos tablas.", "¿Cómo las combinas?"),
            (.french, "Comment inverseriez-vous une liste ?", "Utilisez seulement une mémoire constante.", "Supposons qu’on dispose de deux tables.", "Comment les relieriez-vous ?"),
            (.german, "Wie kehren Sie eine Liste um?", "Verwenden Sie nur konstanten Speicher.", "Angenommen, wir haben zwei Tabellen.", "Wie würden Sie sie verknüpfen?"),
            (.hindi, "आप सूची को कैसे उलटेंगे?", "केवल स्थिर अतिरिक्त मेमोरी का उपयोग करें।", "मान लीजिए हमारे पास दो टेबल हैं।", "आप उन्हें कैसे जोड़ेंगे?")
        ]
        for (language, first, constraint, scenario, second) in examples {
            var detector = QuestionDetection(language: language)
            XCTAssertTrue(detector.append(first, id: 1, at: now))
            XCTAssertEqual(detector.takeQuestion(at: now), first, language.rawValue)
            XCTAssertTrue(detector.append(constraint, id: 2, at: now.addingTimeInterval(1)))
            XCTAssertTrue(detector.append(scenario, id: 3, at: now.addingTimeInterval(2)))
            let next = now.addingTimeInterval(3)
            XCTAssertTrue(detector.append(second, id: 4, at: next))
            XCTAssertEqual(detector.takeChanges(at: next), [
                .amendment(questionID: 1, text: first + " " + constraint, transcriptIDs: [1, 2]),
                .question(DetectedQuestion(id: 4, text: scenario + " " + second, askedAt: next, transcriptIDs: [3, 4]))
            ], language.rawValue)
        }
    }

    func testLocalizedSentenceBoundariesIgnoreLeadingChatter() {
        for (language, chatter, question) in [
            (TranscriptionLanguage.spanish, "Muchas gracias.", "¿Cómo modelarías estos datos?"),
            (.hindi, "नमस्ते।", "आप इस समस्या को कैसे हल करेंगे?")
        ] {
            var detector = QuestionDetection(language: language)
            XCTAssertTrue(detector.append(chatter + " " + question))
            XCTAssertTrue(detector.pendingEndsWithExplicitQuestion)
            XCTAssertEqual(detector.takeQuestion(), question)
        }
    }

    func testLocalizedFollowUpsRetainRecentContext() {
        let examples: [(TranscriptionLanguage, String, String)] = [
            (.spanish, "¿Y por qué?", "¿Por qué se produce un interbloqueo?"),
            (.french, "Pourriez-vous préciser ?", "Pourquoi la réplication est-elle asynchrone ?"),
            (.german, "Und wenn das nicht klappt?", "Warum entsteht ein Deadlock?"),
            (.hindi, "इसका उदाहरण दीजिए।", "डेटाबेस इंडेक्स कैसे काम करता है?")
        ]
        for (language, followUp, independent) in examples {
            XCTAssertTrue(language.isContextualFollowUp(followUp), followUp)
            XCTAssertFalse(language.isContextualFollowUp(independent), independent)
        }
    }
}
