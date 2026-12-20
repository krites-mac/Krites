// Finestra Impostazioni: barra laterale con le pagine (Generale, Chiavi API, Modelli,
// Informazioni) e a destra la pagina scelta, con sezioni e righe etichetta / controllo.

import AppKit
import SwiftUI

// MARK: - Guide dei provider

struct ProviderGuide: Identifiable {
    let id: String          // chiave in models.json → providers
    let name: String
    let free: Bool          // false: solo a pagamento
    let optional: Bool      // non serve per un consiglio gratuito completo
    let unlocks: String     // voci che sblocca
    let summary: String     // una riga: costo e condizioni
    let url: URL
    let steps: [String]
    let note: String        // dettagli (quote, privacy), dentro la guida
}

let providerGuides: [ProviderGuide] = [
    ProviderGuide(
        id: "gemini", name: "Google Gemini", free: true, optional: false,
        unlocks: L("Voce Gemini (Flash, Flash Lite e Gemma come riserve)"),
        summary: L("Gratis, senza carta di credito."),
        url: URL(string: "https://aistudio.google.com/apikey")!,
        steps: [
            L("Apri Google AI Studio e accedi con il tuo account Google (accetta i termini, se li chiede)."),
            L("Clicca “Create API key”; se lo chiede, scegli o crea un progetto."),
            L("Copia la chiave (inizia con “AIza”) e incollala nel campo qui sopra."),
        ],
        note: L("Quote gratuite basse: Gemini Flash circa 20 richieste al giorno (un dibattito ne usa 4), Flash Lite circa 500, Gemma circa 14.000. Finita una quota l'app passa da sola al modello successivo. Nel piano gratuito Google può usare i dati per migliorare i suoi modelli: non inserire informazioni riservate.")),
    ProviderGuide(
        id: "groq", name: "Groq", free: true, optional: false,
        unlocks: L("Voci GPT-OSS e Qwen"),
        summary: L("Gratis, senza carta di credito, molto veloce."),
        url: URL(string: "https://console.groq.com/keys")!,
        steps: [
            L("Apri la console Groq e registrati (va bene anche l'account Google)."),
            L("In “API Keys” clicca “Create API Key” e dagli un nome, per esempio “Krites”."),
            L("Copia subito la chiave (inizia con “gsk_”, Groq la mostra una sola volta) e incollala qui sopra."),
        ],
        note: L("Ha limiti al minuto: con molti modelli insieme l'app aspetta e riprova da sola.")),
    ProviderGuide(
        id: "openrouter", name: "OpenRouter", free: true, optional: false,
        unlocks: L("Modelli gratuiti “:free” (per esempio Nemotron e Gemma)"),
        summary: L("Gratis con i modelli “:free”, senza credito."),
        url: URL(string: "https://openrouter.ai/settings/keys")!,
        steps: [
            L("Apri OpenRouter e registrati."),
            L("In “Keys” clicca “Create Key”; come limite di credito lascia 0 per non spendere mai nulla."),
            L("Copia la chiave (inizia con “sk-or-”) e incollala qui sopra."),
        ],
        note: L("L'app usa solo i modelli gratuiti, quelli con “:free” nel nome. Senza credito le richieste al giorno sono poche e alcuni modelli sono lenti.")),
    ProviderGuide(
        id: "mistral", name: "Mistral", free: true, optional: true,
        unlocks: L("Voce Mistral Small"),
        summary: L("Gratis con limiti (piano “Experiment”)."),
        url: URL(string: "https://console.mistral.ai/api-keys")!,
        steps: [
            L("Apri la console Mistral e registrati."),
            L("Scegli il piano gratuito “Experiment” (chiede di verificare il numero di telefono)."),
            L("In “API Keys” clicca “Create new key”, copia la chiave e incollala qui sopra."),
        ],
        note: L("Utile come voce europea in più nel consiglio.")),
    ProviderGuide(
        id: "cerebras", name: "Cerebras", free: false, optional: true,
        unlocks: L("GPT-OSS, Qwen, Llama e altri modelli open, molto veloci"),
        summary: L("A crediti: 5 $ di prova per 30 giorni (serve la carta), poi a pagamento."),
        url: URL(string: "https://cloud.cerebras.ai")!,
        steps: [
            L("Apri Cerebras Cloud e registrati."),
            L("In “API Keys” crea una nuova chiave e copiala (inizia con “csk-”)."),
            L("Incollala qui sopra, poi scegli i modelli nel pannello “Modelli”."),
        ],
        note: L("Un'alternativa a Groq per gli stessi modelli open.")),
    ProviderGuide(
        id: "openai", name: "OpenAI", free: false, optional: true,
        unlocks: L("Modelli GPT ufficiali di OpenAI"),
        summary: L("Solo a pagamento: l'abbonamento ChatGPT non include le API."),
        url: URL(string: "https://platform.openai.com/api-keys")!,
        steps: [
            L("Apri la piattaforma OpenAI e aggiungi credito in “Billing”."),
            L("In “API keys” clicca “Create new secret key”."),
            L("Copia la chiave (inizia con “sk-”) e incollala qui sopra."),
        ],
        note: L("Per avere GPT gratis non serve questa chiave: GPT-OSS, il modello open di OpenAI, è disponibile gratis con Groq o OpenRouter.")),
]

// MARK: - Chiavi API

enum EnvFile {
    static func read() -> [String: String] {
        guard let text = try? String(contentsOf: Paths.envFile, encoding: .utf8) else { return [:] }
        var out: [String: String] = [:]
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let (k, v) = parse(line) else { continue }
            out[k] = v
        }
        return out
    }

    private static func parse(_ line: Substring) -> (String, String)? {
        let t = line.trimmingCharacters(in: .whitespaces)
        guard !t.hasPrefix("#"), let eq = t.firstIndex(of: "=") else { return nil }
        return (String(t[..<eq]), String(t[t.index(after: eq)...]).trimmingCharacters(in: CharacterSet(charactersIn: " \"'")))
    }

    private static func envLines() -> [String] {
        ((try? String(contentsOf: Paths.envFile, encoding: .utf8)) ?? "")
            .split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    /// Aggiorna solo le variabili indicate, lasciando invariati commenti e altre righe.
    static func write(_ values: [String: String]) throws {
        var lines = envLines()
        var pending = values
        for i in lines.indices {
            guard let (k, _) = parse(Substring(lines[i])) else { continue }
            if let v = pending.removeValue(forKey: k) { lines[i] = "\(k)=\(v)" }
        }
        if lines.last == "" { lines.removeLast() }
        for (k, v) in pending.sorted(by: { $0.key < $1.key }) { lines.append("\(k)=\(v)") }
        try save(lines)
    }

    /// Toglie le righe delle variabili per cui `drop` è vero, lasciando invariato il resto.
    static func remove(where drop: (String) -> Bool) throws {
        let all = envLines()
        let kept = all.filter { line in parse(Substring(line)).map { !drop($0.0) } ?? true }
        guard kept.count != all.count else { return }
        try save(kept.last == "" ? Array(kept.dropLast()) : kept)
    }

    /// File temporaneo già 0600 (le chiavi sono personali) e poi rename: mai un `.env` a metà.
    private static func save(_ lines: [String]) throws {
        let tmp = Paths.dataDir.appendingPathComponent(".env.tmp")
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        guard FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: tmp.path])
        }
        guard rename(tmp.path, Paths.envFile.path) == 0 else {
            let err = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            try? FileManager.default.removeItem(at: tmp)
            throw err
        }
    }
}

/// Dove stanno le chiavi API: nel Portachiavi; nelle prove (`COUNCIL_DATA`) nel `.env` della
/// cartella temporanea, senza mai toccare il Portachiavi reale.
enum KeyStore {
    static var usesKeychain: Bool { (ProcessInfo.processInfo.environment["COUNCIL_DATA"] ?? "").isEmpty }

    static func isSecret(_ name: String) -> Bool { name.hasSuffix("_KEY") || name.hasSuffix("_TOKEN") }

    /// Tutte le chiavi in una sola voce (JSON nome → valore), scritta con `/usr/bin/security`
    /// (vedi Keychain.swift): non è legata alla build, gli aggiornamenti non chiedono la password.
    private static let account = "api-keys-v2"
    /// Voce delle versioni fino alla 0.2.x, creata con le API dirette e quindi legata alla build
    /// (partition list `cdhash:`): si legge un'ultima volta e si copia in quella nuova.
    private static let legacyAccount = "api-keys"

    private static func decode(_ text: String, _ name: String) throws -> [String: String] {
        guard let dict = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: String] else {
            throw KeychainError(status: errSecDecode, account: name)
        }
        return dict
    }

    /// nil se la voce non esiste ancora.
    private static func stored() throws -> [String: String]? {
        if let text = try Keychain.app.read(account) {
            let keys = try decode(text, account)
            // Una volta: la voce scritta col nome precedente prende l'etichetta "Krites – API keys"
            // (quella citata in Impostazioni). Se non riesce, si riprova al prossimo avvio.
            let relabeled = "keychainLabelKrites"
            if !UserDefaults.standard.bool(forKey: relabeled), (try? store(keys)) != nil {
                UserDefaults.standard.set(true, forKey: relabeled)
            }
            return keys
        }
        guard let text = try Keychain.app.legacyRead(legacyAccount) else { return nil }
        let keys = try decode(text, legacyAccount)
        try store(keys)
        // Una build diversa da quella che l'ha creata di solito non può cancellarla: resta in
        // Accesso Portachiavi, inutilizzata.
        _ = Keychain.app.legacyDelete(legacyAccount)
        return keys
    }

    private static func store(_ keys: [String: String]) throws {
        let kept = keys.filter { !$0.value.isEmpty }
        let data = try JSONSerialization.data(withJSONObject: kept, options: [.sortedKeys])
        do {
            try Keychain.app.write(account, String(decoding: data, as: UTF8.self), label: "Krites – API keys")
        } catch {
            // La scrittura può aver cambiato la voce prima di fallire: la prossima richiesta la rilegge.
            lock.withLock { cache = nil }
            throw error
        }
        lock.withLock { cache = kept }
    }

    /// Ultimo contenuto letto o scritto: all'avvio motore (in background) e Impostazioni chiedono le
    /// stesse chiavi, e ogni lettura è un processo `security` (0,2–1 s su un Mac lento). Si legge una
    /// volta per sessione; un errore non si conserva (si riprova alla richiesta dopo). Le modifiche
    /// fatte da fuori (Accesso Portachiavi) ad app aperta si vedono al riavvio.
    private static let lock = NSRecursiveLock()
    nonisolated(unsafe) private static var cache: [String: String]?

    /// Come `stored()`, ma dalla cache se c'è (voce assente = nessuna chiave). Il lock resta preso
    /// durante la lettura: una richiesta contemporanea aspetta quella in corso invece di lanciare
    /// un altro `security`.
    private static func cachedStored() throws -> [String: String] {
        try lock.withLock {
            if let cache { return cache }
            let keys = try stored() ?? [:]
            cache = keys
            return keys
        }
    }

    /// Valori delle variabili indicate. Una chiave rimasta nel `.env` (passaggio al Portachiavi
    /// non riuscito) vale finché non è nel Portachiavi: il motore la usa ancora.
    static func read(_ names: [String]) -> [String: String] {
        let env = EnvFile.read()
        guard usesKeychain else { return env }
        let keys: [String: String]
        do { keys = try cachedStored() }
        catch { NSLog("Krites: %@", error.localizedDescription); keys = [:] }
        var out: [String: String] = [:]
        for name in names { out[name] = keys[name] ?? env[name] }
        return out
    }

    /// Salva le chiavi indicate (valore vuoto = toglie). Se la voce esiste ma non si legge, non si
    /// scrive nulla: riscriverla perderebbe le altre chiavi. Nel `.env` non devono restare copie
    /// vecchie: il motore le leggerebbe ancora.
    static func write(_ values: [String: String]) throws {
        guard usesKeychain else { return try EnvFile.write(values) }
        // Lettura fresca, mai dalla cache: si fondono le chiavi così come sono adesso.
        var keys = try stored() ?? [:]
        for (name, value) in values { keys[name] = value.isEmpty ? nil : value }
        try store(keys)
        try EnvFile.remove { values[$0] != nil }
    }

    /// Chiavi non vuote da mandare al motore sullo stdin (mai nell'ambiente né su disco).
    static func engineKeys() -> [String: String] {
        guard usesKeychain else { return [:] }
        do { return try cachedStored() }
        catch { NSLog("Krites: chiavi non lette dal Portachiavi: %@", error.localizedDescription); return [:] }
    }

    /// Una sola volta (e di nuovo se qualcuno rimette chiavi nel `.env`): sposta le variabili
    /// `*_KEY`/`*_TOKEN` nel Portachiavi. Il `.env` si riscrive senza quelle righe solo se la
    /// scrittura è riuscita; altrimenti resta com'è e il motore continua a leggerlo.
    static func migrateEnvFile() {
        guard usesKeychain else { return }
        let secrets = EnvFile.read().filter { isSecret($0.key) }
        guard !secrets.isEmpty else { return }
        do {
            var keys = try stored() ?? [:]
            for (name, value) in secrets where !value.isEmpty { keys[name] = value }
            try store(keys)
            try EnvFile.remove(where: isSecret)
        } catch {
            NSLog("Krites: chiavi non spostate nel Portachiavi, il file .env resta invariato: %@", error.localizedDescription)
        }
    }
}

// MARK: - Stato

struct ProviderConfig { let baseUrl: String; let keyEnv: String }

enum TestState: Equatable {
    case idle, testing, ok(String), warn(String), fail(String)
}

/// Modello del consiglio servito da un provider (da models.json).
struct CouncilModel { let label: String; let model: String; let fallback: [String] }

@MainActor
@Observable
final class SettingsModel {
    var keys: [String: String] = [:]     // per provider id
    /// Valori letti all'apertura: si salvano solo le chiavi cambiate, così una voce che non si è
    /// potuta leggere (campo vuoto) non viene cancellata da un salvataggio.
    /// Tracciata: `isChanged` la legge e la pagina Chiavi ne mostra l'esito ("Da salvare").
    private var loadedKeys: [String: String] = [:]
    var tests: [String: TestState] = [:]
    var dirty = false
    /// Salvataggio in corso (il Portachiavi può aspettare la password fino a 120 s): l'interfaccia resta libera.
    var saving = false
    /// Chiavi modificate dall'utente dopo l'ultimo reload(): una lettura lenta non le sovrascrive.
    @ObservationIgnored private var touched: Set<String> = []
    @ObservationIgnored private var reloadGeneration = 0
    /// Sessione effimera senza cache su disco per le prove verso i provider.
    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()
    let providers: [String: ProviderConfig]
    @ObservationIgnored var councilModels: [String: [CouncilModel]] = [:]   // per provider id
    @ObservationIgnored var onSaved: (() -> Void)?

    /// Collegamento a OpenRouter col browser (senza incollare la chiave): salva da solo, come "Salva e attiva".
    let openRouter = OpenRouterConnect()
    var connectSaveError: String?

    func connectOpenRouter() {
        connectSaveError = nil
        openRouter.start(open: { NSWorkspace.shared.open($0) }, onKey: { [weak self] key in
            guard let self else { return }
            // Si scrive solo la chiave di OpenRouter: altri campi modificati e non ancora salvati restano come sono.
            guard !self.saving, let env = self.providers["openrouter"]?.keyEnv else {
                self.connectSaveError = L("Salvataggio in corso: riprova tra un attimo.")
                return
            }
            self.saving = true
            defer { self.saving = false }
            do {
                try await Task.detached { try KeyStore.write([env: key]) }.value
                self.keys["openrouter"] = key
                self.loadedKeys["openrouter"] = key
                self.touched.remove("openrouter")
                self.tests["openrouter"] = .idle
                self.dirty = self.providers.keys.contains { self.isChanged($0) }
                self.onSaved?()
            } catch {
                self.connectSaveError = String(format: L("Impossibile salvare la chiave: %@"), error.localizedDescription)
            }
        })
    }

    init() {
        var p: [String: ProviderConfig] = [:]
        let file = Paths.serverDir.appendingPathComponent("models.json")
        if let data = try? Data(contentsOf: file),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            // [String: Any]: un provider può avere campi non testuali (es. extraBody).
            for (id, v) in json["providers"] as? [String: [String: Any]] ?? [:] {
                if let b = v["baseUrl"] as? String, let k = v["keyEnv"] as? String { p[id] = ProviderConfig(baseUrl: b, keyEnv: k) }
            }
        }
        providers = p
        reload()
    }

    /// Modelli del consiglio: la scelta dell'utente (selection.json) o l'elenco predefinito.
    private func loadCouncilModels() {
        let userFile = Paths.dataDir.appendingPathComponent("selection.json")
        let bundled = Paths.serverDir.appendingPathComponent("models.json")
        var cm: [String: [CouncilModel]] = [:]
        for file in [userFile, bundled] {
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]], !models.isEmpty else { continue }
            for m in models {
                if let prov = m["provider"] as? String, let label = m["label"] as? String, let model = m["model"] as? String {
                    cm[prov, default: []].append(CouncilModel(label: label, model: model, fallback: m["fallback"] as? [String] ?? []))
                }
            }
            break
        }
        councilModels = cm
    }

    /// Vero quando i valori del Portachiavi dell'ultima `reload()` sono arrivati.
    @ObservationIgnored private(set) var keysLoaded = false
    @ObservationIgnored private var loadedWaiters: [() -> Void] = []
    /// Esegue `f` quando le chiavi sono lette (subito se lo sono già): `configuredCount` prima non vale.
    func whenLoaded(_ f: @escaping () -> Void) {
        if keysLoaded { f() } else { loadedWaiters.append(f) }
    }

    func reload() {
        loadCouncilModels()
        keysLoaded = false
        // Campi vuoti e "non cambiati" finché la lettura (fuori dal main actor) non arriva.
        keys = Dictionary(uniqueKeysWithValues: providers.keys.map { ($0, "") })
        loadedKeys = keys
        touched = []
        tests = [:]
        dirty = false
        reloadGeneration += 1
        let generation = reloadGeneration
        let names = providers.values.map(\.keyEnv)
        let providers = self.providers
        Task { [weak self] in
            let stored = await Task.detached { KeyStore.read(names) }.value
            guard let self, generation == self.reloadGeneration else { return }
            for (id, p) in providers {
                let value = stored[p.keyEnv] ?? ""
                self.loadedKeys[id] = value
                // Quello che l'utente ha già scritto nel frattempo non si tocca.
                if !self.touched.contains(id) { self.keys[id] = value }
            }
            self.dirty = providers.keys.contains { self.isChanged($0) }
            self.keysLoaded = true
            let waiters = self.loadedWaiters
            self.loadedWaiters = []
            waiters.forEach { $0() }
        }
    }

    var configuredCount: Int { keys.values.filter { !$0.isEmpty }.count }

    func hasKey(_ id: String) -> Bool { !(keys[id] ?? "").isEmpty }

    /// Chiave cambiata rispetto a quella salvata (da salvare con "Salva e attiva").
    func isChanged(_ id: String) -> Bool { (keys[id] ?? "") != (loadedKeys[id] ?? "") }

    func binding(_ id: String) -> Binding<String> {
        Binding(get: { self.keys[id] ?? "" }, set: {
            let v = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            // I campi riscrivono lo stesso valore quando compaiono: conta solo un cambiamento vero.
            guard v != (self.keys[id] ?? "") else { return }
            self.keys[id] = v
            self.touched.insert(id)
            self.tests[id] = .idle
            self.dirty = true
        })
    }

    /// Verifica la chiave chiedendo al provider l'elenco dei modelli (nessun costo).
    func test(_ id: String) {
        // OpenRouter mostra l'elenco modelli anche senza chiave: per lui si interroga /key.
        let path = id == "openrouter" ? "key" : "models"
        guard let p = providers[id], let key = keys[id], !key.isEmpty,
              let url = URL(string: "\(p.baseUrl)/\(path)") else { return }
        tests[id] = .testing
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        Task {
            do {
                let (_, resp) = try await Self.session.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if code == 200 {
                    tests[id] = await probeModels(id, p, key)
                } else if code == 401 || code == 403 || code == 400 {
                    tests[id] = .fail(String(format: L("Non funziona: chiave non valida (errore %d). Ricopiala per intero dalla pagina del provider."), code))
                } else {
                    tests[id] = .fail(String(format: L("Non funziona: il provider ha risposto con l'errore %d. Riprova tra poco."), code))
                }
            } catch {
                tests[id] = .fail(String(format: L("Non funziona: connessione non riuscita (%@)."), error.localizedDescription))
            }
        }
    }

    /// Prova davvero ogni modello del consiglio con una richiesta minima:
    /// l'elenco dei provider può includere modelli ritirati per i nuovi utenti.
    private func probeModels(_ id: String, _ p: ProviderConfig, _ key: String) async -> TestState {
        let wanted = councilModels[id] ?? []
        var working: [String] = [], busy: [String] = [], gone: [String] = []
        for m in wanted {
            // Principale e riserve: basta che uno risponda.
            var codes: [Int] = []
            for name in [m.model] + m.fallback {
                guard let url = URL(string: "\(p.baseUrl)/chat/completions") else { continue }
                var req = URLRequest(url: url, timeoutInterval: 45)
                req.httpMethod = "POST"
                req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try? JSONSerialization.data(withJSONObject: [
                    "model": name, "max_tokens": 200,
                    "messages": [["role": "user", "content": "Scrivi solo: OK"]],
                ])
                let code = ((try? await Self.session.data(for: req))?.1 as? HTTPURLResponse)?.statusCode ?? 0
                codes.append(code)
                if code == 200 { break }
            }
            if codes.contains(200) { working.append(m.label) }
            else if codes.contains(where: { $0 == 429 || $0 >= 500 || $0 == 0 }) { busy.append(m.label) } // temporaneo
            else { gone.append(m.label) }                                                                 // 400/404: ritirato
        }
        let list = { (names: [String]) in names.joined(separator: ", ") }
        let ok = working.isEmpty ? [] : [String(format: L("Rispondono: %@."), list(working))]
        if !gone.isEmpty {
            // Nessuna azione richiesta all'utente: al riavvio il motore li sostituisce e salva la scelta.
            return .warn(([L("La chiave funziona.")] + ok + [String(format: L("Ritirati dal provider: %@; l'app li sostituisce da sola con i migliori disponibili (li trovi nel pannello Modelli)."), list(gone))]).joined(separator: " "))
        }
        if !busy.isEmpty {
            return .warn(([L("La chiave funziona.")] + ok + [String(format: L("Occupati in questo momento: %@; durante il dibattito l'app riprova da sola."), list(busy))]).joined(separator: " "))
        }
        return .ok(working.isEmpty ? L("Funziona: la chiave è valida.") : String(format: L("Funziona: rispondono %@."), list(working)))
    }

    func save() async throws {
        guard !saving else { return }
        var values: [String: String] = [:]
        var savedIDs: [String: String] = [:]
        for (id, p) in providers where isChanged(id) { values[p.keyEnv] = keys[id] ?? ""; savedIDs[id] = keys[id] ?? "" }
        saving = true
        defer { saving = false }
        let toWrite = values
        try await Task.detached { try KeyStore.write(toWrite) }.value
        // Si segna salvato solo ciò che è stato scritto: una modifica fatta durante il salvataggio resta da salvare.
        for (id, v) in savedIDs { loadedKeys[id] = v }
        dirty = providers.keys.contains { isChanged($0) }
        onSaved?()
    }
}

/// Stato dell'interfaccia delle pagine: le pagine si ricreano a ogni cambio di voce nella barra
/// laterale e i loro `@State` ripartirebbero da capo. Vive quanto la finestra; si azzera solo
/// quando le Impostazioni si riaprono (insieme al ricaricamento dei dati).
@MainActor
@Observable
final class SettingsPageState {
    var shownKeys: Set<String> = []        // provider con la chiave in chiaro
    var guideOpen: [String: Bool] = [:]    // provider → passi aperti (nil = predefinito)
    var loginError: String?                // pagina Generale
    var keysError: String?                 // pagina Chiavi API
    var modelsError: String?               // pagina Modelli
    var modelsSaving = false
    var modelsExpanded: Set<String> = []

    func reset() {
        shownKeys = []
        guideOpen = [:]
        loginError = nil
        keysError = nil
        modelsError = nil
        modelsExpanded = []
    }
}

// MARK: - Interfaccia: pannello Chiavi API

/// Esito di una verifica: simbolo colorato + testo leggibile (lo stato non dipende dal colore).
struct TestResultView: View {
    let state: TestState

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .testing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Verifica in corso: provo i modelli…").foregroundStyle(Brand.secondaryText)
            }
        case .ok(let m): line(m, "checkmark.circle.fill", Brand.success)
        case .warn(let m): line(m, "exclamationmark.triangle.fill", Brand.warning)
        case .fail(let m): line(m, "xmark.octagon.fill", Brand.danger)
        }
    }

    private func line(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label {
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
    }
}

// MARK: - Elementi comuni delle pagine

/// Linea sottile tra le righe di una sezione.
struct SettingsHairline: View {
    var body: some View {
        Rectangle().fill(Brand.hairline).frame(height: 1).accessibilityHidden(true)
    }
}

/// Pagina delle Impostazioni: sezioni una sotto l'altra, il contenuto scorre; il titolo è quello della finestra.
struct SettingsPage<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        ScrollView {
            // Il titolo della pagina sta nella barra della finestra (SettingsWindowController): qui non si ripete.
            VStack(alignment: .leading, spacing: 32) {
                content
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 28)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Stesso corpo e colore della chat (vedi ContentRoot).
            .font(Brand.Fonts.body)
            .foregroundStyle(Brand.text)
        }
        // Pulsanti del marchio con la forma di quelli di Claude desktop (`BrandButtonStyle` in Brand.swift).
        .buttonStyle(.brand)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }
}

/// Sezione con titolo, righe separate da linee sottili e una nota facoltativa sotto.
struct SettingsSection<Accessory: View, Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder var accessory: Accessory
    @ViewBuilder var content: Content

    init(_ title: String, footer: String? = nil,
         @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                // Titolo di sezione come in Claude: 15 pt semibold.
                Text(title).font(Brand.Fonts.section).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                accessory.font(Brand.Fonts.body).foregroundStyle(Brand.secondaryText)
                    .lineLimit(1).fixedSize()
            }
            .padding(.bottom, 6)
            Group(subviews: content) { rows in
                ForEach(rows) { row in
                    row
                        .padding(.vertical, 14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if row.id != rows.last?.id { SettingsHairline() }
                }
            }
            if let footer {
                Text(footer)
                    .font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
        }
    }
}

extension SettingsSection where Accessory == EmptyView {
    init(_ title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, footer: footer, accessory: { EmptyView() }, content: content)
    }
}

/// Riga etichetta a sinistra (con spiegazione facoltativa) e controllo a destra.
struct SettingsRow<Control: View>: View {
    let label: String
    var detail: String?
    @ViewBuilder var control: Control

    init(_ label: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.label = label
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                if detail == nil {
                    // Etichetta breve: sempre su una riga, mai spezzata a metà parola.
                    Text(label).lineLimit(1).fixedSize()
                } else {
                    Text(label).fixedSize(horizontal: false, vertical: true)
                }
                if let detail {
                    Text(detail)
                        .font(Brand.Fonts.body).foregroundStyle(Brand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(minWidth: 140, alignment: .leading)
            .layoutPriority(1)
            Spacer(minLength: 16)
            // Con la spiegazione sotto, colonna dei controlli di larghezza minima fissa: il testo va a capo
            // allo stesso punto in tutte le righe (interruttore, menu e pulsanti hanno larghezze diverse).
            if detail != nil {
                control.frame(minWidth: 150, alignment: .trailing)
            } else {
                control
            }
        }
    }
}

/// Barra in fondo alla pagina (stato a sinistra, Annulla / Salva e attiva a destra).
struct SettingsBar<Content: View>: View {
    @ViewBuilder var content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        VStack(spacing: 0) {
            SettingsHairline()
            HStack(spacing: 8) { content }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
    }
}

// MARK: - Pagina Generale

struct GeneralPage: View {
    @State private var appearance = AppAppearance.current
    @State private var language = AppLanguage.current
    @State private var openAtLogin = LoginItem.enabled || LoginItem.needsApproval
    var ui: SettingsPageState
    @State private var menuBar = MenuBarPreference.enabled
    @AppStorage(UpdateCheck.enabledKey) private var updates = true
    @AppStorage(SpotlightIndex.enabledKey) private var spotlight = true

    private var appearanceDetail: String {
        switch appearance {
        case .system: return L("Sistema: segue l'aspetto scelto in macOS.")
        case .light: return L("Chiaro: sempre chiaro, anche se macOS è scuro.")
        case .dark: return L("Scuro: sempre scuro, anche se macOS è chiaro.")
        }
    }

    private var loginDetail: String {
        if let loginError = ui.loginError { return loginError }
        if LoginItem.needsApproval { return L("Da approvare in Impostazioni di Sistema ▸ Generali ▸ Elementi di login.") }
        return L("Krites si apre da solo quando accedi al Mac.")
    }

    var body: some View {
        SettingsPage(L("Generale")) {
            SettingsSection(L("Aspetto")) {
                SettingsRow(L("Tema"), detail: appearanceDetail) {
                    // Etichette a parole, non solo icone; larghezza propria, allineato a destra come gli altri controlli.
                    Picker(L("Tema"), selection: $appearance) {
                        ForEach(AppAppearance.allCases) { a in
                            Text(a.title).tag(a)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
            }
            SettingsSection(L("Lingua")) {
                SettingsRow(L("Lingua dell'interfaccia"),
                            detail: L("Le risposte dei modelli seguono sempre la lingua della domanda.")) {
                    Picker(L("Lingua dell'interfaccia"), selection: $language) {
                        ForEach(AppLanguage.allCases) { l in Text(l.title).tag(l) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if language != AppLanguage.launched {
                    SettingsRow(L("La nuova lingua si applica al riavvio di Krites.")) {
                        Button(L("Riavvia ora")) { AppLanguage.relaunch() }
                    }
                }
            }
            SettingsSection(L("Avvio e barra dei menu")) {
                SettingsRow(L("Apri all'accesso"), detail: loginDetail) {
                    Toggle(L("Apri all'accesso"), isOn: $openAtLogin)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                SettingsRow(L("Mostra nella barra dei menu"),
                            detail: L("Icona di Krites in alto a destra: nuova discussione, discussioni recenti e finestra principale. Chiudendo la finestra l'app resta attiva.")) {
                    Toggle(L("Mostra nella barra dei menu"), isOn: $menuBar)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
                QuickEntryShortcutRow()
            }
            SettingsSection(L("Spotlight")) {
                SettingsRow(L("Mostra le discussioni in Spotlight"),
                            detail: L("Titolo, domanda e verdetto di ogni discussione entrano nell'indice di Spotlight di questo Mac, così le ritrovi dalla ricerca di sistema. Spegnendo l'interruttore Krites toglie subito le sue discussioni dall'indice.")) {
                    Toggle(L("Mostra le discussioni in Spotlight"), isOn: $spotlight)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }
            SettingsSection(L("Aggiornamenti")) {
                SettingsRow(L("Controlla gli aggiornamenti"),
                            detail: L("A ogni avvio Krites chiede a GitHub se c'è una versione nuova e ti avvisa. Non installa nulla senza il tuo consenso e non invia dati.")) {
                    Toggle(L("Controlla gli aggiornamenti"), isOn: $updates)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }
        }
        .onChange(of: appearance) { _, a in AppAppearance.apply(a) }
        .onChange(of: language) { _, l in AppLanguage.save(l) }
        .onChange(of: menuBar) { _, on in MenuBarPreference.set(on) }
        .onChange(of: spotlight) { _, on in SpotlightIndex.shared.setEnabled(on) }
        .onChange(of: openAtLogin) { _, on in
            // "Da approvare" conta come attivo: spegnendo l'interruttore si annulla la registrazione.
            guard on != (LoginItem.enabled || LoginItem.needsApproval) else { return }
            do {
                try LoginItem.set(on)
                ui.loginError = nil
            } catch {
                ui.loginError = L("Non è stato possibile cambiare l'apertura all'accesso:") + " " + error.localizedDescription
                openAtLogin = LoginItem.enabled || LoginItem.needsApproval
            }
        }
    }
}

// MARK: - Pagina Chiavi API

/// Riga di un provider, come gli account in Impostazioni di Sistema: nome, cosa sblocca e stato a parole;
/// il pulsante a destra apre sotto i tre passi per aggiungere o cambiare la chiave.
/// Sezione richiudibile che si apre cliccando anche il titolo, non solo la freccetta
/// (il `DisclosureGroup` di sistema su macOS reagisce solo al triangolo).
struct WideDisclosure<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded, content: content) {
            Button { withAnimation(.easeInOut(duration: 0.2)) { isExpanded.toggle() } } label: {
                Text(title)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

struct ProviderKeyRow: View {
    let guide: ProviderGuide
    /// Aperta finché l'utente non sceglie (la prima chiave consigliata che manca, per partire subito).
    let openByDefault: Bool
    var model: SettingsModel
    var ui: SettingsPageState

    private var expanded: Bool { ui.guideOpen[guide.id] ?? openByDefault }
    private var showKey: Bool { ui.shownKeys.contains(guide.id) }
    @State private var detailsOpen = false
    private var test: TestState { model.tests[guide.id] ?? .idle }
    private var hasKey: Bool { model.hasKey(guide.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(guide.name).font(Brand.Fonts.bodyMedium)
                        if !guide.free { Badge.cost(false) }
                    }
                    Text(guide.unlocks)
                        .font(Brand.Fonts.small)
                        .foregroundStyle(Brand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 12)
                status.fixedSize()
                // Larghezza minima comune: gli stati restano in colonna anche con "Chiudi" o "Modifica…".
                Button {
                    ui.guideOpen[guide.id] = !expanded
                } label: {
                    Text(expanded ? L("Chiudi") : hasKey ? L("Modifica…") : L("Aggiungi chiave…"))
                        .frame(minWidth: 112)
                }
                .fixedSize()
                .accessibilityLabel(expanded ? L("Chiudi") : String(format: hasKey ? L("Modifica la chiave di %@") : L("Aggiungi la chiave di %@"), guide.name))
            }
            if expanded {
                editor.padding(.top, 14)
            }
        }
    }

    /// Stato a parole con il suo simbolo: non dipende dal solo colore.
    @ViewBuilder private var status: some View {
        switch test {
        case .testing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Verifica in corso").foregroundStyle(Brand.secondaryText)
            }
        case .ok: statusLabel(L("Funziona"), "checkmark.circle.fill", Brand.success)
        case .warn: statusLabel(L("Funziona, con avvisi"), "exclamationmark.triangle.fill", Brand.warning)
        case .fail: statusLabel(L("Non funziona"), "xmark.octagon.fill", Brand.danger)
        case .idle:
            if !hasKey { statusLabel(L("Nessuna chiave"), "circle.dashed", Brand.tertiaryText, text: Brand.tertiaryText) }
            else if model.isChanged(guide.id) { statusLabel(L("Da salvare"), "circle.fill", Brand.accent) }
            else { statusLabel(L("Chiave salvata"), "key.fill", Brand.secondaryText) }
        }
    }

    private func statusLabel(_ title: String, _ symbol: String, _ tint: Color, text: Color = Brand.secondaryText) -> some View {
        Label {
            Text(title).foregroundStyle(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
        .font(Brand.Fonts.body)
    }

    /// I tre passi, sempre nello stesso ordine: aprire il sito, incollare la chiave, verificarla.
    private var editor: some View {
        VStack(alignment: .leading, spacing: 14) {
            if guide.id == "openrouter" {
                OpenRouterConnectView(model: model)
                Text(L("Oppure incolla una chiave a mano:")).foregroundStyle(Brand.secondaryText)
            }
            KeyStep(number: 1, title: guide.free
                    ? String(format: L("Crea una chiave gratuita sul sito di %@."), guide.name)
                    : String(format: L("Crea una chiave sul sito di %@ (a pagamento)."), guide.name)) {
                Button {
                    NSWorkspace.shared.open(guide.url)
                } label: {
                    Label(String(format: L("Apri %@…"), guide.url.host() ?? guide.name), systemImage: "arrow.up.right.square")
                }
                .help(guide.url.absoluteString)
            }
            KeyStep(number: 2, title: L("Incolla qui la chiave.")) {
                HStack(spacing: 8) {
                    Group {
                        if showKey {
                            TextField("Chiave API", text: model.binding(guide.id), prompt: Text("Incolla la chiave"))
                        } else {
                            SecureField("Chiave API", text: model.binding(guide.id), prompt: Text("Incolla la chiave"))
                        }
                    }
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(maxWidth: 320)
                    .accessibilityLabel(String(format: L("Chiave API di %@"), guide.name))
                    Button(showKey ? L("Nascondi") : L("Mostra")) {
                        if showKey { ui.shownKeys.remove(guide.id) } else { ui.shownKeys.insert(guide.id) }
                    }
                    .help(showKey ? L("Nascondi la chiave") : L("Mostra la chiave per controllarla"))
                    .fixedSize()
                    .disabled(!showKey && !hasKey)
                }
            }
            KeyStep(number: 3, title: L("Verifica che funzioni, poi premi “Salva e attiva” in basso.")) {
                VStack(alignment: .leading, spacing: 8) {
                    Button("Verifica") { model.test(guide.id) }
                        .help("Prova la chiave con una richiesta vera ai modelli del consiglio")
                        .disabled(!hasKey || test == .testing)
                    if test != .idle { TestResultView(state: test) }
                }
            }
            WideDisclosure(title: L("Istruzioni dettagliate"), isExpanded: $detailsOpen) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(guide.steps.enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(verbatim: "\(i + 1).").monospacedDigit().foregroundStyle(Brand.secondaryText)
                            Text(step).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Text(guide.summary + " " + guide.note)
                        .font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 6)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Superficie chiara con filetto (non il grigio dell'hover): i pulsanti disattivati restano leggibili.
        .background(RoundedRectangle(cornerRadius: Brand.Radius.card, style: .continuous).fill(Brand.surface))
        .overlay(RoundedRectangle(cornerRadius: Brand.Radius.card, style: .continuous).strokeBorder(Brand.hairline, lineWidth: 1).allowsHitTesting(false))
    }
}

/// Passo numerato dell'aggiunta di una chiave: numero nel cerchio, frase, controllo sotto.
private struct KeyStep<Content: View>: View {
    let number: Int
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(number)")
                .font(Brand.Fonts.smallSemibold)
                .foregroundStyle(Brand.secondaryText)
                .frame(width: 20, height: 20)
                .background(Circle().strokeBorder(Brand.hairline, lineWidth: 1))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(String(format: L("Passo %d: %@"), number, title))
                content
            }
        }
    }
}

struct SettingsView: View {
    var model: SettingsModel
    var ui: SettingsPageState
    var close: () -> Void

    private var available: [ProviderGuide] { providerGuides.filter { model.providers[$0.id] != nil } }
    private var main: [ProviderGuide] { available.filter { !$0.optional } }
    private var others: [ProviderGuide] { available.filter(\.optional) }
    /// La prima chiave consigliata che manca si apre da sola: si parte subito dal passo 1.
    private var firstMissing: String? { main.first { !model.hasKey($0.id) }?.id }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPage(L("Chiavi API")) {
                Text("Ogni chiave aggiunge voci al consiglio. Le tre consigliate sono gratuite e non chiedono la carta di credito. Claude usa il tuo abbonamento e non ha bisogno di chiavi.")
                    .foregroundStyle(Brand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)

                SettingsSection(L("Gratuite, consigliate")) {
                    ForEach(main) { g in
                        ProviderKeyRow(guide: g, openByDefault: g.id == firstMissing, model: model, ui: ui)
                    }
                }

                if !others.isEmpty {
                    SettingsSection(L("Facoltative"), footer: L("Servono solo se vuoi altre voci nel consiglio.")) {
                        ForEach(others) { g in
                            ProviderKeyRow(guide: g, openByDefault: false, model: model, ui: ui)
                        }
                    }
                }

                Label {
                    Text("Le chiavi restano solo su questo Mac, nel Portachiavi di macOS (voce “Krites – API keys” in Accesso Portachiavi).")
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lock")
                }
                .font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText)
            }

            SettingsBar {
                Text(String(format: L("%d di %d provider configurati"), model.configuredCount, model.providers.count))
                    .foregroundStyle(Brand.secondaryText)
                if let error = ui.keysError {
                    Text(error).foregroundStyle(Brand.danger).lineLimit(1).textSelection(.enabled)
                }
                Spacer()
                // Senza Esc: nei campi Esc deve solo annullare la modifica, non chiudere e perdere tutto.
                if model.saving {
                    ProgressView().controlSize(.small)
                    Text(L("Salvataggio…")).foregroundStyle(Brand.secondaryText)
                }
                Button("Annulla") { model.reload(); close() }
                    .buttonStyle(.brand)
                    .disabled(model.saving)
                Button("Salva e attiva") {
                    Task {
                        do { try await model.save(); ui.keysError = nil; close() } catch { ui.keysError = error.localizedDescription }
                    }
                }
                .buttonStyle(.brandProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.dirty || model.saving)
            }
        }
    }
}

// MARK: - Pagina Informazioni

let projectURL = URL(string: "https://github.com/krites-mac/Krites")!
let websiteURL = URL(string: "https://krites-mac.github.io")!

struct AboutPage: View {
    private var version: String {
        let info = Bundle.main.infoDictionary
        guard let v = info?["CFBundleShortVersionString"] as? String else { return L("di sviluppo") }
        if let b = info?["CFBundleVersion"] as? String, b != v { return "\(v) (\(b))" }
        return v
    }

    var body: some View {
        SettingsPage(L("Informazioni")) {
            HStack(spacing: 16) {
                CouncilLogo(size: 64)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Krites").font(Brand.Fonts.section)
                    Text(String(format: L("Versione %@"), version)).foregroundStyle(Brand.secondaryText).textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .combine)

            Text("Più modelli di intelligenza artificiale discutono la tua domanda in round, si criticano a vicenda e un giudice emette il verdetto. Chiavi e discussioni restano su questo Mac.")
                .foregroundStyle(Brand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            SettingsSection(L("Collegamenti")) {
                SettingsRow(L("Sito web"), detail: L("Presentazione, download e guida")) {
                    Button("Apri il sito…") { NSWorkspace.shared.open(websiteURL) }
                        .help(websiteURL.absoluteString)
                }
                SettingsRow(L("Progetto"), detail: L("Codice sorgente e novità")) {
                    // Pulsante come "Mostra nel Finder": stessa forma per entrambe le azioni della sezione.
                    // Ellissi: apre un'altra app (HIG Buttons ▸ Push buttons).
                    Button("Apri su GitHub…") { NSWorkspace.shared.open(projectURL) }
                        .help(projectURL.absoluteString)
                }
                SettingsRow(L("Cartella dati"), detail: L("Scelta dei modelli e cronologia delle discussioni")) {
                    Button("Mostra nel Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Paths.dataDir])
                    }
                }
            }
        }
    }
}

// MARK: - Navigazione

enum SettingsTab: Int, CaseIterable, Identifiable {
    case keys = 0, models = 1, general = 2, about = 3
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .general: L("Generale")
        case .keys: L("Chiavi API")
        case .models: L("Modelli")
        case .about: L("Informazioni")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .keys: "key"
        case .models: "person.2"  // person.3 è più largo della colonna da 20 pt e sporgeva a sinistra
        case .about: "info.circle"
        }
    }

}

/// Gruppi della barra laterale, nell'ordine in cui compaiono.
private let settingsGroups: [(title: String, tabs: [SettingsTab])] = [
    (L("Preferenze"), [.general]),
    (L("Consiglio"), [.keys, .models]),
    ("Krites", [.about]),
]

/// Pagina scelta; ricorda l'ultima aperta.
@MainActor
@Observable
final class SettingsNav {
    static let lastTabKey = "SettingsLastTab"
    var tab: SettingsTab {
        didSet {
            UserDefaults.standard.set(tab.rawValue, forKey: Self.lastTabKey)
            onTabChange?(tab)
        }
    }
    /// Per chi non è una vista SwiftUI (il titolo della finestra): avvisato a ogni cambio di pagina.
    @ObservationIgnored var onTabChange: ((SettingsTab) -> Void)?

    init() {
        tab = SettingsTab(rawValue: UserDefaults.standard.integer(forKey: Self.lastTabKey)) ?? .keys
    }
}

/// "Riduci trasparenza" acceso ad app aperta: SwiftUI non rilegge `Brand.sidebarTint`, quindi il fondo
/// opaco lo mette la barra stessa (come `SidebarView`).
private struct OpaqueWhenReducedTransparency: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    func body(content: Content) -> some View {
        content.background {
            if reduceTransparency || DisplayOptions.opaque { Brand.sidebarTintOpaque.ignoresSafeArea() }
        }
    }
}

struct SettingsSidebar: View {
    var nav: SettingsNav
    /// Scheda sotto il puntatore: letta solo dai fondi delle righe (vedi `SidebarHover`).
    @State private var hover = SidebarHover<SettingsTab>()
    /// Dimensione delle righe di Impostazioni di Sistema ▸ Aspetto, come la barra laterale principale.
    @Environment(\.sidebarRowSize) private var rowSize

    var body: some View {
        let m = SidebarMetrics(rowSize)
        return VStack(spacing: 0) {
            List(selection: Binding<SettingsTab?>(get: { nav.tab }, set: { if let t = $0 { nav.tab = t } })) {
                ForEach(settingsGroups, id: \.title) { group in
                    let tabs = group.tabs
                    if !tabs.isEmpty {
                        Section {
                            ForEach(tabs) { t in
                                // Come la barra laterale principale: 14 pt a Media, icona del colore del testo.
                                // Colonna dell'icona di larghezza fissa (20 pt a Media): testi allineati; i simboli devono starci (niente person.3).
                                Label {
                                    Text(t.title)
                                } icon: {
                                    Image(systemName: t.symbol).frame(width: m.value(20))
                                }
                                    .font(m.body)
                                    .foregroundStyle(Brand.text)
                                    .padding(.vertical, m.value(4))
                                    .tag(t)
                                    .listItemTint(.fixed(Brand.text))
                                    .listRowBackground(SidebarRowBackground(id: t, selected: nav.tab == t, hover: hover))
                                    .background(SystemHighlightRemover(selected: nav.tab == t))
                                    .onHover { hover.set(t, $0) }
                                    .onDisappear { hover.set(t, false) }
                            }
                        } header: {
                            SidebarSectionHeader(title: group.title)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .tint(Brand.accent)
            // La lista non deve toccare la barra del titolo: scorrendoci sotto, macOS 26 vi dipinge
            // una fascia opaca (bianca nel chiaro) diversa dal resto della barra laterale.
            .padding(.top, 1)
        }
    }
}

/// `GET /api/selection` manda `pending: true` quando la selezione è salvata ma il motore, rimasto in attesa della
/// fine di una discussione, non è ancora ripartito. Solo il campo che interessa; `SelectionDTO` non cambia.
struct PendingSelectionFlag: Decodable, Equatable {
    var pending: Bool?
}

/// Nota sopra la scheda Modelli: le modifiche salvate valgono dal riavvio del motore, che l'app ha rimandato.
private struct PendingSelectionNote: View {
    var model: ModelsModel
    @State private var pending = false

    var body: some View {
        Group {
            if pending {
                HStack(spacing: 10) {
                    Image(systemName: "info.circle").foregroundStyle(.secondary)
                    Text(L("Le modifiche ai modelli sono salvate e valgono dal riavvio del motore."))
                        .font(.callout)
                    Spacer(minLength: 8)
                    Button(L("Riavvia ora")) {
                        NSApp.sendAction(Selector(("restartServer:")), to: NSApp.delegate, from: nil)
                    }
                    .buttonStyle(.brand)
                    .help(L("Interrompe la discussione in corso."))
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.5))
                .accessibilityElement(children: .combine)
            }
        }
        .task(id: model.dirty) {
            // Controllo all'apertura e dopo ogni salvataggio, poi finché la scheda è visibile.
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func refresh() async {
        let value = (try? JSONDecoder().decode(PendingSelectionFlag.self,
                        from: await Engine.call(model.port(), "GET", "/api/selection", timeout: 5)))?.pending ?? false
        if value != pending { pending = value }
    }
}

struct SettingsDetail: View {
    var nav: SettingsNav
    let keys: SettingsModel
    let models: ModelsModel
    let ui: SettingsPageState
    let close: () -> Void

    var body: some View {
        Group {
            switch nav.tab {
            case .general: GeneralPage(ui: ui)
            case .keys: SettingsView(model: keys, ui: ui, close: close)
            case .models:
                VStack(spacing: 0) {
                    PendingSelectionNote(model: models)
                    ModelsTab(model: models, ui: ui, close: close)
                }
            case .about: AboutPage()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Niente .tint esplicito: i pulsanti restano neutri (testo scuro, come Claude); interruttori e
        // pulsante principale prendono comunque l'accento da AccentColor.
    }
}

// MARK: - Finestra

/// Dimensione fissa della finestra (HIG Impostazioni: non ridimensionabile); le pagine scorrono.
let settingsWindowSize = CGSize(width: 820, height: 600)
private let settingsSidebarWidth: CGFloat = 200

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private let nav = SettingsNav()
    private let ui = SettingsPageState()
    let model = SettingsModel()
    let models: ModelsModel

    init(port: @escaping () -> Int) {
        models = ModelsModel(port: port)
        super.init()
    }

    private func makeWindow() -> NSWindow {
        // performClose passa da windowShouldClose: dopo "Salva e attiva" in una pagina si chiede
        // comunque delle modifiche non salvate nell'altra.
        let close: () -> Void = { [weak self] in self?.window?.performClose(nil) }

        let sidebarVC = NSHostingController(rootView: SettingsSidebar(nav: nav).modifier(OpaqueWhenReducedTransparency()).background(Brand.sidebarTint.ignoresSafeArea()).rebuildOnAppearanceChange())
        let detailVC = NSHostingController(rootView: SettingsDetail(nav: nav, keys: model, models: models, ui: ui, close: close).rebuildOnAppearanceChange())
        // Solo il vincolo di dimensione massima: con [] la vista SwiftUI resta fuori da Auto Layout
        // e alla prima apertura gli interruttori comparivano senza pomello; con il predefinito
        // .standardBounds (anche minimo e dimensione ideale) la pagina Modelli allargava la finestra.
        sidebarVC.sizingOptions = [.maxSize]
        detailVC.sizingOptions = [.maxSize]

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = settingsSidebarWidth
        sidebarItem.maximumThickness = settingsSidebarWidth
        sidebarItem.canCollapse = false
        let detailItem = NSSplitViewItem(viewController: detailVC)
        detailItem.minimumThickness = settingsWindowSize.width - settingsSidebarWidth - 40

        let split = NSSplitViewController()
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(detailItem)

        // Niente Riduci né Zoom, finestra non ridimensionabile (HIG Impostazioni).
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: settingsWindowSize),
                         styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        // Come Impostazioni di Sistema: il titolo della finestra è il pannello aperto (anche nel menu Finestra).
        w.title = nav.tab.title
        nav.onTabChange = { [weak w] t in w?.title = t.title }
        w.delegate = self
        // Sfondo di marchio sotto tutta la finestra, come nella finestra principale.
        let root = NSViewController()
        root.view = NSView()
        let backdrop = NSHostingView(rootView: BrandBackground(pictured: false))
        root.addChild(split)
        for v in [backdrop, split.view] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.view.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: root.view.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: root.view.trailingAnchor),
                v.topAnchor.constraint(equalTo: root.view.topAnchor),
                v.bottomAnchor.constraint(equalTo: root.view.bottomAnchor),
            ])
        }
        w.contentViewController = root
        // Toolbar vuota e non personalizzabile: dà la barra del titolo unificata sopra la barra laterale.
        let toolbar = NSToolbar(identifier: "SettingsToolbar")
        toolbar.allowsUserCustomization = false
        toolbar.displayMode = .iconOnly
        w.toolbar = toolbar
        w.toolbarStyle = .unified
        w.setContentSize(settingsWindowSize)
        w.isReleasedWhenClosed = false
        w.center()
        w.setFrameAutosaveName("SettingsWindow")
        return w
    }

    // MARK: Chiusura con modifiche non salvate

    var hasUnsavedChanges: Bool { model.dirty || models.dirty }

    /// Come nei documenti delle app Mac: chiudendo con modifiche si chiede se salvarle.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Salvataggio in corso (può attendere la password del Portachiavi): si chiude solo a scrittura finita.
        if model.saving || ui.modelsSaving { NSSound.beep(); return false }
        guard hasUnsavedChanges else { return true }
        askToSave { [weak self] ok in if ok { self?.window?.close() } }   // close() non ripassa da qui
        return false
    }

    /// ⌘Q con modifiche non salvate: la stessa domanda della chiusura, sulla finestra delle
    /// Impostazioni. Con `.terminateLater` sarà `reply` a dire se uscire (sempre dopo il ritorno).
    func shouldTerminate(reply: @escaping (Bool) -> Void) -> NSApplication.TerminateReply {
        if model.saving || ui.modelsSaving {
            window?.makeKeyAndOrderFront(nil)
            NSSound.beep()
            return .terminateCancel
        }
        guard hasUnsavedChanges, let w = window, w.isVisible || w.isMiniaturized else { return .terminateNow }
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil)
        // Domanda già aperta (dalla chiusura della finestra): si annulla subito, senza `reply`
        // sincrono che arriverebbe prima di .terminateLater e lascerebbe l'app in attesa.
        guard w.attachedSheet == nil else { return .terminateCancel }
        askToSave(reply)
        return .terminateLater
    }

    /// `done(true)`: modifiche salvate o scartate; `done(false)`: annullato o salvataggio non riuscito.
    private func askToSave(_ done: @escaping (Bool) -> Void) {
        guard let w = window, w.attachedSheet == nil else { done(false); return }
        let alert = NSAlert()
        alert.messageText = L("Vuoi salvare le modifiche alle Impostazioni?")
        alert.informativeText = L("Se non le salvi, le modifiche andranno perse.")
        alert.addButton(withTitle: L("Salva"))
        let discard = alert.addButton(withTitle: L("Non salvare"))
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        let cancel = alert.addButton(withTitle: L("Annulla"))
        cancel.keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: w) { [weak self] response in
            guard let self else { return done(false) }
            switch response {
            case .alertFirstButtonReturn: self.save(done)
            case .alertSecondButtonReturn: self.discard(); done(true)
            default: done(false)
            }
        }
    }

    /// Salva le pagine con modifiche; se un salvataggio non riesce la finestra resta aperta
    /// sulla pagina dell'errore.
    private func save(_ done: @escaping (Bool) -> Void) {
        Task {
            if model.dirty {
                do {
                    try await model.save()
                    ui.keysError = nil
                } catch {
                    ui.keysError = error.localizedDescription
                    nav.tab = .keys
                    return done(false)
                }
            }
            guard models.dirty else { return done(true) }
            ui.modelsSaving = true
            do {
                try await models.save()
                ui.modelsError = nil
                ui.modelsSaving = false
                done(true)
            } catch {
                ui.modelsError = error.localizedDescription
                ui.modelsSaving = false
                nav.tab = .models
                done(false)
            }
        }
    }

    private func discard() {
        model.reload()
        models.dirty = false   // alla prossima apertura show() ricarica i modelli dal motore
    }

    /// Il motore è (ri)partito: se le Impostazioni sono aperte si ricaricano i modelli,
    /// così "Motore non pronto" non resta a schermo dopo l'avvio.
    func engineStarted() {
        guard window?.isVisible == true else { return }
        Task { await models.load() }
    }

    func show(tab: SettingsTab? = nil) {
        if window == nil { window = makeWindow() }
        if let tab { nav.tab = tab }
        // Finestra già aperta (⌘, o "Aggiungi modelli…"): ricaricare cancellerebbe una chiave
        // appena incollata o una scelta di modelli non ancora salvata.
        // Minimizzata conta come aperta: le modifiche non salvate sono ancora lì.
        if window?.isVisible != true && window?.isMiniaturized != true {
            model.reload()
            ui.reset()
            Task { await models.load() }
        }
        window?.makeKeyAndOrderFront(nil)
        // Nessun campo attivo all'apertura: né la ricerca della barra laterale né una chiave.
        window?.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    var hasAnyKey: Bool { model.configuredCount > 0 }
    /// `f(hasAnyKey)` quando la lettura del Portachiavi è finita.
    func whenKeysLoaded(_ f: @escaping (Bool) -> Void) {
        model.whenLoaded { [weak self] in f(self?.hasAnyKey ?? false) }
    }
}
