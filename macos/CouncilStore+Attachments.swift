// Allegati, stima di chiamate e tempo, testi d'aiuto del composer.
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
    // MARK: Allegati

    /// Allegati e avviso del riquadro indicato (composer o campo della domanda di seguito).
    private func paths(_ t: DraftTarget) -> (items: ReferenceWritableKeyPath<CouncilStore, [AttachmentItem]>,
                                             notice: ReferenceWritableKeyPath<CouncilStore, String?>) {
        t == .composer ? (\.attachments, \.attachmentNotice) : (\.followupAttachments, \.followupNotice)
    }

    /// Aggiunge file come allegati e ne legge il testo in background.
    func addAttachments(_ urls: [URL], to target: DraftTarget = .composer) {
        let (items, notice) = paths(target)
        self[keyPath: notice] = nil
        var skipped: [String] = []
        for url in urls {
            guard self[keyPath: items].count < AttachmentLimits.maxFiles else {
                self[keyPath: notice] = String(format: L("Al massimo %d allegati: gli altri file non sono stati aggiunti."), AttachmentLimits.maxFiles)
                break
            }
            guard let kind = AttachmentReader.kind(of: url) else { skipped.append(url.lastPathComponent); continue }
            let item = AttachmentItem(name: String(url.lastPathComponent.prefix(AttachmentLimits.maxName)), kind: kind)
            self[keyPath: items].append(item)
            load(item.id, items) { try AttachmentReader.read(url, kind: kind) }
        }
        if !skipped.isEmpty, self[keyPath: notice] == nil {
            self[keyPath: notice] = String(format: L("Tipo di file non supportato: %@. Si possono allegare PDF, file di testo e immagini."),
                                           skipped.joined(separator: ", "))
        }
    }

    /// Immagine incollata dagli appunti: se ne riconosce il testo.
    func addPastedImage(_ data: Data, to target: DraftTarget = .composer) {
        let (items, notice) = paths(target)
        self[keyPath: notice] = nil
        guard self[keyPath: items].count < AttachmentLimits.maxFiles else {
            self[keyPath: notice] = String(format: L("Al massimo %d allegati: gli altri file non sono stati aggiunti."), AttachmentLimits.maxFiles)
            return
        }
        let item = AttachmentItem(name: L("Immagine incollata"), kind: .image)
        self[keyPath: items].append(item)
        load(item.id, items) { try AttachmentReader.readImage(data) }
    }

    func removeAttachment(_ id: UUID, from target: DraftTarget = .composer) {
        let (items, notice) = paths(target)
        self[keyPath: items].removeAll { $0.id == id }
        self[keyPath: notice] = nil
    }

    private func load(_ id: UUID, _ items: ReferenceWritableKeyPath<CouncilStore, [AttachmentItem]>,
                      _ read: @escaping @Sendable () throws -> (text: String, imageData: String?)) {
        Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { Result { try read() } }.value
            guard let self, let i = self[keyPath: items].firstIndex(where: { $0.id == id }) else { return }
            switch result {
            case .success(let (text, imageData)):
                self[keyPath: items][i].imageData = imageData
                let cut = AttachmentReader.truncate(text, to: AttachmentLimits.maxChars)
                self[keyPath: items][i].text = cut
                self[keyPath: items][i].truncated = cut.utf16.count < text.utf16.count
            case .failure(let e):
                self[keyPath: items][i].error = e.localizedDescription
            }
        }
    }

    /// Chiamate previste ai modelli (verdetto escluso): una per partecipante a ogni fase.
    var estimatedCalls: Int { orderedSelection.count * (1 + rounds) }

    /// Durata indicativa in secondi dai tempi tipici del motore: ogni fase dura quanto il
    /// partecipante più lento, poi il verdetto. nil senza dati (mai tempi inventati).
    var estimatedSeconds: Double? {
        let times = orderedSelection.compactMap { id in voices.first { $0.id == id }?.avgMs }
        guard let slowest = times.max(), let judge = judgeAvgMs else { return nil }
        return (slowest * Double(1 + rounds) + judge) / 1000
    }

    /// "circa 2 min", "meno di 1 min"; nil senza dati.
    var estimatedTime: String? {
        guard let s = estimatedSeconds else { return nil }
        if s < 60 { return L("meno di 1 min") }
        return String(format: L("circa %d min"), max(1, Int((s / 60).rounded())))
    }

    /// true quando la stima ha senso (motore pronto, almeno due partecipanti).
    var canEstimate: Bool {
        engineReady && voices.contains { !$0.isClaude } && orderedSelection.count >= 2
    }

    var hint: String {
        if !engineReady { return L("Avvio del motore…") }
        if voices.filter({ !$0.isClaude }).isEmpty { return L("Nessuna chiave gratuita configurata: aggiungila nelle Impostazioni (⌘,).") }
        let n = orderedSelection.count
        if n < 2 { return L("Scegli almeno 2 partecipanti cliccandoci sopra.") }
        return String(format: L("Circa %d chiamate ai modelli + 1 verdetto · ↩ per avviare"), estimatedCalls)
    }

    var subtitle: String {
        rounds == 0
            ? String(format: L("I modelli rispondono in parallelo, poi %@ emette il verdetto."), judgeLabel)
            : String.localizedStringWithFormat(L("I modelli rispondono, si criticano a vicenda per %d round, poi %@ emette il verdetto."), rounds, judgeLabel)
    }
}
