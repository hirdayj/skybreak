import Foundation

/// Everything that depends on the language spoken, one table per language. A new language is one more entry in `Spoken.all`.
///
/// The stop words, and the marks a speech model invents, are from Freefall (MIT, see THIRD_PARTY.md).
public struct SpokenLanguage: Sendable {
    /// As speech models name it: "en", "nl".
    public let code: String
    public let name: String
    /// Said as a whole, these stop everything.
    let stops: Set<String>
    let yes: Set<String>
    let no: Set<String>
    /// Said around a request. They change nothing.
    let polite: [[String]]
    /// "This", "that", "here": the thing under the pointer.
    let pointing: Set<String>
    /// Verbs that a request begins with. English has its own, longer list in SkybreakPage.
    let requests: Set<String>
    /// Words that nearly always have something after them.
    let openEndings: Set<String>

    init(_ code: String, _ name: String, stops: [String], yes: [String], no: [String], polite: [String] = [], pointing: [String] = [], requests: [String] = [], openEndings: Set<String> = []) {
        self.code = code
        self.name = name
        self.stops = Set(stops.map { TurnTaking.words($0).joined() })
        self.yes = Set(yes.map { TurnTaking.words($0).joined() })
        self.no = Set(no.map { TurnTaking.words($0).joined() })
        self.polite = polite.map(TurnTaking.words)
        self.pointing = Set(pointing.flatMap(TurnTaking.words))
        self.requests = Set(requests.flatMap(TurnTaking.words))
        self.openEndings = openEndings
    }
}

public enum Spoken {
    /// Where the owner's choice is kept: codes, split by commas, or `any`, and then the speech model finds out by itself.
    /// Nothing kept means nobody chose, and that is English. A new name since build 176: under the old one a click on English, which
    /// was ticked already, had switched it off.
    public static let key = "languagesISpeak"
    public static let any = "any"

    // Written without accents where TurnTaking.words takes them off anyway.
    static let english = SpokenLanguage(
        "en", "English",
        stops: ["stop", "stop it", "stop now", "stop that", "cancel", "cancel that", "cancel it", "abort", "halt", "never mind", "nevermind", "freeze"],
        yes: ["yes", "yeah", "yep", "sure", "go ahead", "do it"], no: ["no", "nope", "no thanks", "don't"],
        polite: ["hey", "ok", "okay", "please", "skybreak"], pointing: ["this", "that", "these", "those", "here"],
        openEndings: [
            "and", "or", "but", "then", "because", "so", "if", "when", "while", "with", "to", "for", "from", "of", "at",
            "into", "onto", "about", "the", "a", "an", "my", "your", "their", "his", "her", "our", "is", "are", "um", "uh",
            "umm", "uhh", "er", "hmm", "like", "maybe", "also", "plus", "i", "let's", "i'm", "gonna", "wanna"
        ])
    static let spanish = SpokenLanguage(
        "es", "Spanish", stops: ["para", "pare", "detente", "alto", "cancela", "basta", "parar"],
        yes: ["sí", "claro", "dale", "hazlo", "de acuerdo"], no: ["no", "mejor no", "no gracias"], polite: ["por favor", "porfa", "oye"],
        pointing: ["esto", "esta", "este", "eso", "ese", "aquí"], requests: ["abre", "busca", "escribe", "cierra", "envía", "manda", "haz", "pon", "ve", "muestra", "muéstrame", "lee", "añade", "agrega", "encuentra", "baja", "sube"],
        openEndings: ["y", "o", "pero", "entonces", "porque", "con", "para", "de", "del", "el", "la", "los", "las", "un", "una", "mi", "tu"])

    public static let all: [SpokenLanguage] = [
        english, spanish,
        SpokenLanguage("fr", "French", stops: ["arrête", "arrêtez", "arrête-toi", "arrête ça", "stoppe", "annule", "annuler"],
                       yes: ["oui", "ouais", "d'accord", "vas-y"], no: ["non", "non merci"], polite: ["s'il te plaît", "s'il vous plaît"],
                       pointing: ["ceci", "cela", "ça", "celui-ci", "ici"], requests: ["ouvre", "ouvrez", "cherche", "clique", "écris", "envoie", "ferme", "va", "montre", "lis", "mets", "ajoute", "trouve", "descends", "monte"], openEndings: ["et", "ou", "mais", "puis", "alors", "parce", "que", "si", "quand", "avec", "pour", "de", "du", "des", "le", "la", "les", "un", "une", "mon", "ma", "mes", "au", "aux", "euh"]),
        SpokenLanguage("de", "German", stops: ["stopp", "stop", "abbrechen", "aufhören", "hör auf", "halt"],
                       yes: ["ja", "ja bitte", "mach das", "klar"], no: ["nein", "nein danke", "nicht"], polite: ["bitte"],
                       pointing: ["dies", "diese", "diesen", "dieses", "hier"], requests: ["öffne", "such", "suche", "klick", "klicke", "schreib", "schreibe", "schick", "schicke", "mach", "schließ", "schließe", "geh", "gehe", "zeig", "zeige", "lies", "finde", "scroll", "stell"], openEndings: ["und", "oder", "aber", "dann", "weil", "wenn", "mit", "für", "von", "vom", "zu", "zum", "zur", "der", "die", "das", "den", "dem", "ein", "eine", "einen", "mein", "meine", "meinen", "äh", "ähm"]),
        SpokenLanguage("pt", "Portuguese", stops: ["para", "pare", "cancela", "cancelar", "basta", "parar", "chega"],
                       yes: ["sim", "claro", "pode fazer"], no: ["não", "não obrigado", "não obrigada"], polite: ["por favor"],
                       pointing: ["isto", "isso", "este", "esta", "aqui"], requests: ["abre", "abra", "procura", "procure", "pesquisa", "clica", "clique", "escreve", "escreva", "envia", "envie", "fecha", "feche", "vai", "mostra", "mostre", "leia"], openEndings: ["e", "ou", "mas", "então", "porque", "com", "para", "de", "do", "da", "dos", "das", "o", "a", "os", "as", "um", "uma", "meu", "minha"]),
        SpokenLanguage("it", "Italian", stops: ["fermati", "ferma", "basta", "annulla", "smettila"],
                       yes: ["sì", "certo", "va bene", "fallo"], no: ["no", "no grazie"], polite: ["per favore"],
                       pointing: ["questo", "questa", "quello", "qui"], requests: ["apri", "cerca", "clicca", "scrivi", "invia", "manda", "chiudi", "vai", "mostra", "mostrami", "leggi", "metti", "aggiungi", "trova", "scorri"], openEndings: ["e", "o", "ma", "poi", "perché", "se", "quando", "con", "per", "di", "del", "della", "il", "lo", "la", "i", "gli", "le", "un", "una", "mio", "mia"]),
        SpokenLanguage("nl", "Dutch", stops: ["stop", "stop maar", "stop nu", "stoppen", "hou op", "annuleer", "annuleren", "laat maar"],
                       yes: ["ja", "ja graag", "doe maar", "is goed"], no: ["nee", "nee dank je", "niet doen", "liever niet"], polite: ["alsjeblieft", "alstublieft"],
                       pointing: ["dit", "deze", "hier"], requests: ["open", "zoek", "klik", "typ", "stuur", "schrijf", "maak", "sluit", "ga", "toon", "laat", "lees", "zet", "vind", "voeg", "scroll", "verstuur"], openEndings: ["en", "of", "maar", "dan", "omdat", "als", "met", "voor", "van", "naar", "de", "het", "een", "mijn", "jouw", "bij", "eh", "uhm"]),
        SpokenLanguage("pl", "Polish", stops: ["stop", "stój", "przestań", "anuluj", "zatrzymaj się"], yes: ["tak", "dobrze", "jasne"], no: ["nie", "nie dziękuję"], polite: ["proszę"],
                       requests: ["otwórz", "szukaj", "znajdź", "kliknij", "napisz", "wyślij", "zamknij", "pokaż", "przeczytaj", "dodaj"], openEndings: ["i", "lub", "ale", "potem", "bo", "jeśli", "z", "dla", "do", "od", "na", "w", "o"]),
        SpokenLanguage("el", "Greek", stops: ["σταμάτα", "σταμάτησε", "στοπ", "ακύρωσε", "ακύρωση"], yes: ["ναι", "εντάξει"], no: ["όχι"], polite: ["παρακαλώ"],
                       requests: ["άνοιξε", "ψάξε", "βρες", "κλείσε", "γράψε", "στείλε", "δείξε", "διάβασε"], openEndings: ["και", "ή", "αλλά", "με", "για", "από", "το", "η", "ο", "τα", "την", "τον"]),
        SpokenLanguage("ru", "Russian", stops: ["стоп", "остановись", "хватит", "отмена"], yes: ["да", "давай", "хорошо"], no: ["нет", "не надо"], polite: ["пожалуйста"],
                       requests: ["открой", "найди", "нажми", "напиши", "отправь", "закрой", "покажи", "прочитай", "включи", "добавь"], openEndings: ["и", "или", "но", "потом", "если", "с", "для", "от", "в", "на", "к", "по"]),
        SpokenLanguage("ar", "Arabic", stops: ["توقف", "وقف", "قف", "أوقف", "اوقف", "كفى", "إلغاء", "الغاء", "ألغ", "الغ"], yes: ["نعم", "أجل", "موافق"], no: ["لا", "لا شكرا"], polite: ["من فضلك"],
                       requests: ["افتح", "ابحث", "اضغط", "اكتب", "أرسل", "أغلق", "أظهر", "اقرأ"], openEndings: ["و", "أو", "ثم", "لأن", "إذا", "مع", "من", "إلى", "على", "في"]),
        SpokenLanguage("hi", "Hindi", stops: ["रुको", "बंद करो", "रुक जाओ"], yes: ["हाँ", "हां", "ठीक है"], no: ["नहीं", "मत करो"], polite: ["कृपया"],
                       requests: ["खोलो", "खोजो", "लिखो", "भेजो", "दिखाओ", "पढ़ो"], openEndings: ["और", "या", "लेकिन", "फिर", "अगर", "के", "का", "की", "को", "से", "में"]),
        // No spaces between words, so an ending can't be told from the last "word". The pause decides, as before.
        SpokenLanguage("zh", "Chinese", stops: ["停", "停止", "停下", "别动", "取消"], yes: ["是", "是的", "好", "好的", "可以"], no: ["不", "不要", "不用"], polite: ["请"]),
        SpokenLanguage("ja", "Japanese", stops: ["止めて", "やめて", "ストップ", "止まれ"], yes: ["はい", "うん", "お願いします"], no: ["いいえ", "いや", "だめ"]),
        SpokenLanguage("ko", "Korean", stops: ["멈춰", "그만", "정지"], yes: ["네", "예", "응"], no: ["아니요", "아니", "하지 마"]),
        SpokenLanguage("vi", "Vietnamese", stops: ["dừng lại", "hủy bỏ"], yes: ["vâng", "đồng ý"], no: ["không"], polite: ["làm ơn"],
                       requests: ["mở", "tìm", "đóng", "viết", "gửi"], openEndings: ["và", "hoặc", "nhưng", "với", "cho", "của"])
    ]

    private static let byCode = Dictionary(uniqueKeysWithValues: all.map { ($0.code, $0) })
    private static let allStops = all.reduce(into: Set<String>()) { $0.formUnion($1.stops) }
    private static let allPolite = all.flatMap(\.polite).filter { !$0.isEmpty }

    public static let pointing = all.reduce(into: Set<String>()) { $0.formUnion($1.pointing) }

    /// Verbs that a request begins with, in every language but English.
    public static let requests = all.reduce(into: Set<String>()) { $0.formUnion($1.requests) }

    /// The words without what is said around them: "hey, stop please" is "stop".
    private static func bare(_ text: String) -> [String] {
        var words = TurnTaking.words(text)[...]
        var again = true
        while again {
            again = false
            for phrase in allPolite where words.count > phrase.count {
                if words.prefix(phrase.count).elementsEqual(phrase) { words = words.dropFirst(phrase.count); again = true }
                if words.count > phrase.count, words.suffix(phrase.count).elementsEqual(phrase) { words = words.dropLast(phrase.count); again = true }
            }
        }
        return Array(words)
    }

    /// How often a stop word was said, when nothing else was. Zero when there is anything more.
    private static func stopsSaid(_ text: String) -> Int {
        let said = bare(text).joined()
        guard !said.isEmpty, said.count <= 60 else { return 0 }
        for times in 1...4 where said.count % times == 0 {
            let one = String(said.prefix(said.count / times))
            if allStops.contains(one), String(repeating: one, count: times) == said { return times }
        }
        return 0
    }

    /// Nothing but a stop word, in any language. "Stop the music" is a request.
    public static func isStop(_ text: String) -> Bool { stopsSaid(text) > 0 }

    /// Whether to stop before the sentence is over. A sound without words never does. After a short silence one stop word
    /// is enough. While the voice goes on, "stop" may still become "stop the music", so then it takes "stop, stop".
    public static func stopsEarly(_ text: String, paused: Bool) -> Bool { stopsSaid(text) >= (paused ? 1 : 2) }

    /// Yes or no, when that is all that was said. Nil for anything else, and for a word that means yes in one and no in another.
    /// `speaking`: the owner's languages, or none to look in all of them.
    public static func answer(_ text: String, speaking: [String] = []) -> Bool? {
        let said = bare(text).joined()
        let tables = speaking.isEmpty ? all : speaking.compactMap { byCode[$0] }
        let yes = tables.contains { $0.yes.contains(said) }
        let no = tables.contains { $0.no.contains(said) }
        return yes == no ? nil : yes
    }

    /// English and Spanish always count. The others only when the owner speaks them: "mit" is German, and a school.
    static func openEndings(speaking: [String]) -> Set<String> {
        speaking.reduce(into: english.openEndings.union(spanish.openEndings)) { $0.formUnion(folded[$1] ?? []) }
    }
    private static let folded = byCode.mapValues { Set($0.openEndings.flatMap(TurnTaking.words)) }

    // MARK: The speech model

    /// The one language to name to the speech model. A hint rules every other language out, so there is one only when the
    /// owner speaks one, and only if the model knows it.
    public static func hint(speaking: [String], modelKnows: [String]) -> String? {
        guard speaking.count == 1, let only = speaking.first, modelKnows.contains(only) else { return nil }
        return only
    }

    /// The languages the owner speaks. `saved`: their own choice. Without one, English, whatever the Mac is set to: a second language
    /// there was enough to make the voice model guess for every sentence, and short English ones came out in another.
    public static func speaking(saved: String? = UserDefaults.standard.string(forKey: key)) -> [String] {
        if saved == any { return [] }
        let chosen = codes(saved)
        return chosen.isEmpty ? [english.code] : chosen
    }
    public static func save(_ speaking: [String]) -> String { speaking.isEmpty ? any : speaking.joined(separator: ",") }

    /// One more besides the first, or one less. The first stays, so that no click leaves it guessing.
    public static func also(_ code: String, _ speaking: [String]) -> [String] {
        guard let first = speaking.first else { return [code] }
        if code == first { return speaking }
        return speaking.contains(code) ? speaking.filter { $0 != code } : speaking + [code]
    }

    public static func name(_ code: String) -> String? { byCode[code]?.name }

    /// Told to every model that answers. Nil when any language will do.
    public static func answerLine(_ speaking: [String]) -> String? {
        let names = speaking.compactMap { byCode[$0]?.name }
        guard let last = names.last else { return nil }
        if names.count == 1 { return "They speak \(last). Answer in \(last), also when the page or the screen is in another language, unless they ask for another." }
        return "They speak \(names.dropLast().joined(separator: ", ")) and \(last). Answer in the one they ask in, and never in any other, unless they ask for it."
    }

    /// "nl, en" from the settings, without what isn't a language here.
    public static func codes(_ saved: String?) -> [String] {
        var seen: Set<String> = []
        return (saved ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { byCode[$0] != nil && seen.insert($0).inserted }
    }

    // MARK: Words nobody said

    private struct Marks: @unchecked Sendable { let regex: NSRegularExpression? }
    private static let marks = Marks(regex: try? NSRegularExpression(pattern: #"\[[^\]]*\]|\([^)]*\)|（[^）]*）|［[^］]*］|【[^】]*】|\*[^*]*\*|[♪♫]+"#))
    private static let inMarks: Set<String> = Set([
        "blank", "audio", "silence", "silent", "pause", "noise", "noises", "music", "musical", "playing", "background", "laughs", "laughing", "laughter",
        "cough", "coughs", "coughing", "sneeze", "sneezes", "sigh", "sighs", "sighing", "applause", "clapping", "claps", "beep", "beeps", "static", "gunshot", "gunshots",
        "rustling", "shuffling", "unintelligible", "inaudible", "indistinct", "mumbling", "humming", "singing", "breathing", "typing", "ringing", "barking",
        "no", "speech", "sound", "sounds", "speaking", "foreign", "language",
        "音楽", "雑音", "拍手", "無音", "咳", "笑い"
    ].flatMap(TurnTaking.words))

    /// Without the notes a speech model makes about sounds, such as "[music]" and "(coughs)". Anything else in brackets stays:
    /// "f(x)" and "(2)" were said.
    public static func withoutInvented(_ text: String) -> String {
        guard let regex = marks.regex, text.contains(where: { "[(（［【*♪♫".contains($0) }) else { return text }
        let whole = text as NSString
        var kept = text
        for match in regex.matches(in: text, range: NSRange(location: 0, length: whole.length)).reversed() {
            let words = TurnTaking.words(whole.substring(with: match.range))
            // Empty: notes, or brackets with nothing in them.
            guard words.allSatisfy(inMarks.contains), let range = Range(match.range, in: kept) else { continue }
            kept.replaceSubrange(range, with: " ")
        }
        guard kept != text else { return text }
        let tidy = kept.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        // Only a full stop was left.
        return tidy.contains { $0.isLetter || $0.isNumber } ? tidy : ""
    }
}
