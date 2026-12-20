// Streaming SSE del dibattito mostrato, controllo del silenzio, dibattiti seguiti in background.
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
    // MARK: Streaming (Server-Sent Events)

    func stopStream() {
        stream?.cancel()
        stream = nil
        listenSeq += 1
    }

    func listen(_ id: Int) {
        stopStream()
        // Un solo flusso per id: quello nuovo rimanda tutti gli eventi dall'inizio, il watcher non serve più.
        watchers.removeValue(forKey: id)?.cancel()
        lastEventAt = .now
        startStaleCheck(id)
        guard let u = Engine.url(port(), "/api/debates/\(id)/events") else { return }
        let req = Engine.request(u, timeout: 3600)
        let seq = listenSeq
        // Lettura e decodifica fuori dal main actor; gli eventi si applicano sul main thread tramite il
        // run loop (`MainRunLoop`), in ordine: la coda principale può restare ferma per decine di secondi.
        stream = Task.detached { [weak self] in
            try? await SSEEvent.read(req, id: id, label: "listen") { [weak self] e in
                guard let self, self.listenSeq == seq else { return false }
                self.lastEventAt = .now
                self.apply(e.fields, debateId: id)
                return true
            }
            // Flusso finito senza "done" (errore, 404, riavvio): si rilegge lo stato salvato,
            // altrimenti la discussione resterebbe "in corso" per sempre.
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            MainRunLoop.perform { [weak self] in
                guard let self, self.listenSeq == seq, self.current?.id == id, self.current?.busy == true else { return }
                // open() annulla il flusso della discussione mostrata: lo si stacca prima (è già finito).
                self.stream = nil
                Task { await self.open(id) }
            }
        }
    }

    /// Silenzio oltre il quale si rilegge lo stato dal motore.
    static let staleAfter: TimeInterval = 15

    /// Rete di sicurezza: una discussione mostrata "in corso" che non riceve eventi per `staleAfter`
    /// secondi si confronta con `GET /api/debates/:id`. Finita nel motore → si riapre dallo stato
    /// salvato; ancora in corso ma senza flusso → si riapre il flusso.
    private func startStaleCheck(_ id: Int) {
        stopStaleCheck()
        let check = staleSeq
        staleCheck = MainRunLoop.timer(after: 5, repeats: true) { [weak self] in self?.staleTick(id, check) }
    }

    private func stopStaleCheck() {
        staleCheck?.invalidate()
        staleCheck = nil
        staleSeq += 1
        staleProbing = false
    }

    private func staleTick(_ id: Int, _ check: Int) {
        guard check == staleSeq else { return }
        guard let d = current, d.id == id, d.busy else { stopStaleCheck(); return }
        guard !staleProbing, Date.now.timeIntervalSince(lastEventAt) > Self.staleAfter else { return }
        lastEventAt = .now
        staleProbing = true
        // Un'apertura partita nel frattempo (clic su un'altra riga) vince: mai scavalcarla.
        let seq = openSeq, port = port()
        Task.detached { [weak self] in
            let data = try? await Engine.call(port, "GET", "/api/debates/\(id)")
            MainRunLoop.perform { [weak self] in
                guard let self, check == self.staleSeq else { return }
                self.staleProbing = false
                guard let data, self.openSeq == seq, self.current?.id == id, self.current?.busy == true else { return }
                let live = self.json(data)["live"] as? Bool == true
                if !live {
                    Engine.logSSE("\(id) fermo da \(Int(Self.staleAfter)) s ma concluso nel motore: si rilegge")
                    self.stopStaleCheck()
                    Task { await self.open(id) }
                } else if self.stream == nil, self.watchers[id] == nil {
                    Engine.logSSE("\(id) senza flusso: si riapre")
                    self.listen(id)
                }
            }
        }
    }

    /// Chiude il flusso della discussione mostrata; se è ancora in corso la si segue in background,
    /// così cronologia, notifica e badge arrivano anche guardando altro.
    func leaveCurrent() {
        stopStream()
        // Il controllo dei 15 s è della discussione mostrata: lasciato attivo, durante l'apertura di un'altra
        // riga (current resta questa finché non arriva la GET) riaprirebbe `listen` e cancellerebbe il watcher.
        stopStaleCheck()
        resetStreams()
        if let d = current, d.busy { watch(d.id, title: d.displayTitle, turn: d.turns.last(where: \.isRunning)?.turn ?? 0) }
    }

    /// `turn`: turno in corso da attendere (0 = dibattito originale).
    func watch(_ id: Int, title: String, turn: Int = 0) {
        guard watchers[id] == nil, let u = Engine.url(port(), "/api/debates/\(id)/events") else { return }
        watchers[id] = Task { [weak self] in
            var done: [String: Any]?
            // Il flusso può ripetere gli eventi dei turni già conclusi: conta solo la fine dell'ultimo.
            var lastTurn = turn
            // Si decodificano solo le righe che servono (`turn` e `done`): i pezzi di testo si scartano prima.
            try? await SSEEvent.read(Engine.request(u, timeout: 3600), id: id, label: "watch", only: ["turn", "done"]) { s in
                let e = s.fields
                let n = e["turn"] as? Int ?? 0
                if e["type"] as? String == "turn" { lastTurn = max(lastTurn, n) }
                if e["type"] as? String == "done", n >= lastTurn { done = e; return false }
                return true
            }
            guard let self, !Task.isCancelled else { return }
            self.watchers[id] = nil
            if done?["status"] as? String == "done" { self.onVerdictReady?(done?["title"] as? String ?? title) }
            self.onHistoryChanged?()
        }
    }

    /// Discussioni "in corso" nella cronologia che l'app non sta seguendo (avviate via API): le si
    /// segue in background, altrimenti la barra laterale le mostrerebbe in corso fino a una ricarica.
    /// Una volta sola per discussione: se il flusso non c'è più (404) la ricarica della lista
    /// la mostrerebbe ancora in corso e si ripartirebbe in un ciclo.
    func followRunning(_ list: [DebateSummary]) {
        for d in list where d.status == "running" && d.id != current?.id && followed.insert(d.id).inserted {
            watch(d.id, title: d.displayTitle)
        }
    }
}
