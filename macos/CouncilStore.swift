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
    @ObservationIgnored private var syncing = false
    /// Voci predefinite del motore: la scelta iniziale quando l'utente non ne ha ancora salvata una.
    @ObservationIgnored private var defaultIds: [String] = []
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
    @ObservationIgnored private var verificationNotice: String?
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
    @ObservationIgnored private var followupWebSearchIsTemporary = false
    @ObservationIgnored private var applyingTemporaryWebSearch = false
    private func setTemporaryFollowupWebSearch(_ on: Bool) {
        applyingTemporaryWebSearch = true
        followupWebSearch = on
        applyingTemporaryWebSearch = false
    }

    // Dibattito mostrato (nil = composer)
    @ObservationIgnored @ObservablePublished var current: DebateState?
    var engineReady = false

    let port: () -> Int
    @ObservationIgnored var onHistoryChanged: (() -> Void)?
    @ObservationIgnored var onCurrentChanged: ((Int?) -> Void)?
    @ObservationIgnored var onVerdictReady: ((_ question: String) -> Void)?

    /// Round aperti/chiusi scelti dall'utente, per dibattito (restano finché l'app è aperta).
    @ObservationIgnored var expandedPhases: [Int: [String: Bool]] = [:]

    @ObservationIgnored private var stream: Task<Void, Never>?
    /// Dibattiti in corso non più mostrati: se ne attende la fine in background.
    @ObservationIgnored private var watchers: [Int: Task<Void, Never>] = [:]
    @ObservationIgnored private var openSeq = 0
    @ObservationIgnored private var healthPoll: Task<Void, Never>?
    @ObservationIgnored private var loadedPrefs = false
    private let defaults = UserDefaults.standard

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

    private func request(_ method: String, _ path: String, body: Any? = nil) async throws -> Data {
        let data = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        return try await Engine.call(port(), method, path, body: data, timeout: 30)
    }

    private func json(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    // MARK: Modelli e opzioni

    /// Da chiamare quando il motore è (ri)partito.
    func engineStarted() {
        engineReady = true
        Task { await reloadModels() }
    }

    func engineStopped() {
        engineReady = false
        stopStream()
        // Il riavvio interrompe anche i dibattiti seguiti in background.
        for w in watchers.values { w.cancel() }
        watchers = [:]
    }

    func reloadModels() async {
        guard let data = try? await request("GET", "/api/models") else { return }
        let j = json(data)
        let list = (j["models"] as? [[String: Any]]) ?? []
        let all: [VoiceInfo] = list.compactMap { m in
            guard let id = m["id"] as? String, let label = m["label"] as? String else { return nil }
            var health: HealthDTO?
            if let h = m["health"], let hd = try? JSONSerialization.data(withJSONObject: h) {
                health = try? JSONDecoder().decode(HealthDTO.self, from: hd)
            }
            return VoiceInfo(id: id, label: label, provider: m["provider"] as? String ?? "",
                             model: m["model"] as? String ?? "", available: m["available"] as? Bool ?? false, health: health,
                             avgMs: (m["avgMs"] as? NSNumber)?.doubleValue)
        }
        voices = all.filter(\.available)
        lockedCount = all.count - voices.count
        checking = j["checking"] as? Bool ?? false
        if let cm = j["claudeModels"] as? [String], !cm.isEmpty { claudeModels = cm }
        let ws = j["webSearch"] as? [String: Any]
        webSearchAvailable = ws?["available"] as? Bool ?? false
        webSearchVia = ws?["via"] as? String
        webSearchViaWithoutClaude = ws?["viaWithoutClaude"] as? String
        judgeAvgMs = (j["judgeAvgMs"] as? NSNumber)?.doubleValue

        // Le scelte salvate sono la fonte: ogni scelta dell'utente si salva subito, quindi a ogni
        // ricarica si ripartono da lì (una voce tornata disponibile torna scelta). Quelle che ora
        // non esistono (voce rimossa, senza chiave o non pronta) vengono ignorate senza salvarlo.
        syncing = true
        let d = j["defaults"] as? [String: Any] ?? [:]
        defaultIds = list.filter { ($0["default"] as? Bool) == true }.compactMap { $0["id"] as? String }
        selected = Set(defaults.stringArray(forKey: "council.selected") ?? defaultIds)
            .filter { id in voices.contains { $0.id == id } }
        rounds = defaults.object(forKey: "council.rounds") as? Int ?? d["rounds"] as? Int ?? 3
        judge = defaults.string(forKey: "council.judge") ?? d["judge"] as? String ?? "claude"
        if judge != "claude" && !voices.contains(where: { $0.id == judge }) { judge = "claude" }
        claudeModel = defaults.string(forKey: "council.claudeModel") ?? d["claudeModel"] as? String ?? "sonnet"
        if !claudeModels.contains(claudeModel) { claudeModel = claudeModels.first ?? "sonnet" }
        webSearch = defaults.bool(forKey: "council.webSearch")
        roles = (defaults.dictionary(forKey: "council.roles") as? [String: String] ?? [:]).filter { ["devil", "checker"].contains($0.value) }
        followupMode = defaults.string(forKey: "council.followupMode") == "council" ? "council" : "quick"
        responder = defaults.string(forKey: "council.responder") ?? ""
        followupWebSearch = defaults.bool(forKey: "council.followupWebSearch")
        syncing = false
        loadedPrefs = true

        // Durante il controllo d'avvio si aggiorna lo stato ogni pochi secondi.
        healthPoll?.cancel()
        if checking {
            healthPoll = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                await self?.reloadModels()
            }
        }
    }

    private func persist(_ value: Any, _ key: String) {
        guard loadedPrefs, !syncing else { return }
        defaults.set(value, forKey: key)
    }

    /// Salva la scelta tenendo le voci salvate che ora non sono disponibili (l'utente non può
    /// averle tolte: non sono mostrate), così tornano scelte quando il modello torna.
    private func persistSelected() {
        guard loadedPrefs, !syncing else { return }
        let hidden = (defaults.stringArray(forKey: "council.selected") ?? defaultIds).filter { id in !voices.contains { $0.id == id } }
        defaults.set(Array(selected.union(hidden)).sorted(), forKey: "council.selected")
    }

    func displayName(_ v: VoiceInfo) -> String { v.isClaude ? "Claude \(claudeModel.capitalized)" : v.label }

    var judgeLabel: String {
        judge == "claude" ? "Claude \(claudeModel.capitalized)" : (voices.first { $0.id == judge }?.label ?? judge)
    }

    func toggle(_ id: String) {
        if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
    }

    /// Ruoli speciali per voce (`devil`, `checker`), salvati come le altre preferenze del composer.
    var roles: [String: String] = [:] { didSet { persist(roles, "council.roles") } }

    func setRole(_ role: String?, for id: String) {
        if let role { roles[id] = role } else { roles.removeValue(forKey: id) }
    }

    /// Solo i ruoli delle voci che partecipano.
    var activeRoles: [String: String] { roles.filter { selected.contains($0.key) } }

    // MARK: Consigli salvati

    /// Composizioni con un nome (partecipanti, ruoli, giudice, ricerca, round), in `council.presets`. Un clic dal
    /// composer le applica: si copiano nelle preferenze di sempre, che si salvano come ogni altra scelta.
    var presets: [CouncilPreset] = CouncilPreset.decode(UserDefaults.standard.data(forKey: "council.presets")) {
        didSet { if let d = CouncilPreset.encode(presets) { UserDefaults.standard.set(d, forKey: "council.presets") } }
    }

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
    private static func payload(_ items: [AttachmentItem]) -> (body: [[String: String]], meta: [AttachmentMeta]) {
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
            : String(format: L("I modelli rispondono, si criticano a vicenda per %d round, poi %@ emette il verdetto."), rounds, judgeLabel)
    }

    // MARK: Avvio

    func start() async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canStart else { return }
        starting = true
        startError = nil
        defer { starting = false }
        var body: [String: Any] = ["question": q, "models": orderedSelection, "rounds": rounds,
                                   "judge": judge, "claudeModel": claudeModel]
        let sent = Self.payload(attachments)
        if !sent.body.isEmpty { body["attachments"] = sent.body }
        let web = webSearchActive
        if web { body["webSearch"] = true }
        if rounds >= 1, !activeRoles.isEmpty { body["roles"] = activeRoles }
        do {
            let data = try await request("POST", "/api/debates", body: body)
            guard let id = json(data)["id"] as? Int else { throw URLError(.badServerResponse) }
            question = ""
            attachments = []
            attachmentNotice = nil
            var d = DebateState(id: id, question: q, rounds: rounds, judgeLabel: judgeLabel,
                                status: "running", statusText: Self.statusText("running"), startedAt: .now)
            d.attachments = sent.meta
            d.webSearch = web
            d.judgeId = judge
            d.judgeModel = claudeModel
            current = d
            onCurrentChanged?(id)
            onHistoryChanged?()
            listen(id)
        } catch {
            startError = error.localizedDescription
        }
    }

    // MARK: Streaming (Server-Sent Events)

    /// Cambia a ogni apertura o chiusura del flusso: un evento già accodato sul run loop da un flusso
    /// chiuso non deve più arrivare (la consegna non avviene dentro il task, `Task.isCancelled` lì non vale).
    @ObservationIgnored private var listenSeq = 0

    private func stopStream() {
        stream?.cancel()
        stream = nil
        listenSeq += 1
    }

    private func listen(_ id: Int) {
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

    /// Ultimo evento ricevuto dal flusso della discussione mostrata (i ping del motore non contano).
    @ObservationIgnored private var lastEventAt = Date.now
    /// Timer del controllo sul run loop (modi comuni), come la consegna degli eventi: `Task.sleep` sul main actor
    /// resta fermo con la coda principale. `staleSeq` scarta le risposte di un controllo fermato nel frattempo.
    @ObservationIgnored private var staleCheck: Timer?
    @ObservationIgnored private var staleSeq = 0
    @ObservationIgnored private var staleProbing = false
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
    private func leaveCurrent() {
        stopStream()
        // Il controllo dei 15 s è della discussione mostrata: lasciato attivo, durante l'apertura di un'altra
        // riga (current resta questa finché non arriva la GET) riaprirebbe `listen` e cancellerebbe il watcher.
        stopStaleCheck()
        resetStreams()
        if let d = current, d.busy { watch(d.id, title: d.displayTitle, turn: d.turns.last(where: \.isRunning)?.turn ?? 0) }
    }

    /// `turn`: turno in corso da attendere (0 = dibattito originale).
    private func watch(_ id: Int, title: String, turn: Int = 0) {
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
    @ObservationIgnored private var followed: Set<Int> = []

    // MARK: Streaming del testo

    /// Ritmo massimo con cui i pezzi arrivati aggiornano la vista (il Markdown si ricalcola a ogni
    /// aggiornamento): come Claude, che non ridisegna a ogni pezzo ma a intervalli.
    static let deltaFlushInterval: TimeInterval = 0.08
    /// Testo accumulato per messaggio in corso ("debate|turn|phase|modelId") e ultimo evento da applicare.
    @ObservationIgnored private var streamTexts = DeltaAccumulator()
    @ObservationIgnored private var pendingDeltas: [String: (debateId: Int, event: [String: Any])] = [:]
    /// Timer sul run loop (modi comuni), non `Task.sleep`: vedi `MainRunLoop`.
    @ObservationIgnored private var flushTimer: Timer?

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
    private func resetStreams() {
        flushTimer?.invalidate()
        flushTimer = nil
        streamTexts.removeAll()
        pendingDeltas = [:]
    }

    /// true se un dibattito è in corso, mostrato o in background.
    var hasRunning: Bool { current?.busy == true || !watchers.isEmpty }

    /// Riduttore degli eventi (puro, `DebateReducer.swift`) con i testi tradotti e i nomi delle voci note.
    @ObservationIgnored private lazy var reducer = DebateReducer(L: L, errorText: ErrorText.text(code:raw:),
                                             voiceLabel: { [weak self] id in self?.voices.first { $0.id == id }?.label })

    private func apply(_ e: [String: Any], debateId: Int, flushing: Bool = false) {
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

    /// Titoli dati dall'utente in questa sessione (Rinomina): il `done` di un seguito o di "Rilancia il
    /// consiglio" porta il titolo del giudice, che non deve sostituirli nella vista. Dopo un riavvio il
    /// titolo giusto arriva dal motore (`title_custom`).
    @ObservationIgnored private var customTitles: [Int: String] = [:]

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

    // MARK: Domanda di seguito (chat continua dopo il verdetto)

    /// Bozze del campo in fondo, per discussione: cambiando discussione non si perdono né si
    /// mandano alla discussione sbagliata.
    @ObservationIgnored private var drafts: [Int: (text: String, attachments: [AttachmentItem])] = [:]

    /// Mette da parte la bozza della discussione mostrata e carica quella di `id`.
    private func switchDraft(to id: Int?) {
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
            main = p.id == "initial" ? (n == 1 ? L("1 modello") : String(format: L("%d modelli"), n))
                : (n == 1 ? L("1 risposta") : String(format: L("%d risposte"), n))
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
