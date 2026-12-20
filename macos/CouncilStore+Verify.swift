// Verifica dei punti del verdetto.
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
    // MARK: Verifica dei punti del verdetto

    /// Lo store della finestra, per le viste che non lo ricevono (`DebateResult`).
    static weak var active: CouncilStore?

    /// Prepara nel campo in fondo la domanda sui punti da verificare di `verdict` (testo salvato, con le
    /// lettere), con la ricerca sul web accesa se si può. Non invia: consuma quote, decide l'utente.
    /// Un testo già scritto non si sovrascrive.
    func prepareVerification(of verdict: String) {
        guard let d = current, canFollowUp(d),
              let section = VerifyPoints.section(in: Self.verdictParts(verdict).verdict) else { return }
        followupFocusRequest += 1
        let q = VerifyPoints.question(section, maxLength: AttachmentLimits.maxQuestion, fallback: (
            L("Verifica questi punti del verdetto. Per ciascuno di' se è confermato, smentito o ancora incerto, e perché:"),
            L("Risposta")))
        if !followup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if followup != q.text {
                verificationNotice = L("Il campo contiene già del testo: svuotalo, poi premi di nuovo «Verifica questi punti».")
                followupNotice = verificationNotice
                AccessibilityNotification.Announcement(followupNotice ?? "").post()
            }
            return
        }
        followup = q.text
        followupError = nil
        // Un avviso non nostro (allegati) resta dov'è.
        let ours = followupNotice == verificationNotice
        verificationNotice = q.included < q.total
            ? String(format: L("Punti inseriti: %d su %d. Gli altri superavano il limite di caratteri."), q.included, q.total)
            : q.cut ? L("Il punto superava il limite di caratteri ed è stato accorciato.") : nil
        if ours || verificationNotice != nil { followupNotice = verificationNotice }
        if webSearchAvailable, !followupWebSearch {
            setTemporaryFollowupWebSearch(true)
            followupWebSearchIsTemporary = true
        }
        AccessibilityNotification.Announcement(L("Domanda preparata nel campo in fondo: controllala e inviala.")).post()
    }
}
