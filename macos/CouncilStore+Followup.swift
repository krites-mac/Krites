// Domanda di seguito (chat continua dopo il verdetto).
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
    // MARK: Domanda di seguito (chat continua dopo il verdetto)

    /// Mette da parte la bozza della discussione mostrata e carica quella di `id`.
    func switchDraft(to id: Int?) {
        if let old = current?.id {
            let ready = followupAttachments.filter { !$0.loading }
            drafts[old] = followup.isEmpty && ready.isEmpty ? nil : (followup, ready)
        }
        // La ricerca accesa da "Verifica questi punti" vale solo per quella bozza: cambiando discussione torna
        // alla preferenza salvata (altrimenti resterebbe accesa per la bozza di un'altra discussione).
        if followupWebSearchIsTemporary {
            followupWebSearchIsTemporary = false
            setTemporaryFollowupWebSearch(defaults.bool(forKey: "council.followupWebSearch"))
        }
        let next = id.flatMap { drafts[$0] }
        followup = next?.text ?? ""
        followupAttachments = next?.attachments ?? []
        followupNotice = nil
        followupError = nil
    }

    /// Si può continuare la discussione: dibattito originale concluso con un verdetto o almeno una risposta.
    func canFollowUp(_ d: DebateState) -> Bool {
        !d.isRunning && (d.verdict != nil || d.phases.contains { p in p.id != "research" && p.cards.contains { $0.text != nil } })
    }

    var followupLength: Int { followup.utf16.count }
    var followupTooLong: Bool { followupLength > AttachmentLimits.maxQuestion }
    var followupAttachmentProblem: String? { Self.problem(of: followupAttachments) }
    var followupWebSearchActive: Bool { followupWebSearch && webSearchAvailable }

    /// Partecipanti del dibattito originale ancora disponibili, per rilanciare il consiglio.
    func councilModels(_ d: DebateState) -> [String] {
        d.participants.keys.sorted { (d.participants[$0]?.letter ?? "") < (d.participants[$1]?.letter ?? "") }
            .filter { id in voices.contains { $0.id == id } }
    }

    /// Giudice della discussione, se ancora disponibile; altrimenti Claude.
    func discussionJudge(_ d: DebateState) -> (id: String, claudeModel: String, label: String) {
        let jid = d.judgeId ?? judge
        if jid != "claude", let v = voices.first(where: { $0.id == jid }) { return (v.id, claudeModel, v.label) }
        let m = jid == "claude" ? (d.judgeModel ?? claudeModel) : claudeModel
        return ("claude", m, "Claude \(m.capitalized)")
    }

    /// Chi dà la risposta rapida: scelta dell'utente o, in mancanza, il giudice della discussione.
    func quickResponder(_ d: DebateState) -> (id: String, claudeModel: String, label: String) {
        if responder.hasPrefix("claude:") {
            let m = String(responder.dropFirst(7))
            if claudeModels.contains(m) { return ("claude", m, "Claude \(m.capitalized)") }
        } else if responder.hasPrefix("voice:"), let v = voices.first(where: { $0.id == String(responder.dropFirst(6)) }) {
            return (v.id, claudeModel, v.label)
        }
        return discussionJudge(d)
    }

    /// Motivo per cui non si può inviare la domanda di seguito (nil se si può, o se manca solo il testo).
    func followupProblem(_ d: DebateState) -> String? {
        if followupTooLong {
            return String(format: L("La domanda supera il limite di %@ caratteri: accorciala per inviarla."), formatCount(AttachmentLimits.maxQuestion))
        }
        if let p = followupAttachmentProblem { return p }
        if followupMode == "council" && councilModels(d).count < 2 {
            return L("Per rilanciare il consiglio servono almeno 2 partecipanti della discussione ancora disponibili.")
        }
        return nil
    }

    var canSendFollowup: Bool {
        guard let d = current, engineReady, !sendingFollowup, !d.busy, canFollowUp(d), followupProblem(d) == nil else { return false }
        return !followup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Invia la domanda di seguito: risposta rapida di un modello o nuovo giro del consiglio.
    func sendFollowup() async {
        guard canSendFollowup, let d = current else { return }
        let q = followup.trimmingCharacters(in: .whitespacesAndNewlines)
        let council = followupMode == "council"
        sendingFollowup = true
        followupError = nil
        defer { sendingFollowup = false }
        let who = quickResponder(d), judgeOf = discussionJudge(d)
        let rounds = d.rounds ?? self.rounds
        var body: [String: Any] = ["question": q, "mode": council ? "council" : "quick"]
        if council {
            body["models"] = councilModels(d)
            body["rounds"] = rounds
            body["judge"] = judgeOf.id
            body["claudeModel"] = judgeOf.claudeModel
            // Ruoli: senza `roles` il motore riusa quelli dell'ultimo dibattito con round (una sola fonte).
        } else {
            body["responder"] = who.id
            body["claudeModel"] = who.claudeModel
        }
        let sent = Self.payload(followupAttachments)
        if !sent.body.isEmpty { body["attachments"] = sent.body }
        let web = followupWebSearchActive
        if web { body["webSearch"] = true }
        do {
            let data = try await request("POST", "/api/debates/\(d.id)/followups", body: body)
            guard let n = json(data)["turn"] as? Int else { throw URLError(.badServerResponse) }
            onHistoryChanged?()
            // Nel frattempo è stata aperta un'altra discussione: la bozza inviata era stata messa da
            // parte e il campo mostra quella dell'altra; questa si segue in background.
            guard var cur = current, cur.id == d.id else { drafts[d.id] = nil; watch(d.id, title: d.displayTitle, turn: n); return }
            followup = ""
            followupAttachments = []
            followupNotice = nil
            if !cur.turns.contains(where: { $0.turn == n }) {
                var t = reducer.newTurn(cur, n: n, question: q, mode: council ? "council" : "quick")
                t.attachments = sent.meta
                t.webSearch = web
                if council {
                    t.rounds = rounds
                    t.judgeLabel = judgeOf.label
                } else {
                    t.answer = CardState(id: who.id, title: String(format: L("Risposta rapida · %@"), who.label))
                }
                cur.turns.append(t)
                cur.turns.sort { $0.turn < $1.turn }
                current = cur
            }
            listen(d.id)
        } catch {
            let e = error as NSError
            if e.domain == "council", e.code == 409 {
                followupError = L("La discussione è ancora in corso: attendi che finisca, poi riprova.")
                if current?.id == d.id { await open(d.id) }
            } else {
                followupError = String(format: L("Domanda non inviata: %@"), error.localizedDescription)
            }
        }
    }
}
