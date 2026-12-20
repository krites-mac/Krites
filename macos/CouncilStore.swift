// Stato dell'interfaccia nativa: opzioni del consiglio, dibattito corrente (in diretta via SSE),
// apertura di dibattiti passati, annullamento ed esportazione. Parla solo con il motore locale.

import AppKit
import SwiftUI

// MARK: - Dati

struct VoiceInfo: Identifiable, Equatable {
    let id: String
    let label: String
    let provider: String      // "abbonamento" per Claude
    let model: String
    let available: Bool
    let health: HealthDTO?
    /// Tempo tipico di risposta (mediana delle ultime risposte riuscite, ms); nil senza dati.
    var avgMs: Double? = nil
    var isClaude: Bool { id == "claude" }
    /// Problema da segnalare con "!" sul pulsante (nil se tutto ok).
    var problem: String? {
        guard let h = health else { return nil }
        switch h.status {
        case "down": return L("Non risponde") + (h.noteText.map { " — \($0)" } ?? "")
        case "busy": return L("Sovraccarico, riproverà") + (h.noteText.map { " — \($0)" } ?? "")
        default: return nil
        }
    }
}

/// Testi tradotti di una card (gli stati stanno in `DebateModel.swift`, solo Foundation).
extension CardState {
    /// Errore da mostrare: tradotto con l'azione da fare se il codice è noto, altrimenti il testo del motore.
    var errorText: String? { error.map { ErrorText.text(code: errorCode, raw: $0) } }
    /// Azione suggerita per l'errore (nil se il codice non è noto).
    var errorAction: String? { error == nil ? nil : ErrorText.info(errorCode)?.action }
}

/// Dove vanno gli allegati: composer (nuova discussione) o campo in fondo alla discussione.
enum DraftTarget { case composer, followup }

// MARK: - Store

@MainActor
@Observable
final class CouncilStore {
    // Opzioni del consiglio
    var voices: [VoiceInfo] = []
    // Ogni preferenza si salva da sola, e solo per scelta dell'utente (non durante `syncing`).
    var selected: Set<String> = [] { didSet { persistSelected() } }
    var rounds = 3 { didSet { persist(rounds, "council.rounds") } }
    var judge = "claude" { didSet { persist(judge, "council.judge") } }
    var claudeModel = "sonnet" { didSet { persist(claudeModel, "council.claudeModel") } }
    var webSearch = false { didSet { persist(webSearch, "council.webSearch") } }
    /// Ricerca sul web possibile (`GET /api/models` → `webSearch`) e chi la farebbe.
    var webSearchAvailable = false
    var webSearchVia: String?
    /// Chi cercherebbe quando Claude non è né voce né giudice (`viaWithoutClaude`); nil = nessuno.
    var webSearchViaWithoutClaude: String?
    /// Tempo tipico del verdetto (ms, `GET /api/models` → `judgeAvgMs`); nil senza dati.
    var judgeAvgMs: Double?
    /// true mentre si allineano le scelte ai modelli disponibili: un modello che all'avvio
    /// non risponde ancora sparisce dalla scelta mostrata, ma non da quella salvata.
    @ObservationIgnored var syncing = false
    /// Voci predefinite del motore: la scelta iniziale quando l'utente non ne ha ancora salvata una.
    @ObservationIgnored var defaultIds: [String] = []
    var claudeModels = ["sonnet", "opus", "haiku"]
    var lockedCount = 0          // voci configurate ma senza chiave API
    var checking = false
    var question = ""
    var startError: String?
    var starting = false
    /// File allegati alla prossima domanda e ultimo avviso sugli allegati (limite, file non supportato).
    var attachments: [AttachmentItem] = []
    var attachmentNotice: String?

    // Domanda di seguito: campo fisso in fondo alla discussione (stile chat di Claude).
    var followup = "" {
        // L'avviso sulla domanda preparata non serve più a campo svuotato (inviato o cancellato).
        didSet {
            if followup.isEmpty, followupNotice != nil, followupNotice == verificationNotice { followupNotice = nil }
            if followup.isEmpty, followupWebSearchIsTemporary {
                followupWebSearchIsTemporary = false
                setTemporaryFollowupWebSearch(defaults.bool(forKey: "council.followupWebSearch"))
            }
        }
    }
    @ObservationIgnored var verificationNotice: String?
    var followupAttachments: [AttachmentItem] = []
    var followupNotice: String?
    var followupError: String?
    /// Cresce quando un'azione prepara la domanda di seguito: il campo in fondo deve prendere il fuoco.
    var followupFocusRequest = 0
    var sendingFollowup = false
    /// "quick" (risposta rapida di un modello) o "council" (rilancia il consiglio).
    var followupMode = "quick" { didSet { persist(followupMode, "council.followupMode") } }
    /// Chi dà la risposta rapida: "" = giudice della discussione, "claude:<modello>" o "voice:<id>".
    var responder = "" { didSet { persist(responder, "council.responder") } }
    var followupWebSearch = false {
        didSet {
            if applyingTemporaryWebSearch { return }
            followupWebSearchIsTemporary = false   // scelta dell'utente: vale e si salva
            persist(followupWebSearch, "council.followupWebSearch")
        }
    }
    /// "Verifica questi punti" accende la ricerca solo per quella domanda: l'interruttore resta acceso
    /// finché il campo non si svuota (invio o cancellazione), poi torna alla preferenza salvata.
    @ObservationIgnored var followupWebSearchIsTemporary = false
    @ObservationIgnored private var applyingTemporaryWebSearch = false
    func setTemporaryFollowupWebSearch(_ on: Bool) {
        applyingTemporaryWebSearch = true
        followupWebSearch = on
        applyingTemporaryWebSearch = false
    }

    // Dibattito mostrato (nil = composer)
    var current: DebateState?
    var engineReady = false

    let port: () -> Int
    @ObservationIgnored var onHistoryChanged: (() -> Void)?
    @ObservationIgnored var onCurrentChanged: ((Int?) -> Void)?
    @ObservationIgnored var onVerdictReady: ((_ question: String) -> Void)?

    /// Round aperti/chiusi scelti dall'utente, per dibattito (restano finché l'app è aperta).
    @ObservationIgnored var expandedPhases: [Int: [String: Bool]] = [:]

    @ObservationIgnored var stream: Task<Void, Never>?
    /// Dibattiti in corso non più mostrati: se ne attende la fine in background.
    @ObservationIgnored var watchers: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored var openSeq = 0
    @ObservationIgnored var healthPoll: Task<Void, Never>?
    @ObservationIgnored var loadedPrefs = false
    let defaults = UserDefaults.standard

    /// Fasi dei round: la posizione è il numero del round (0 = risposte iniziali).
    static let phaseOrder = DebateReducer.phaseOrder
    /// Ordine di visualizzazione: la ricerca sul web precede le risposte.
    static let phaseSort = DebateReducer.phaseSort
    static let phaseTitles = DebateReducer.phaseTitles(L)
    static let roundsTitles = [3: L("Approfondita — 3 round"), 2: L("Standard — 2 round"), 1: L("1 round — solo critica"), 0: L("Rapida — solo risposte e verdetto")]
    /// Nome breve del preset per l'etichetta del menu Round.
    static func roundsLabel(_ r: Int) -> String {
        switch r {
        case 0: return L("Rapida")
        case 2: return L("Standard")
        case 3: return L("Approfondita")
        default: return String.localizedStringWithFormat(L("%d round"), r)
        }
    }

    init(port: @escaping () -> Int) {
        self.port = port
        Self.active = self
    }

    // MARK: HTTP

    func request(_ method: String, _ path: String, body: Any? = nil) async throws -> Data {
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        return try await Engine.call(port(), method, path, body: data, timeout: 30)
    }

    func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    // MARK: Stato delle estensioni
    // Le estensioni (CouncilStore+*.swift) non possono avere proprietà memorizzate: stanno qui.

    /// Ruoli speciali per voce (`devil`, `checker`), salvati come le altre preferenze del composer.
    var roles: [String: String] = [:] { didSet { persist(roles, "council.roles") } }

    /// Composizioni con un nome (partecipanti, ruoli, giudice, ricerca, round), in `council.presets`. Un clic dal
    /// composer le applica: si copiano nelle preferenze di sempre, che si salvano come ogni altra scelta.
    var presets: [CouncilPreset] = CouncilPreset.decode(UserDefaults.standard.data(forKey: "council.presets")) {
        didSet { if let d = CouncilPreset.encode(presets) { UserDefaults.standard.set(d, forKey: "council.presets") } }
    }

    /// Cambia a ogni apertura o chiusura del flusso: un evento già accodato sul run loop da un flusso
    /// chiuso non deve più arrivare (la consegna non avviene dentro il task, `Task.isCancelled` lì non vale).
    @ObservationIgnored var listenSeq = 0

    /// Ultimo evento ricevuto dal flusso della discussione mostrata (i ping del motore non contano).
    @ObservationIgnored var lastEventAt = Date.now
    /// Timer del controllo sul run loop (modi comuni), come la consegna degli eventi: `Task.sleep` sul main actor
    /// resta fermo con la coda principale. `staleSeq` scarta le risposte di un controllo fermato nel frattempo.
    @ObservationIgnored var staleCheck: Timer?
    @ObservationIgnored var staleSeq = 0
    @ObservationIgnored var staleProbing = false

    @ObservationIgnored var followed: Set<Int> = []

    /// Testo accumulato per messaggio in corso ("debate|turn|phase|modelId") e ultimo evento da applicare.
    @ObservationIgnored var streamTexts = DeltaAccumulator()
    @ObservationIgnored var pendingDeltas: [String: (debateId: Int, event: [String: Any])] = [:]
    /// Timer sul run loop (modi comuni), non `Task.sleep`: vedi `MainRunLoop`.
    @ObservationIgnored var flushTimer: Timer?

    /// Riduttore degli eventi (puro, `DebateReducer.swift`) con i testi tradotti e i nomi delle voci note.
    @ObservationIgnored lazy var reducer = DebateReducer(L: L, errorText: ErrorText.text(code:raw:),
                                             voiceLabel: { [weak self] id in self?.voices.first { $0.id == id }?.label })

    /// Titoli dati dall'utente in questa sessione (Rinomina): il `done` di un seguito o di "Rilancia il
    /// consiglio" porta il titolo del giudice, che non deve sostituirli nella vista. Dopo un riavvio il
    /// titolo giusto arriva dal motore (`title_custom`).
    @ObservationIgnored var customTitles: [Int: String] = [:]

    /// Bozze del campo in fondo, per discussione: cambiando discussione non si perdono né si
    /// mandano alla discussione sbagliata.
    @ObservationIgnored var drafts: [Int: (text: String, attachments: [AttachmentItem])] = [:]
}
