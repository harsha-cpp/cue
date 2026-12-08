import Foundation

struct LocalizedInterviewSpeech {
    private static let punctuation = CharacterSet(charactersIn: " .!?,…¿¡।॥:;")
    private let foldAccents: Bool
    private let filler: SpeechPattern
    private let chatter: SpeechPattern
    private let request: SpeechPattern
    private let shortQuestion: SpeechPattern
    private let unfinished: SpeechPattern
    private let dangling: SpeechPattern
    private let scenario: SpeechPattern
    private let constraint: SpeechPattern
    private let conditional: SpeechPattern
    private let followUp: SpeechPattern
    private let accentedInterrogative: SpeechPattern?

    private init(foldAccents: Bool = true, filler: String, chatter: [String], request: String, shortQuestion: String,
                 unfinished: String, dangling: String, scenario: String, constraint: String, conditional: String, followUp: String,
                 accentedInterrogative: String? = nil) {
        self.foldAccents = foldAccents
        self.filler = SpeechPattern(filler)
        self.chatter = SpeechPattern("^(?:" + chatter.joined(separator: "|") + ")$")
        self.request = SpeechPattern(request)
        self.shortQuestion = SpeechPattern("^(?:" + shortQuestion + ")$")
        self.unfinished = SpeechPattern("^(?:" + unfinished + ")$")
        self.dangling = SpeechPattern(dangling)
        self.scenario = SpeechPattern(scenario)
        self.constraint = SpeechPattern(constraint)
        self.conditional = SpeechPattern(conditional)
        self.followUp = SpeechPattern(followUp)
        self.accentedInterrogative = accentedInterrogative.map(SpeechPattern.init)
    }

    static func rules(for language: TranscriptionLanguage) -> Self? {
        switch language {
        case .english: nil
        case .spanish: spanish
        case .french: french
        case .german: german
        case .hindi: hindi
        }
    }

    func isTrailingConstraint(_ text: String) -> Bool { constraint.matches(words(in: text)) }
    func startsScenario(_ text: String) -> Bool { scenario.matches(words(in: text)) }
    func isFollowUp(_ text: String) -> Bool { followUp.matches(words(in: text)) }

    func classify(_ text: String) -> InterviewSpeech.Kind {
        let normalized = normalize(text)
        let words = filler.removing(from: normalized.trimmingCharacters(in: Self.punctuation))
        guard words.contains(where: \.isLetter) else { return .chatter }
        if chatter.matches(normalized.trimmingCharacters(in: Self.punctuation)) || chatter.matches(words) { return .chatter }

        let marked = normalized.hasSuffix("?") || normalized.hasPrefix("¿")
        if marked && shortQuestion.matches(words) { return .request }
        if unfinished.matches(words) { return .unfinished }

        let nativeWords = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(Self.punctuation))
        let isConditional = conditional.matches(words) && accentedInterrogative?.matches(nativeWords) != true
        let contextual = scenario.matches(words) || constraint.matches(words) || isConditional
        if contextual {
            let clauses = words.split(whereSeparator: { ",;:¿".contains($0) }).dropFirst()
            for clause in clauses {
                let tail = clause.trimmingCharacters(in: Self.punctuation)
                if unfinished.matches(tail) { return .unfinished }
                if request.matches(tail) { return dangling.matches(tail) ? .unfinished : .request }
            }
            if !marked || !isConditional { return .context }
        }

        if marked || request.matches(words) {
            return dangling.matches(words) ? .unfinished : .request
        }
        return .other
    }

    private func words(in text: String) -> String {
        filler.removing(from: normalize(text).trimmingCharacters(in: Self.punctuation))
    }

    private func normalize(_ text: String) -> String {
        let normalized = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Removing accents from Latin text tolerates inconsistent STT spelling.
        // Devanagari vowel marks carry meaning, so Hindi keeps its original marks.
        return foldAccents ? normalized.folding(options: .diacriticInsensitive, locale: nil) : normalized
    }

    private static let spanish = Self(
        filler: #"^(?:(?:bueno|bien|vale|por favor|entonces|a ver)[ ,:]+)+"#,
        chatter: [
            #"(?:hola(?: a todos)?|buen(?:os dias|as tardes|as noches)|muchas gracias|gracias(?: por (?:venir|esperar|tu tiempo|conectarte))?|de acuerdo|perfecto|muy bien|si|no)"#,
            #"(?:como (?:estas|esta|te va)|que tal)(?: hoy)?"#,
            #"(?:(?:me puedes|me puede|puedes|puede|podrias|podria|se puede) )?(?:me )?(?:escuchas?|oyes?|oir|escuchar)(?: bien)?(?: ahora)?"#,
            #"(?:(?:puedes|puede|pueden|podrias|podria|podrian|se) )?(?:ver|ves|ve) (?:mi|la) (?:pantalla|camara|presentacion)(?: bien)?(?: ahora)?"#,
            #"(?:(?:puedes|puede|podrias|podria) )?(?:repite|repetir) (?:eso|la pregunta|lo ultimo)"#,
            #"(?:puedes|puede|podrias|podria) (?:compartir (?:tu|la) pantalla|activar (?:el microfono|la camara)|hablar mas alto)"#
        ],
        request: #"^(?:(?:y )?(?:que|por que|como|cuando|donde|quien|quienes|cual|cuales|cuanto|cuanta|cuantos|cuantas)|(?:podrias?|puedes?|podria usted|podrias tu|te importaria)|(?:explica(?:me)?|explique(?:me)?|describe(?:me)?|describa(?:me)?|compara|compare|disena|disene|escribe|escriba|implementa|implemente|resuelve|resuelva|cuentame|cuentanos|muestrame|demuestra|enumera|analiza|define|calcula|dame)|(?:me gustaria (?:saber|entender|que)|(?:un|otro) (?:ejemplo|enfoque|caso)|empecemos por))\b"#,
        shortQuestion: #"por que|como|cuando|donde|quien|que mas"#,
        unfinished: #"(?:y )?(?:(?:que|como|por que|cuando|donde|cual)(?: (?:es|son|se|puedes|se puede|podrias|harias|funciona|funcionan))?|(?:podrias?|puedes?|podria usted)(?: por favor)?(?: (?:explicar(?:me|nos)?|contar(?:me|nos)?|mostrar(?:me|nos)?|comparar|implementar|disenar|decir(?:me|nos)?|describir)(?: (?:que|como|por que|la|el))?)?|(?:explica(?:me)?|describe(?:me)?|cuentame|compara|disena)(?: (?:que|como|por que|sobre))?)"#,
        dangling: #"\b(?:y|o|pero|porque|para|con|sin|desde|sobre|entre|de|del|en|la|las|el|los|un|una)$"#,
        scenario: #"^(?:dad[oa]s?|supon(?:gamos|iendo|ga|te)|imagina(?:te)?|imagine|considera|considere|en este (?:problema|contexto)|tenemos (?:una?|dos|tres)|tienes (?:una?|dos|tres))\b"#,
        constraint: #"^(?:(?:usa|use|utiliza|utilice|devuelve|devuelva|retorna|retorne) solo|no (?:uses|use|utilices|utilice|puedes usar|puede usar|se permite)|debes? (?:usar|mantener|devolver|evitar|considerar)|sin (?:usar|utilizar|modificar|cambiar)|(?:la entrada|el resultado) debe)\b"#,
        conditional: #"^(?:y )?(?:si|cuando|en caso de)\b"#,
        followUp: #"^(?:y )?(?:por que(?:$| eso\b| elegiste (?:eso|ese|esa)\b)|como asi$|en ese caso\b|que (?:tal si|pasa si|pasaria si|hay de)\b|(?:un|otro) ejemplo\b|podrias? (?:ampliar|detallar|dar un ejemplo)\b)"#,
        accentedInterrogative: #"^(?:y )?cuándo\b"#
    )

    private static let french = Self(
        filler: #"^(?:(?:bon|bien|alors|d'accord|s'il vous plait|s'il te plait)[ ,:]+)+"#,
        chatter: [
            #"(?:bonjour(?: a tous)?|bonsoir|salut|merci(?: beaucoup| d'etre venu| pour votre temps)?|d'accord|tres bien|oui|non|exactement)"#,
            #"(?:comment (?:ca va|allez[- ]vous|vas[- ]tu)|ca va(?: bien)?)"#,
            #"(?:(?:est[- ]ce que )?(?:vous m'entendez|tu m'entends|on m'entend)|m'entendez[- ]vous|m'entends[- ]tu|(?:pouvez[- ]vous|peux[- ]tu) m'entendre)(?: bien)?(?: maintenant)?"#,
            #"(?:(?:est[- ]ce que )?(?:vous voyez|tu vois|on voit)|(?:voyez[- ]vous|vois[- ]tu|pouvez[- ]vous voir|peux[- ]tu voir)) (?:mon|l') ?ecran(?: correctement)?(?: maintenant)?"#,
            #"(?:pouvez[- ]vous|peux[- ]tu) (?:repeter (?:cela|la question)|parler plus fort|partager (?:votre|ton) ecran|activer (?:votre|ton) micro)"#
        ],
        request: #"^(?:(?:et )?(?:comment|pourquoi|quand|quel(?:le)?s?|combien|qui|qu'est[- ]ce|que (?:feriez|fais|faites|pensez|penses|se|va|doit|peut|signifie)|ou (?:avez|est|sont|peut|pourrait|doit|faut|serait|se))|(?:est[- ]ce que|pouvez[- ]vous|pourriez[- ]vous|peux[- ]tu|pourrais[- ]tu)|(?:explique(?:z)?|decris|decrivez|raconte(?:z)?|montre(?:z)?|compare(?:z)?|ecris|ecrivez|implemente(?:z)?|concois|concevez|donne(?:z)?|definis|definissez|analyse(?:z)?|calcule(?:z)?)|(?:j'aimerais (?:savoir|comprendre)|je voudrais (?:savoir|comprendre)|(?:un (?:autre )?|autre )exemple))\b"#,
        shortQuestion: #"pourquoi|comment|quand|ou|qui|quoi d'autre"#,
        unfinished: #"(?:et )?(?:(?:comment|pourquoi|quand|quel(?:le)?s?|combien|qui|que|ou)(?: (?:est|sont|fonctionne|se|peut[- ]on))?|(?:est[- ]ce que (?:vous|tu|on)|pouvez[- ]vous|pourriez[- ]vous|peux[- ]tu|pourrais[- ]tu)(?: (?:m')?(?:expliquer|decrire|comparer|raconter|implementer|montrer|concevoir)(?: (?:comment|pourquoi|le|la))?)?|(?:explique(?:z)?|decris|decrivez|compare(?:z)?|raconte(?:z)?)(?: (?:comment|pourquoi))?)"#,
        dangling: #"\b(?:et|ou|mais|car|avec|sans|pour|sur|dans|de|du|des|le|la|les|au|aux|un|une)$"#,
        scenario: #"^(?:suppos(?:e|ez|ons)|imagin(?:e|ez|ons)|consider(?:e|ez|ons)|etant donne|on dispose|vous disposez|nous avons (?:un|une|deux)|dans (?:ce|cet) (?:scenario|exercice))\b"#,
        constraint: #"^(?:(?:utilise(?:z)?|retourne(?:z)?|renvoie|renvoyez) (?:seulement|uniquement)|ne (?:pas|peux|pouvez|devez|dois)|vous devez|tu dois|sans (?:utiliser|modifier|changer)|(?:l'entree|le resultat) doit)\b"#,
        conditional: #"^(?:et )?(?:si|lorsque|au cas ou)\b"#,
        followUp: #"^(?:et )?(?:pourquoi(?:$| ce choix\b| cela\b)|comment ca$|si\b|dans ce cas\b|(?:un (?:autre )?|autre )exemple\b|(?:pourriez[- ]vous|pouvez[- ]vous) (?:preciser|developper|donner un exemple)\b)"#
    )

    private static let german = Self(
        filler: #"^(?:(?:also|gut|okay|bitte|nun)[ ,:]+)+"#,
        chatter: [
            #"(?:hallo(?: zusammen)?|guten (?:morgen|tag|abend)|danke(?: schon| fur ihre zeit| furs warten)?|vielen dank|genau|alles klar|ja|nein)"#,
            #"(?:wie geht (?:es (?:ihnen|dir)|s)|alles gut)(?: heute)?"#,
            #"(?:(?:konnen sie|konntest du|kannst du|konnt ihr) mich (?:(?:gut|jetzt|noch) )?horen|horen sie mich|horst du mich|hort man mich)(?: gut)?(?: jetzt)?"#,
            #"(?:(?:konnen sie|kannst du) meinen bildschirm sehen|sehen sie meinen bildschirm|siehst du meinen bildschirm)(?: jetzt)?"#,
            #"(?:konnen sie|kannst du) (?:das wiederholen|lauter sprechen|(?:ihren|deinen) bildschirm teilen|(?:ihr|dein) mikrofon einschalten)"#
        ],
        request: #"^(?:(?:und )?(?:wie|was|warum|weshalb|wieso|wann|wo|wer|wieviel|wie viel|welch(?:e|er|es|en|em))|(?:(?:konnen|konnten|wurden|wollen|mochten|haben) sie|(?:kannst|konntest|wurdest|willst|hast) du)|(?:erklare|erklaren sie|beschreibe|beschreiben sie|erzahl|erzahle|erzahlen sie|zeige|zeigen sie|vergleiche|vergleichen sie|schreibe|schreiben sie|implementiere|implementieren sie|entwirf|entwerfen sie|berechne|definiere|nenne|nennen sie)|(?:ich mochte wissen|(?:ein|noch ein) (?:konkretes )?beispiel))\b"#,
        shortQuestion: #"warum|weshalb|wieso|wie|wann|wo|wer|was noch"#,
        unfinished: #"(?:und )?(?:(?:wie|was|warum|weshalb|wieso|wann|wo|wer|welche)(?: (?:ist|sind|kann|wurde|wurden sie|wurdest du|wurde man|funktioniert|funktionieren))?|(?:(?:konnen|konnten|wurden) sie|(?:kannst|konntest|wurdest) du)(?: (?:bitte|mir|uns))*(?: (?:erklaren|beschreiben|vergleichen|implementieren|zeigen|sagen)(?: (?:wie|warum|was))?)?|(?:erklare|erklaren sie|beschreibe|beschreiben sie|vergleiche)(?: (?:wie|warum|was))?)"#,
        dangling: #"\b(?:und|oder|aber|weil|denn|damit|fur|von|das|die|der|eine)$"#,
        scenario: #"^(?:angenommen|gehen wir davon aus|stellen sie sich vor|stell dir vor|wir haben (?:ein|eine|zwei)|sie haben (?:ein|eine|zwei)|gegeben (?:ist|sind)|in diesem (?:szenario|beispiel))\b"#,
        constraint: #"^(?:(?:verwende|verwenden sie|nutze|nutzen sie|gib|geben sie) (?:nur|ausschließlich|ausschliesslich)|(?:sie durfen|du darfst) nicht|(?:sie mussen|du musst)|ohne (?:ein|die|den|das|zusatzlichen)|(?:die eingabe|die ausgabe|das ergebnis) muss)\b"#,
        conditional: #"^(?:und )?(?:wenn|falls)\b"#,
        followUp: #"^(?:und )?(?:(?:warum|wieso|weshalb)(?:$| gerade (?:das|diese|diesen)\b)|wie so$|was ware wenn\b|wenn\b|in diesem fall\b|(?:ein|noch ein) (?:konkretes )?beispiel\b|(?:konnen sie|konnten sie|kannst du) (?:das erlautern|das genauer erklaren|ein beispiel nennen)\b)"#
    )

    private static let hindi = Self(
        foldAccents: false,
        filler: #"^(?:(?:तो|ठीक है|अच्छा|कृपया|ज़रा|जरा)[ ,:]+)+"#,
        chatter: [
            #"(?:नमस्ते(?: सभी को)?|सुप्रभात|धन्यवाद(?: आपका| आने के लिए)?|शुक्रिया|ठीक है|बढ़िया|जी|हाँ|हां|नहीं)"#,
            #"(?:आप कैसे हैं|आप कैसी हैं|कैसे हो|कैसी हो|सब ठीक है)(?: आज)?"#,
            #"(?:(?:क्या )?(?:आपको )?मेरी आवाज(?:़)? (?:(?:ठीक से|साफ़?) )?(?:सुन|सुनाई दे|आ) रही है|(?:क्या )?आप मुझे सुन (?:सकते|सकती|पा रहे|पा रही) हैं)(?: अब| ठीक से)?"#,
            #"(?:(?:क्या )?(?:आपको )?मेरी स्क्रीन (?:दिख रही है|दिखाई दे रही है)|(?:क्या )?आप मेरी स्क्रीन देख (?:सकते|सकती) हैं)(?: अब| ठीक से)?"#,
            #"(?:क्या )?आप(?: अपनी)? (?:स्क्रीन शेयर|माइक चालू|कैमरा चालू) कर (?:सकते|सकती) हैं"#
        ],
        request: #"^(?:क्या|कैसे|क्यों|कब|कहाँ|कहां|कौन(?:सा)?|कितन[ाीे]|किस|बताइए|बताएं|समझाइए|समझाएं|दिखाइए|दीजिए)\b|\b(?:कैसे|क्यों|कहाँ|कहां|किस तरह) (?:करते हैं|होता है|होग[ाीे]|काम करत[ाी] है|[\p{L}\p{M}]+(?:ेंगे|ेंगी|ोगे|ोगी)|[\p{L}\p{M}]+ सकते हैं)\b|\b(?:समझाइए|समझाएं|बताइए|बताएँ|बताएं|कीजिए|करिए|करें|दीजिए|दें|दिखाइए|लिखिए|लिखें|बनाइए|बनाएं|बताओ|समझाओ|करो|दो)(?: (?:ना|न))?$"#,
        shortQuestion: #"क्यों|कैसे|कब|कहाँ|कहां|कौन|और क्या"#,
        unfinished: #"(?:क्या|कैसे|क्यों|कब|कहाँ|कहां|कौन|किस)(?: (?:है|हैं|आप|हम|करते|करेंगे))?|क्या आप(?: (?:मुझे|हमें))? (?:बता|समझा|दिखा) (?:सकते|सकती) हैं(?: कि)?|(?:बताइए|बताएं|समझाइए|समझाएं)(?: (?:कि|कैसे|क्यों))?"#,
        dangling: #"\b(?:और|या|लेकिन|क्योंकि|कि|के लिए|के साथ|के बारे में|के बिना)$"#,
        scenario: #"^(?:मान (?:लीजिए|लें|लो)|कल्पना (?:कीजिए|करें)|सोचिए|आपके पास|हमारे पास|इस (?:सवाल|समस्या|परिदृश्य) में)\b|\b(?:दिए गए हैं|दिया गया है|दी गई है)$"#,
        constraint: #"^(?:केवल|सिर्फ|बिना|ध्यान रखें)\b|\b(?:नहीं (?:बदल सकते|कर सकते|करना है)|ही (?:करें|कीजिए|करना है)|इस्तेमाल मत (?:करें|कीजिए)|का उपयोग (?:न करें|मत कीजिए)|करना (?:होगा|ज़रूरी है|जरूरी है))$"#,
        conditional: #"^(?:और )?(?:अगर|यदि|जब)\b"#,
        followUp: #"^(?:(?:क्यों|कैसे)$|(?:और )?(?:अगर|यदि)\b|(?:ऐसा क्यों|इसका उदाहरण|एक और उदाहरण|इस बारे में|इसे थोड़ा और|आप ऐसा क्यों)\b)"#
    )
}
