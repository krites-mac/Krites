// Consigli salvati e stato del composer (avvio possibile, ricerca sul web).
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
    // MARK: Consigli salvati

    /// Consiglio che coincide con la scelta attuale (spunta nel menu), se ce n'è uno.
    var activePresetID: UUID? {
        presets.first {
            Set($0.selected) == selected && $0.roles == activeRoles && $0.judge == judge && $0.webSearch == webSearch && $0.rounds == rounds
        }?.id
    }

    /// Salva la composizione attuale col nome dato; con lo stesso nome di uno esistente lo sostituisce.
    /// Ritorna false se il nome è vuoto o non c'è nessun partecipante.
    @discardableResult
    func savePreset(named raw: String) -> Bool {
        let name = CouncilPreset.cleanName(raw)
        guard !name.isEmpty, !selected.isEmpty else { return false }
        var p = CouncilPreset(name: name, selected: selected.sorted(), roles: activeRoles, judge: judge, webSearch: webSearch, rounds: rounds)
        if let i = presets.firstIndex(where: { CouncilPreset.sameName($0.name, name) }) {
            p.id = presets[i].id
            presets[i] = p
        } else {
            presets.append(p)
        }
        return true
    }

    /// Rinomina; false se il nome è vuoto o è già di un altro consiglio.
    @discardableResult
    func renamePreset(_ id: UUID, to raw: String) -> Bool {
        let name = CouncilPreset.cleanName(raw)
        guard !name.isEmpty, let i = presets.firstIndex(where: { $0.id == id }),
              !presets.contains(where: { $0.id != id && CouncilPreset.sameName($0.name, name) }) else { return false }
        presets[i].name = name
        return true
    }

    func deletePreset(_ id: UUID) { presets.removeAll { $0.id == id } }

    /// Applica il consiglio. Le voci non disponibili ora si saltano; se non ne resta nessuna non cambia nulla.
    func applyPreset(_ id: UUID) {
        guard let p = presets.first(where: { $0.id == id }) else { return }
        let available = Set(p.selected).filter { v in voices.contains { $0.id == v } }
        guard !available.isEmpty else {
            startError = String(format: L("Nessun modello del consiglio «%@» è disponibile ora."), p.name)
            return
        }
        startError = nil
        selected = available
        roles = p.roles.filter { available.contains($0.key) && ["devil", "checker"].contains($0.value) }
        judge = p.judge == "claude" || voices.contains(where: { $0.id == p.judge }) ? p.judge : "claude"
        webSearch = p.webSearch
        rounds = min(max(p.rounds, 0), 3)
    }

    var orderedSelection: [String] { voices.map(\.id).filter { selected.contains($0) } }

    var canStart: Bool {
        engineReady && !starting && orderedSelection.count >= 2 && !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !questionTooLong && attachmentProblem == nil
    }

    /// Lunghezza della domanda come la conta il motore (unità UTF-16).
    var questionLength: Int { question.utf16.count }
    var questionTooLong: Bool { questionLength > AttachmentLimits.maxQuestion }

    /// Motivo per cui gli allegati impediscono l'avvio (nil se si può partire).
    var attachmentProblem: String? { Self.problem(of: attachments) }

    /// Motivo per cui gli allegati indicati impediscono l'invio (nil se vanno bene).
    static func problem(of items: [AttachmentItem]) -> String? {
        if items.contains(where: \.loading) { return L("Attendi la lettura degli allegati.") }
        if items.contains(where: { $0.error != nil }) { return L("Togli gli allegati che non si possono leggere.") }
        let total = items.reduce(0) { $0 + $1.chars }
        if total > AttachmentLimits.maxTotal {
            return String(format: L("Allegati troppo lunghi: %@ caratteri in tutto, al massimo %@. Togline qualcuno."),
                          formatCount(total), formatCount(AttachmentLimits.maxTotal))
        }
        return nil
    }

    /// Allegati pronti nel formato del motore, con i metadati da mostrare.
    static func payload(_ items: [AttachmentItem]) -> (body: [[String: String]], meta: [AttachmentMeta]) {
        let sent = items.compactMap { a in a.text.map { (a, $0) } }
        // imageData: solo immagini, entro il totale concordato col motore; l'eccesso resta solo testo OCR.
        var imageTotal = 0
        let body: [[String: String]] = sent.map { a, text in
            var d = ["name": a.name, "kind": a.kind.rawValue, "text": text]
            if a.kind == .image, let img = a.imageData, imageTotal + img.utf16.count <= ImageEncoder.maxTotal {
                imageTotal += img.utf16.count
                d["imageData"] = img
            }
            return d
        }
        return (body,
                sent.map { AttachmentMeta(name: $0.0.name, kind: $0.0.kind, chars: $0.0.chars) })
    }

    /// Claude partecipa al dibattito del composer (voce scelta o giudice): solo allora la ricerca la fa
    /// Claude (`findResearcher` nel motore), altrimenti chi indica `viaWithoutClaude`.
    var claudeInComposer: Bool {
        judge == "claude" || voices.contains { $0.isClaude && selected.contains($0.id) }
    }

    /// Chi farebbe la ricerca con le scelte del composer; nil = nessuno.
    var composerResearcher: String? { claudeInComposer ? webSearchVia : webSearchViaWithoutClaude }

    /// Ricerca sul web possibile con le scelte del composer.
    var composerWebSearchAvailable: Bool { composerResearcher != nil }

    /// Ricerca sul web richiesta e possibile: è ciò che si invia al motore.
    var webSearchActive: Bool { webSearch && composerWebSearchAvailable }

    /// Spiegazione dell'interruttore "Cerca sul web".
    var webSearchHelp: String {
        guard webSearchAvailable else {
            return L("Ricerca sul web non disponibile: nessun modello configurato può cercare sul web.")
        }
        guard let via = composerResearcher else { return L("Senza Claude la ricerca sul web non è disponibile: scegli Claude come partecipante o come giudice.") }
        return L("Prima del dibattito un modello cerca sul web informazioni aggiornate e le passa a tutti i partecipanti.")
            + " " + String(format: L("La ricerca la fa %@"), via) + "."
    }

    /// Riga sotto il composer: chi cercherà sul web, o perché non si può.
    /// Solo se l'utente vuole la ricerca (scelta salvata accesa); il tooltip dell'interruttore lo dice sempre.
    var webSearchNote: String? {
        guard webSearch, webSearchAvailable else { return nil }
        // Con Claude scelto ma non disponibile (limite del piano) cerca la riserva: il nome lo dice il motore.
        if claudeInComposer { return composerResearcher.map { String(format: L("La ricerca la fa %@"), $0) + "." } }
        guard let via = webSearchViaWithoutClaude else {
            return L("Senza Claude la ricerca sul web non è disponibile: scegli Claude come partecipante o come giudice.")
        }
        return String(format: L("Senza Claude la ricerca sul web la fa %@."), via)
    }
}
