// Fasi del dibattito: intestazioni dei round, passi, avanzamento.

import AppKit
import SwiftUI

// MARK: - Fasi del dibattito (intestazioni dei round, passi, avanzamento)

enum StepState: Equatable {
    case done, current, pending, skipped, notRun, stopped
}

struct DebateStep: Identifiable, Equatable {
    let id: String            // initial / critique / revise / final / verdict
    let short: String         // nome breve per la riga dei passi
    let heading: String       // "Round 1 di 3 · Critica incrociata"
    let state: StepState
}

extension CouncilStore {
    static let phaseShortNames = [
        "research": L("Ricerca"),
        "initial": L("Risposte"), "critique": L("Critica"), "revise": L("Revisione"),
        "final": L("Posizione finale"), "verdict": L("Verdetto"),
    ]
    static let phaseNames = [
        "research": L("Ricerca sul web"),
        "initial": L("Risposte iniziali"), "critique": L("Critica incrociata"), "revise": L("Revisione"),
        "final": L("Posizione finale"), "verdict": L("Verdetto"),
    ]
    static let phaseDescriptions = [
        "research": L("Prima del dibattito un modello cerca sul web informazioni aggiornate e le passa a tutti i partecipanti."),
        "initial": L("Ogni modello risponde alla domanda da solo, senza vedere le risposte degli altri."),
        "critique": L("Ogni modello legge le risposte anonime degli altri e ne indica errori e punti deboli."),
        "revise": L("Ogni modello rivede la propria risposta tenendo conto delle critiche ricevute."),
        "final": L("Ogni modello confronta le risposte riviste e dichiara la sua posizione definitiva."),
        "verdict": L("Il giudice legge le posizioni finali e scrive il verdetto."),
    ]

    /// Numero di round del dibattito (0–3).
    func roundCount(_ d: DebateState) -> Int {
        d.rounds ?? max(0, d.phases.filter { $0.id != "initial" && $0.id != "research" }.count)
    }

    /// Intestazione numerata della fase: "Apertura · Risposte iniziali", "Round 2 di 3 · Revisione".
    func phaseHeading(_ id: String, in d: DebateState) -> String {
        let name = Self.phaseNames[id] ?? id
        switch id {
        case "research": return String(format: L("Preparazione · %@"), name)
        case "initial": return String(format: L("Apertura · %@"), name)
        case "verdict": return String(format: L("Chiusura · %@"), name)
        default:
            guard let i = Self.phaseOrder.firstIndex(of: id) else { return name }
            return String(format: L("Round %d di %d · %@"), i, max(roundCount(d), i), name)
        }
    }

    /// Riga sopra il nome della fase: "Apertura", "Round 2 di 3", "Chiusura".
    func phaseEyebrow(_ id: String, in d: DebateState) -> String {
        switch id {
        case "research": return L("Preparazione")
        case "initial": return L("Apertura")
        case "verdict": return L("Chiusura")
        default:
            guard let i = Self.phaseOrder.firstIndex(of: id) else { return "" }
            return String(format: L("Round %d di %d"), i, max(roundCount(d), i))
        }
    }

    /// Stato di una fase già comparsa nel dibattito.
    func phaseState(_ p: PhaseState, in d: DebateState) -> StepState {
        if p.cards.isEmpty && p.note != nil { return .skipped }
        if p.cards.contains(where: \.waiting) { return d.isRunning ? .current : .stopped }
        return .done
    }

    /// Passi del dibattito in ordine: risposte, round previsti, verdetto.
    func steps(_ d: DebateState) -> [DebateStep] {
        let research = d.webSearch || d.phases.contains { $0.id == "research" }
        let ids = (research ? ["research"] : []) + ["initial"] + Array(Self.phaseOrder.dropFirst().prefix(roundCount(d))) + ["verdict"]
        var out: [DebateStep] = []
        for (k, id) in ids.enumerated() {
            let laterStarted = ids[(k + 1)...].contains { later in
                later == "verdict" ? (d.judging || d.verdict != nil) : d.phases.contains { $0.id == later }
            }
            let state: StepState
            if id == "verdict" {
                if d.verdict != nil { state = .done }
                else if d.isRunning { state = d.judging ? .current : .pending }
                else { state = d.status == "done" ? .done : .notRun }
            } else if let p = d.phases.first(where: { $0.id == id }) {
                state = phaseState(p, in: d)
            } else if laterStarted || d.status == "done" {
                state = .skipped
            } else {
                state = d.isRunning ? .pending : .notRun
            }
            out.append(DebateStep(id: id, short: Self.phaseShortNames[id] ?? id,
                                  heading: phaseHeading(id, in: d), state: state))
        }
        return out
    }

    /// Avanzamento complessivo: risposte arrivate (o concluse con errore) su risposte attese, verdetto compreso.
    func progress(_ d: DebateState) -> (done: Int, total: Int, streaming: Int) {
        let active = activeCount(d)
        var done = 0, total = 0, streaming = 0
        for s in steps(d) where s.id != "verdict" {
            if let p = d.phases.first(where: { $0.id == s.id }) {
                total += p.cards.count
                done += p.cards.filter { !$0.waiting }.count
                streaming += p.cards.filter(\.streaming).count
            } else if s.state == .pending {
                total += s.id == "research" ? 1 : active
            }
        }
        total += 1
        if d.verdict != nil { done += 1 }
        return (min(done, total), max(total, 1), streaming)
    }

    /// "3 di 5 risposte"; mentre qualcuno scrive "2 in arrivo · 0 di 5 complete" (con "0 di 5 risposte"
    /// sembrava che non arrivasse nulla mentre le card stavano già scrivendo).
    static func progressCount(done: Int, total: Int, streaming: Int) -> String {
        streaming > 0 ? String(format: L("%d in arrivo · %d di %d complete"), streaming, done, total)
            : String(format: L("%d di %d risposte"), done, total)
    }

    /// Separatore del motore tra verdetto e sintesi del dibattito (`DEBATE_MARKER` in `prompts.ts`).
    static let debateMarker = "<!-- dibattito -->"

    /// Verdetto e sintesi del dibattito (nil nei verdetti senza separatore, es. quelli vecchi).
    static func verdictParts(_ text: String) -> (verdict: String, debate: String?) {
        guard let r = text.range(of: debateMarker) else { return (text, nil) }
        let debate = text[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return (text[..<r.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines), debate.isEmpty ? nil : debate)
    }

    /// Verdetto da copiare o esportare: il separatore diventa un titolo leggibile.
    static func plainVerdict(_ text: String) -> String {
        text.replacingOccurrences(of: debateMarker, with: "---\n\n**" + L("Il dibattito in breve") + "**")
    }

    /// "Affidabilità alta/media/bassa" (nil se il giudice non l'ha indicata).
    static func confidenceText(_ c: String?) -> String? {
        switch c {
        case "alta": return L("Affidabilità alta")
        case "media": return L("Affidabilità media")
        case "bassa": return L("Affidabilità bassa")
        default: return nil
        }
    }

    /// Ultimo valore di una riga macchina ("CAMBIAMENTI: minori", "FIDUCIA: alta") nel testo,
    /// anche con ** intorno o nella forma inglese; restituito in italiano.
    static func machineValue(_ text: String, keys: String, map: [String: String]) -> String? {
        MachineLine.value(text, keys: keys, map: map)
    }

    private static let changeNames = ["nessuno": L("nessun cambiamento"), "minori": L("cambiamenti minori"), "sostanziali": L("cambiamenti sostanziali")]
    private static let trustNames = ["alta": L("fiducia alta"), "media": L("fiducia media"), "bassa": L("fiducia bassa")]

    /// Riassunto di una fase compressa, in una riga: "4 modelli", "A cambiamenti sostanziali, B
    /// nessun cambiamento", "A fiducia alta, B fiducia media". Dalle righe CAMBIAMENTI e FIDUCIA
    /// che i modelli scrivono in fondo alla revisione e alla posizione finale.
    func phaseSummary(_ p: PhaseState, in d: DebateState) -> String? {
        if p.cards.isEmpty { return p.note }
        let answered = p.cards.filter { $0.text != nil }
        let missing = p.cards.count - answered.count
        func letter(_ c: CardState) -> String { d.participants[c.id]?.letter ?? c.title }
        var main: String?
        switch p.id {
        case "research":
            main = answered.first.flatMap { c in c.title.components(separatedBy: " · ").dropFirst().first }
                .map { String(format: L("svolta da %@"), $0) }
        case "revise", "final":
            let isRevise = p.id == "revise"
            let items: [String] = answered.compactMap { c in
                guard let v = c.machineValue, let name = (isRevise ? Self.changeNames : Self.trustNames)[v] else { return nil }
                return "\(letter(c)) \(name)"
            }
            if !items.isEmpty { main = items.joined(separator: ", ") }
        default:
            break
        }
        if main == nil {
            let n = answered.count
            main = p.id == "initial" ? String.localizedStringWithFormat(L("%d modelli"), n)
                : String.localizedStringWithFormat(L("%d risposte"), n)
        }
        var parts = [main!]
        if missing > 0 { parts.append(String(format: L("%d senza risposta"), missing)) }
        return parts.joined(separator: " · ")
    }

    /// Partecipanti ancora in gioco (esclusi quelli che hanno fallito la risposta iniziale).
    func activeCount(_ d: DebateState) -> Int {
        let excluded = Set(d.phases.first { $0.id == "initial" }?.cards.filter { $0.error != nil }.map(\.id) ?? [])
        return d.participants.keys.filter { !excluded.contains($0) }.count
    }
}
