// Apertura di un dibattito, nuova discussione, annullamento, titoli.
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
    // MARK: Apertura, nuova discussione, annullamento

    func open(_ id: Int) async {
        // Riapertura della discussione mostrata: il flusso in corso resta finché non arriva lo stato
        // nuovo. Annullarlo prima lasciava la vista "in corso" per sempre se la lettura falliva.
        if current?.id != id { leaveCurrent() }
        // Due aperture ravvicinate: vale solo l'ultima richiesta, anche se risponde prima l'altra.
        openSeq += 1
        let seq = openSeq
        guard let data = try? await request("GET", "/api/debates/\(id)"), seq == openSeq else { return }
        if current?.id == id { stopStream(); resetStreams() }
        let j = json(data)
        let status = j["status"] as? String ?? "done"
        let live = (j["live"] as? Bool) == true
        let opts = j["options"] as? [String: Any]
        var d = DebateState(id: id, question: j["question"] as? String ?? "", rounds: opts?["rounds"] as? Int,
                            judgeLabel: nil, status: status,
                            statusText: Self.statusText(status), startedAt: Self.date(j["created_at"]),
                            finishedAt: Self.date((j["debate_finished_at"] as? String) ?? (j["finished_at"] as? String)))
        d.title = j["title"] as? String
        d.confidence = j["confidence"] as? String
        d.webSearch = opts?["webSearch"] as? Bool ?? false
        if let o = opts, let jid = o["judge"] as? String {
            d.judgeId = jid
            d.judgeModel = o["claudeModel"] as? String
            d.judgeLabel = judgeLabel(jid, claudeModel: o["claudeModel"] as? String ?? "sonnet")
        }
        let messages = j["messages"] as? [[String: Any]] ?? []
        // Messaggi per turno: 0 = dibattito originale, poi le domande di seguito.
        let byTurn = Dictionary(grouping: messages) { $0["turn"] as? Int ?? 0 }
        let lastTurn = byTurn.keys.max() ?? 0
        if live && lastTurn == 0 {
            readMeta(byTurn[0] ?? [], into: &d)
            // Dibattito in corso: lo stream rimanda tutti gli eventi dall'inizio. Se lo si sta già
            // guardando si tiene quello che c'è (niente contenuto svuotato, lo scorrimento resta dov'è).
            if current?.id != id { switchDraft(to: id); current = d }
            onCurrentChanged?(id)
            listen(id)
            return
        }
        if live, current?.id == id, current?.turns.last?.turn == lastTurn, current?.turns.last?.isRunning == true {
            // Domanda di seguito già mostrata dal vivo: si riprende il flusso senza toccare la vista.
            onCurrentChanged?(id)
            listen(id)
            return
        }
        if lastTurn > 0 {
            // Con domande di seguito lo stato della discussione è quello dell'ultimo turno:
            // il dibattito originale si è concluso (con verdetto) o si era fermato prima.
            d.status = j["verdict"] as? String != nil ? "done" : "cancelled"
            d.statusText = Self.statusText(d.status)
        }
        // Si pubblica una sola volta, a contenuto completo: uno stato intermedio vuoto farebbe
        // tornare in cima la vista del dibattito già aperto (riconnessione, Ricarica).
        if current?.id != id { switchDraft(to: id); current = d }
        onCurrentChanged?(id)
        fill(&d, byTurn[0] ?? [])
        d.verdict = (j["verdict"] as? String).map(reducer.localized)
        if lastTurn > 0 {
            for n in 1...lastTurn {
                guard let msgs = byTurn[n] else { continue }
                var t = reducer.newTurn(d, n: n, question: "", mode: "quick")
                t.participants = d.participants.mapValues { ($0.label, $0.letter, nil) }
                t.startedAt = Self.date(msgs.first?["created_at"])
                // Fine del turno: l'ultimo messaggio salvato (il motore non salva la fine dei turni di seguito).
                t.finishedAt = Self.date(msgs.last?["created_at"])
                t.status = n < lastTurn ? (DebateReducer.hasResult(msgs) ? "done" : "failed") : (live ? "running" : status)
                t.statusText = t.isRunning ? t.statusText : Self.statusText(t.status)
                // Turno in corso: le risposte le rimanda il flusso, dalla cronologia solo domanda e opzioni.
                fill(&t, msgs, onlyHeader: t.isRunning)
                // Senza opzioni salvate il modo si riconosce dalle fasi.
                if t.answer == nil, t.verdict != nil || t.phases.contains(where: { $0.id != "research" }) {
                    t.mode = "council"
                }
                d.turns.append(t)
            }
        }
        current = d
        if live { listen(id) }
    }

    /// Nome del giudice nell'intestazione: "Claude Sonnet" (o solo "Claude" senza modello), altrimenti la voce.
    private func judgeLabel(_ id: String, claudeModel: String?) -> String { reducer.judgeLabel(id, claudeModel: claudeModel) }

    /// Metadati degli allegati salvati (`_attachments`): solo nome, tipo e lunghezza.
    private static func attachmentMetas(_ list: [[String: Any]]) -> [AttachmentMeta] {
        list.compactMap { a in
            guard let name = a["name"] as? String else { return nil }
            return AttachmentMeta(name: name, kind: AttachmentKind(rawValue: a["kind"] as? String ?? "") ?? .text,
                                  chars: a["chars"] as? Int ?? 0)
        }
    }

    /// Partecipanti, opzioni del turno e allegati dai messaggi tecnici (`_meta`, `_attachments`, `_user`).
    private func readMeta(_ msgs: [[String: Any]], into d: inout DebateState) {
        reducer.readMeta(msgs, into: &d, attachments: Self.attachmentMetas)
    }

    /// Riempie un turno (o il dibattito originale) con i messaggi salvati.
    private func fill(_ d: inout DebateState, _ msgs: [[String: Any]], onlyHeader: Bool = false) {
        reducer.fill(&d, msgs, onlyHeader: onlyHeader, attachments: Self.attachmentMetas)
    }

    func newDiscussion() {
        leaveCurrent()
        switchDraft(to: nil)
        openSeq += 1
        current = nil
        startError = nil
        onCurrentChanged?(nil)
    }

    /// Discussione rinominata dalla barra laterale: aggiorna il titolo mostrato.
    func renamed(_ id: Int, title: String) {
        customTitles[id] = title
        if current?.id == id { current?.title = title }
    }

    func deleted(_ id: Int) {
        watchers.removeValue(forKey: id)?.cancel()
        drafts[id] = nil
        customTitles[id] = nil
        guard current?.id == id else { return }
        // Niente da seguire in background: la discussione non esiste più.
        stopStream()
        current = nil
        newDiscussion()
    }

    func cancel() async {
        guard let id = current?.id else { return }
        _ = try? await request("POST", "/api/debates/\(id)/cancel")
    }
}
