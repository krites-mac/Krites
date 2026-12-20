// Streaming del testo: pezzi accumulati e applicazione degli eventi.
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
    // MARK: Streaming del testo

    /// Ritmo massimo con cui i pezzi arrivati aggiornano la vista (il Markdown si ricalcola a ogni
    /// aggiornamento): come Claude, che non ridisegna a ogni pezzo ma a intervalli.
    static let deltaFlushInterval: TimeInterval = 0.08

    /// Un pezzo (`delta`): si accumula subito, la vista si aggiorna al più ogni `deltaFlushInterval`.
    private func bufferDelta(_ e: [String: Any], debateId: Int) {
        let merged = streamTexts.merge(e, debateId: debateId)
        pendingDeltas[merged.key] = (debateId, merged.event)
        guard flushTimer == nil else { return }
        flushTimer = MainRunLoop.timer(after: Self.deltaFlushInterval) { [weak self] in
            guard let self else { return }
            self.flushTimer = nil
            let batch = self.pendingDeltas
            self.pendingDeltas = [:]
            for (_, p) in batch { self.apply(p.event, debateId: p.debateId, flushing: true) }
        }
    }

    /// Messaggio concluso (o fallito): il testo in corso non serve più e nessun pezzo in coda deve arrivare dopo.
    private func dropStream(_ e: [String: Any], debateId: Int) {
        pendingDeltas[streamTexts.drop(e, debateId: debateId)] = nil
    }

    /// Discussione lasciata o finita: via tutti i pezzi in corso.
    func resetStreams() {
        flushTimer?.invalidate()
        flushTimer = nil
        streamTexts.removeAll()
        pendingDeltas = [:]
    }

    /// true se un dibattito è in corso, mostrato o in background.
    var hasRunning: Bool { current?.busy == true || !watchers.isEmpty }

    func apply(_ e: [String: Any], debateId: Int, flushing: Bool = false) {
        guard let type = e["type"] as? String else { return }
        if type == "delta" && !flushing { bufferDelta(e, debateId: debateId); return }
        if type == "message" || type == "error" { dropStream(e, debateId: debateId) }
        guard var d = current, d.id == debateId else { return }
        let out = reducer.apply(e, to: &d, customTitle: customTitles[d.id])
        guard out.applied else { return }
        if out.finished {
            if let t = out.verdictReady { onVerdictReady?(t) }
            onHistoryChanged?()
        }
        current = d
    }

    static func sortIndex(_ phase: String) -> Int { DebateReducer.sortIndex(phase) }
}
