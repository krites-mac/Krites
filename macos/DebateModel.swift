// Stato di una discussione mostrata dall'app: dibattito originale, fasi, card delle risposte e turni di seguito.
// Solo Foundation: lo usano lo store, le viste e il riduttore degli eventi (`DebateReducer`), provato da
// tests/swift/run.sh. I testi tradotti (errori, titoli) li aggiungono altrove le estensioni che usano `L`.

import Foundation

struct CardState: Identifiable, Equatable {
    let id: String            // id della voce (o "judge:…")
    var title: String         // es. "Gemini · Risposta B"
    var text: String?
    var error: String?
    var skipped = false       // ha saltato il round ma resta nel dibattito
    var seconds: Double?
    var usedModel: String?
    var replaced: String?
    /// Codice stabile dell'errore (`error_code` del motore); nil nelle discussioni vecchie.
    var errorCode: String?
    /// Streaming: testo arrivato finora mentre il modello scrive (nil quando arriva `text` o `error`).
    /// Resta separato da `text`: per le viste `text != nil` vuol dire risposta conclusa.
    var partial: String?
    /// Streaming: variante che sta scrivendo (può cambiare se riparte una riserva).
    var partialModel: String?
    /// Riga macchina attesa in questa card (revisione e posizione finale): in `text` è già una frase.
    var machineKind: MachineLine.Kind?
    /// Valore letto dalla riga macchina ("minori", "alta"), per il riassunto della fase compressa.
    var machineValue: String?
    var waiting: Bool { text == nil && error == nil }
    /// Parziale da mostrare: senza gli spazi e gli a capo iniziali che alcuni modelli mandano per primi
    /// (lasciavano ~80 pt vuoti in testa alla card); nil finché non arriva testo vero. Come in Claude
    /// desktop, dove il Markdown in arrivo non mostra righe vuote prima del primo carattere.
    var visiblePartial: String? {
        guard var p = partial else { return nil }
        if let machineKind { p = MachineLine.hidingTrailing(p, kind: machineKind) }
        guard let i = p.firstIndex(where: { !$0.isWhitespace }) else { return nil }
        return String(p[i...])
    }
    /// Sta scrivendo: testo in arrivo ma risposta non ancora conclusa.
    var streaming: Bool { waiting && visiblePartial != nil }
}

struct PhaseState: Identifiable, Equatable {
    let id: String            // initial / critique / revise / final
    var title: String
    var note: String?
    var cards: [CardState]
    var startedAt: Date? = nil    // quando è iniziata la fase (solo in diretta): per "In attesa · 12 s"
}

struct DebateState: Equatable {
    let id: Int
    var question: String
    var title: String?
    var displayTitle: String { debateTitle(title, question: question) }
    var rounds: Int?
    var judgeLabel: String?
    /// Il giudice è anche una delle voci (`judgeParticipated` di `start`, `judge: true` in `_meta`).
    var judgeParticipated = false
    var status: String        // running, done, failed, cancelled, interrupted
    var statusText: String
    var startedAt: Date?
    var finishedAt: Date?
    var phases: [PhaseState] = []
    var verdict: String?
    var verdictBy: String?
    /// Giudice che ha davvero scritto il verdetto (`judge_used`, anche una riserva); nil con motori o
    /// discussioni vecchie: allora valgono `verdictBy` e `judgeParticipated` come prima.
    var verdictJudge: JudgeUsed?
    /// Il giudice del verdetto ha anche partecipato: quello vero se noto, altrimenti quello scelto (solo
    /// nel dibattito originale: per i turni il dato c'è solo con `judge_used`).
    var verdictJudgeParticipated: Bool { verdictJudge?.participated ?? (turn == 0 && judgeParticipated) }
    /// Streaming: verdetto mentre il giudice lo scrive (senza righe TITOLO/AFFIDABILITÀ); nil quando
    /// arriva `verdict`. La sintesi del dibattito si sposta in fondo solo nel testo definitivo.
    var verdictDraft: String?
    /// Affidabilità del verdetto secondo il giudice: "alta", "media", "bassa" (nil se manca).
    var confidence: String?
    /// Partecipanti per id: nome, lettera e ruolo scelto dall'utente ("devil", "checker"; nil senza ruolo).
    var participants: [String: (label: String, letter: String, role: String?)] = [:]
    var judging = false       // il giudice sta scrivendo il verdetto
    var attachments: [AttachmentMeta] = []
    var webSearch = false     // richiesta la ricerca sul web prima del dibattito
    /// Giudice della discussione (id della voce o "claude") e modello Claude scelto.
    var judgeId: String?
    var judgeModel: String?
    /// Turno: 0 = dibattito originale; 1, 2, … = domande di seguito nella stessa discussione.
    var turn = 0
    /// Solo turni ≥ 1: "quick" (risponde un modello) o "council" (il consiglio ridiscute).
    var mode: String?
    /// Risposta rapida del turno (modo "quick").
    var answer: CardState?
    /// Domande di seguito (turni ≥ 1), in ordine; solo nella discussione principale.
    var turns: [DebateState] = []
    var isRunning: Bool { status == "running" }
    var isQuick: Bool { mode == "quick" }
    /// Turni ≥ 1: lettera → nome dei membri dei turni precedenti (dibattito originale e consigli rilanciati).
    /// Il motore tiene la stessa lettera alla stessa voce in tutta la discussione, quindi un [C] del verdetto
    /// precedente citato in questo turno è lo stesso membro anche se ora non partecipa.
    var letterNames: [String: String] = [:]
    /// Lettera → nome per i testi di questo turno: prima i partecipanti del turno, poi `letterNames`.
    var names: [String: String] {
        letterNames.merging(Dictionary(participants.values.filter { !$0.letter.isEmpty }.map { ($0.letter, $0.label) },
                                       uniquingKeysWith: { a, _ in a })) { _, own in own }
    }
    /// Verdetto con i nomi dei modelli al posto delle lettere anonime (vedi `VerdictNames`).
    func named(_ verdict: String) -> String { VerdictNames.apply(verdict, names: names) }
    /// true se il motore sta lavorando su questa discussione: dibattito originale o domanda di seguito.
    var busy: Bool { isRunning || turns.contains(where: \.isRunning) }

    static func == (a: DebateState, b: DebateState) -> Bool {
        a.id == b.id && a.status == b.status && a.phases == b.phases && a.verdict == b.verdict
            && a.statusText == b.statusText && a.question == b.question && a.title == b.title && a.finishedAt == b.finishedAt
            && a.judging == b.judging && a.attachments == b.attachments && a.webSearch == b.webSearch
            && a.verdictBy == b.verdictBy && a.verdictJudge == b.verdictJudge && a.verdictDraft == b.verdictDraft && a.confidence == b.confidence && a.turn == b.turn && a.mode == b.mode && a.answer == b.answer && a.turns == b.turns
    }
}

/// Tipo di allegato (simbolo ed etichette in `Attachments.swift`).
enum AttachmentKind: String {
    case pdf, text, image
}

/// Allegato di una discussione salvata: solo i metadati (il testo resta al motore).
struct AttachmentMeta: Equatable {
    let name: String
    let kind: AttachmentKind
    let chars: Int
}

/// Consiglio salvato: composizione del composer con un nome ("Fatti verificati"). Si salva in UserDefaults
/// (`council.presets`, JSON); l'id è un UUID così rinominare non cambia l'identità.
struct CouncilPreset: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// Id delle voci partecipanti, in ordine alfabetico (confronto stabile).
    var selected: [String]
    /// Ruoli speciali per voce (`devil`, `checker`), solo delle voci partecipanti.
    var roles: [String: String]
    var judge: String
    var webSearch: Bool
    var rounds: Int

    static let maxNameLength = 40

    /// Nome ripulito: spazi e a capo ai margini tolti, interni ridotti a uno spazio; vuoto se non valido.
    static func cleanName(_ s: String) -> String {
        let t = s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(t.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces)
    }

    /// Stesso nome senza distinguere maiuscole e accenti: due consigli non possono chiamarsi uguale.
    static func sameName(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
    }

    /// Consiglio, diverso da `except`, che ha già questo nome (ripulito); nil se il nome è libero o vuoto.
    static func named(_ raw: String, in presets: [CouncilPreset], except id: UUID? = nil) -> CouncilPreset? {
        let name = cleanName(raw)
        guard !name.isEmpty else { return nil }
        return presets.first { $0.id != id && sameName($0.name, name) }
    }

    /// Elenco da UserDefaults: dati illeggibili → vuoto (mai un'eccezione); voci con nome vuoto scartate.
    static func decode(_ data: Data?) -> [CouncilPreset] {
        guard let data, let list = try? JSONDecoder().decode([CouncilPreset].self, from: data) else { return [] }
        return list.filter { !cleanName($0.name).isEmpty }
    }

    static func encode(_ list: [CouncilPreset]) -> Data? { try? JSONEncoder().encode(list) }
}
