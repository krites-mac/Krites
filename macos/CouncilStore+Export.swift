// Testi ed esportazione.
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
    // MARK: Testi ed esportazione

    static func statusText(_ s: String) -> String { DebateReducer.statusText(s, L) }

    private static let sqlDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    static func date(_ v: Any?) -> Date? { (v as? String).flatMap { sqlDate.date(from: $0) } }

    /// Riga sotto la domanda: "3 round · giudice Claude Sonnet · durata 1 min 34 s".
    func meta(_ d: DebateState) -> String {
        metaItems(d).map(\.text).joined(separator: " · ")
    }

    /// Round, giudice e durata, ciascuno con il simbolo da mostrare nell'intestazione.
    func metaItems(_ d: DebateState) -> [(symbol: String, text: String)] {
        var parts: [(symbol: String, text: String)] = []
        if let r = d.rounds { parts.append(("arrow.triangle.2.circlepath", String.localizedStringWithFormat(L("%d round"), r))) }
        if let j = d.judgeLabel { parts.append(("person.fill.checkmark", String(format: L("giudice %@"), j))) }
        if d.webSearch { parts.append(("globe", L("con ricerca sul web"))) }
        if let s = d.startedAt {
            let end = d.finishedAt ?? (d.isRunning ? Date.now : nil)
            if let end {
                let dur = Self.durationText(end.timeIntervalSince(s))
                parts.append(("clock", String(format: d.isRunning ? L("in corso da %@") : L("durata %@"), dur)))
            }
        }
        return parts
    }

    /// "1 min 34 s", "12 s".
    static func durationText(_ interval: TimeInterval) -> String {
        let secs = max(0, Int(interval))
        return secs >= 60 ? String(format: L("%d min %d s"), secs / 60, secs % 60) : String(format: L("%d s"), secs)
    }

    /// Durata di un turno di seguito concluso ("durata 12 s"); nil se è in corso o manca un estremo.
    static func turnDuration(_ t: DebateState) -> String? {
        guard !t.busy, let s = t.startedAt, let e = t.finishedAt, e >= s else { return nil }
        return String(format: L("durata %@"), durationText(e.timeIntervalSince(s)))
    }

    func exportMarkdown() -> (filename: String, text: String)? {
        guard let d = current else { return nil }
        var out = ["# \(d.displayTitle)", "", "> " + d.question.replacingOccurrences(of: "\n", with: "\n> "), ""]
        if !d.attachments.isEmpty {
            out += ["**" + L("Allegati") + ":** " + d.attachments.map { "\($0.name) (\(charsText($0.chars)))" }.joined(separator: ", "), ""]
        }
        out += ["_\(meta(d))_", ""]
        if let v = d.verdict.map(d.named) {
            out += ["## " + L("Verdetto"), ""]
            if let c = Self.confidenceText(d.confidence) { out += ["_" + c + "_", ""] }
            out += [Self.plainVerdict(v), ""]
        }
        func card(_ c: CardState, _ h: String) {
            out += ["\(h) \(c.title)", ""]
            if let m = c.usedModel, c.replaced != nil { out += ["_" + String(format: L("Ha risposto %@ al posto di %@, che non ha risposto in tempo."), m, c.replaced ?? "") + "_", ""] }
            out.append(c.error.map { "_\($0)_" } ?? (c.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
            out.append("")
        }
        func phases(_ list: [PhaseState], _ h: String) {
            for p in list {
                out += ["\(h) \(p.title)", ""]
                if let n = p.note { out += ["_\(n)_", ""] }
                for c in p.cards { card(c, h + "#") }
            }
        }
        phases(d.phases, "##")
        // Domande di seguito, in ordine: domanda, poi risposta rapida o nuovo giro del consiglio.
        for t in d.turns {
            out += ["---", "", "## " + String(format: L("Domanda di seguito %d"), t.turn), "",
                    "> " + t.question.replacingOccurrences(of: "\n", with: "\n> "), ""]
            if !t.attachments.isEmpty {
                out += ["**" + L("Allegati") + ":** " + t.attachments.map { "\($0.name) (\(charsText($0.chars)))" }.joined(separator: ", "), ""]
            }
            // Prima il risultato (verdetto del turno), poi lo svolgimento.
            if let v = t.verdict.map(t.named) {
                out += ["### " + L("Verdetto"), ""]
                let info = [t.verdictBy.map { String(format: L("Giudice: %@"), $0) }, Self.confidenceText(t.confidence)].compactMap { $0 }
                if !info.isEmpty { out += ["_" + info.joined(separator: " · ") + "_", ""] }
                out += [Self.plainVerdict(v), ""]
            }
            phases(t.phases, "###")
            if let a = t.answer { card(a, "###") }
            if t.answer == nil && t.verdict == nil && !t.isRunning { out += ["_\(t.statusText)_", ""] }
        }
        let slug = d.displayTitle.folding(options: .diacriticInsensitive, locale: .current).lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return ((slug.isEmpty ? L("dibattito") : String(slug.prefix(60))) + ".md", out.joined(separator: "\n"))
    }
}
