// Scheda "Modelli": il consiglio è fatto di voci, una per famiglia di modelli
// (Claude, Gemini, GPT-OSS, Qwen…). Per ogni voce il modello è "Automatico"
// (il motore sceglie il migliore che risponde, le altre varianti fanno da riserva)
// oppure un modello fisso scelto dall'utente.

import AppKit
import SwiftUI

// MARK: - Dati scambiati con il motore

struct CatalogItem: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let created: Double?
    let context: Int?
    let free: Bool?
    let freeNote: String?
    let description: String?
    let score: Double
    let recommended: Bool
    let family: String?
    let familyLabel: String?
}

struct ProviderInfo: Decodable, Identifiable, Hashable {
    let id: String
    let name: String
    let hasKey: Bool
}

struct SelModel: Codable, Identifiable, Equatable {
    var id: String
    var label: String
    var kind: String
    var provider: String?
    var model: String
    var fallback: [String]?
    var `default`: Bool?
    var family: String?
}

struct SelectionDTO: Codable, Equatable {
    var auto: Bool
    var models: [SelModel]
}

struct HealthDTO: Decodable, Equatable {
    let status: String
    let using: String?
    let note: String?
    let chain: [String]?
    /// Codice stabile della nota e suoi argomenti (additivi: motori più vecchi non li mandano).
    let noteCode: String?
    let noteArgs: [String]?

    enum CodingKeys: String, CodingKey {
        case status, using, note, chain
        case noteCode = "note_code", noteArgs = "note_args"
    }

    /// Nota tradotta (ripiego: il testo italiano del motore).
    var noteText: String? { note.map { HealthNote.text(code: noteCode, args: noteArgs, raw: $0) } }
}

private struct ModelsResponse: Decodable {
    /// `kind` (additivo): "openai" o la CLI in abbonamento ("claude-cli", "codex-cli", "copilot-cli").
    struct Item: Decodable { let id: String; let health: HealthDTO; let kind: String? }
    let models: [Item]
    let checking: Bool?
}

/// Una CLI in abbonamento (`GET /api/cli`): tutti i campi tranne `kind` sono opzionali (motori più vecchi o più nuovi).
struct CliInfo: Decodable, Identifiable, Equatable {
    struct Voice: Decodable, Equatable { let id: String?; let label: String?; let model: String? }
    let kind: String
    let label: String?
    let bin: String?
    let installed: Bool?
    /// Comando di accesso deciso dal motore (es. `codex login`): l'app non ne inventa.
    let login: String?
    /// Percorso trovato del binario (anche fuori dal PATH della shell).
    let path: String?
    /// "ok" / "missing" dall'esito delle ultime chiamate del motore, "unknown" senza chiamate.
    let auth: String?
    let voice: Voice?
    var id: String { kind }
    var name: String { label ?? bin ?? kind }
}

private struct CliListResponse: Decodable { let clis: [CliInfo]? }

/// Stato mostrato per una CLI: sempre a parole, il simbolo aiuta solo.
enum CliState {
    case notInstalled, needsLogin, unverified, ready
    var text: String {
        switch self {
        case .notInstalled: return L("Non installata")
        case .needsLogin: return L("Da collegare")
        case .unverified: return L("Installata")
        case .ready: return L("Pronta")
        }
    }
    /// Codice di stato per `StatusLabel` (stessi simboli delle voci).
    var status: String {
        switch self {
        case .notInstalled: return "nokey"
        case .needsLogin: return "auth"
        case .unverified: return "unchecked"
        case .ready: return "ok"
        }
    }
}

struct ProbeDTO: Decodable, Equatable {
    let status: String
    let ms: Int
    let message: String?
}

/// Una famiglia di modelli di un provider, ricavata dal catalogo.
struct ModelFamily: Identifiable {
    let id: String          // valore di `family`
    let label: String
    let items: [CatalogItem] // in ordine di score decrescente: il primo è il migliore
    var best: CatalogItem { items[0] }
    var isFree: Bool { items.contains { $0.free != false } }
}

let autoModel = "auto"
let claudeVariants: [(id: String, name: String)] = [("sonnet", "Sonnet"), ("opus", "Opus"), ("haiku", "Haiku")]

private func familyKey(_ item: CatalogItem) -> String { item.family ?? item.id }

// MARK: - Modello

@MainActor
@Observable
final class ModelsModel {
    var providers: [ProviderInfo] = []
    var provider = ""
    var catalogs: [String: [CatalogItem]] = [:]
    var catalogError: String?
    var loadingCatalog = false
    var selection = SelectionDTO(auto: true, models: [])
    var health: [String: HealthDTO] = [:]
    var checking = false
    var probes: [String: ProbeDTO] = [:]
    var probing: Set<String> = []
    var onlyFree = true
    var search = ""
    var dirty = false
    var engineError: String?
    var clis: [CliInfo] = []
    /// CLI per cui l'utente ha aperto l'accesso nel Terminale: un "missing" vecchio non vale più come certezza.
    var loginOpened: Set<String> = []
    var loginError: String?

    let port: () -> Int
    @ObservationIgnored var onSaved: (() -> Void)?

    init(port: @escaping () -> Int) { self.port = port }

    private func get<T: Decodable>(_ path: String, as: T.Type) async throws -> T {
        try JSONDecoder().decode(T.self, from: await Engine.call(port(), "GET", path))
    }

    private func send(_ method: String, _ path: String, body: Data) async throws -> Data {
        try await Engine.call(port(), method, path, body: body)
    }

    func load() async {
        engineError = nil
        do {
            providers = try await get("/api/providers", as: [ProviderInfo].self)
            selection = try await get("/api/selection", as: SelectionDTO.self)
            dirty = false
            await loadClis()
            await refreshHealth()
            // Aperta durante il controllo d'avvio: senza questa attesa lo stato resterebbe "in corso" anche a controllo finito.
            if checking { Task { await watchHealth() } }
            if provider.isEmpty || !providers.contains(where: { $0.id == provider && $0.hasKey }) {
                provider = providers.first(where: \.hasKey)?.id ?? ""
            }
            await loadCatalog()
            // Cataloghi dei provider usati dalle voci: servono ai menu "Modello".
            let used = Set(selection.models.compactMap(\.provider))
            for p in used where p != provider && providers.contains(where: { $0.id == p && $0.hasKey }) {
                await ensureCatalog(p)
            }
        } catch {
            engineError = L("Il motore non è pronto. Riprova tra qualche secondo.")
        }
    }

    func refreshHealth() async {
        guard let r = try? await get("/api/models", as: ModelsResponse.self) else { return }
        health = Dictionary(r.models.map { ($0.id, $0.health) }, uniquingKeysWith: { a, _ in a })
        checking = r.checking ?? false
    }

    /// "Aggiorna stato": il motore riprova davvero ogni voce; si rilegge lo stato finché il controllo è in corso.
    /// Il motore dà a ogni voce un tempo massimo (90 s), ma più voci dello stesso provider si controllano in sequenza:
    /// si attende fino a 10 minuti e, se il motore non risponde per 5 letture di fila, ci si ferma (lo spinner non resta acceso).
    func recheckHealth() async {
        await loadClis()
        _ = try? await send("POST", "/api/health", body: Data("{}".utf8))
        await watchHealth()
    }

    /// Rilegge lo stato finché il controllo è in corso (anche se è partito da solo, all'avvio).
    func watchHealth() async {
        var failures = 0
        for _ in 0..<300 {
            if let r = try? await get("/api/models", as: ModelsResponse.self) {
                failures = 0
                health = Dictionary(r.models.map { ($0.id, $0.health) }, uniquingKeysWith: { a, _ in a })
                checking = r.checking ?? false
            } else {
                failures += 1
                if failures >= 5 { checking = false; break }
            }
            if !checking { break }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Catalogo del provider scelto nella sezione "Aggiungi una voce".
    var catalog: [CatalogItem] { catalogs[provider] ?? [] }

    func loadCatalog(fresh: Bool = false) async {
        guard !provider.isEmpty else { return }
        let p = provider
        loadingCatalog = true
        catalogError = nil
        defer { loadingCatalog = false }
        do {
            catalogs[p] = try await get("/api/catalog/\(p)\(fresh ? "?fresh=1" : "")", as: [CatalogItem].self)
        } catch {
            if catalogs[p] == nil { catalogs[p] = [] }
            catalogError = error.localizedDescription
        }
    }

    /// Carica (una volta sola) il catalogo di un provider, senza mostrare errori.
    func ensureCatalog(_ p: String) async {
        guard catalogs[p] == nil else { return }
        if let list = try? await get("/api/catalog/\(p)", as: [CatalogItem].self) { catalogs[p] = list }
    }

    /// Famiglie del provider scelto, filtrate, ordinate per score del modello migliore.
    var visibleFamilies: [ModelFamily] {
        var order: [String] = []
        var groups: [String: [CatalogItem]] = [:]
        for item in catalog {
            let k = familyKey(item)
            if groups[k] == nil { order.append(k) }
            groups[k, default: []].append(item)
        }
        var list = order.map { k -> ModelFamily in
            let items = groups[k]!.sorted { $0.score > $1.score }
            return ModelFamily(id: k, label: items.first?.familyLabel ?? items[0].name, items: items)
        }
        if onlyFree { list = list.filter(\.isFree) }
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter { f in
                f.label.lowercased().contains(q) || f.id.lowercased().contains(q)
                    || f.items.contains { $0.id.lowercased().contains(q) || $0.name.lowercased().contains(q) }
            }
        }
        list.sort { $0.best.score > $1.best.score }
        return list
    }

    /// Varianti di una famiglia nel catalogo di un provider (per il menu "Modello" di una voce).
    func variants(provider p: String?, family: String?) -> [CatalogItem] {
        guard let p, let family else { return [] }
        return (catalogs[p] ?? []).filter { familyKey($0) == family }
    }

    func modelName(_ id: String, provider p: String?) -> String {
        if p == nil { return claudeVariants.first { $0.id == id }?.name ?? id }
        return catalogs[p ?? ""]?.first { $0.id == id }?.name ?? id
    }

    func probeKey(_ provider: String, _ model: String) -> String { "\(provider)/\(model)" }

    func probe(_ item: CatalogItem) {
        let key = probeKey(provider, item.id)
        probing.insert(key)
        let prov = provider
        Task {
            defer { probing.remove(key) }
            let body = try? JSONSerialization.data(withJSONObject: ["provider": prov, "model": item.id])
            if let data = try? await send("POST", "/api/probe", body: body ?? Data()),
               let r = try? JSONDecoder().decode(ProbeDTO.self, from: data) {
                probes[key] = r
            } else {
                probes[key] = ProbeDTO(status: "error", ms: 0, message: L("motore non raggiungibile"))
            }
        }
    }

    func isVoice(_ f: ModelFamily) -> Bool {
        selection.models.contains { $0.provider == provider && $0.family == f.id }
    }

    func addFamily(_ f: ModelFamily) {
        guard !isVoice(f) else { return }
        let clean = { (s: String) in s.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression) }
        let base = clean(f.id)
        var id = base
        if selection.models.contains(where: { $0.id == id }) { id = "\(base)-\(clean(provider))" }
        let alt = id
        var n = 2
        while selection.models.contains(where: { $0.id == id }) { id = "\(alt)-\(n)"; n += 1 }
        selection.models.append(SelModel(id: id, label: String(f.label.prefix(40)), kind: "openai",
                                         provider: provider, model: autoModel, fallback: nil,
                                         default: true, family: f.id))
        dirty = true
        Task { await ensureCatalog(provider) }
    }

    func remove(_ m: SelModel) {
        selection.models.removeAll { $0.id == m.id }
        dirty = true
    }

    /// CLI in abbonamento: se la lettura non riesce la sezione resta vuota (le voci restano gestibili).
    func loadClis() async {
        clis = (try? await get("/api/cli", as: CliListResponse.self))?.clis ?? []
    }

    func cliState(_ c: CliInfo) -> CliState {
        guard c.installed == true else { return .notInstalled }
        switch c.auth {
        case "ok": return .ready
        case "missing": return loginOpened.contains(c.kind) ? .unverified : .needsLogin
        default: return .unverified
        }
    }

    func hasVoice(kind: String) -> Bool { selection.models.contains { $0.kind == kind } }

    /// Aggiunge la voce proposta dal motore (disattivata: "Preselezionata" la sceglie l'utente).
    func addCli(_ c: CliInfo) {
        guard !hasVoice(kind: c.kind) else { return }
        if c.kind == "claude-cli" { addClaude(); return }
        let base = c.voice?.id ?? c.kind
        var id = base
        var n = 2
        while selection.models.contains(where: { $0.id == id }) { id = "\(base)-\(n)"; n += 1 }
        selection.models.append(SelModel(id: id, label: c.voice?.label ?? c.name, kind: c.kind, provider: nil,
                                         model: c.voice?.model ?? autoModel, fallback: nil, default: false, family: nil))
        dirty = true
    }

    /// "Accedi…": apre nel Terminale il comando di accesso dato dal motore, in uno script `.command` temporaneo
    /// (solo per l'utente). Con il percorso trovato dal motore la sua cartella va nel PATH: la CLI può stare fuori
    /// dal PATH della shell (nvm, Volta…).
    func openLogin(_ c: CliInfo) {
        loginError = nil
        guard let command = c.login?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty else { return }
        let quote = { (s: String) in "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        var lines = ["#!/bin/zsh -l", "clear"]
        if let p = c.path, p.hasPrefix("/") {
            lines.append("export PATH=\(quote((p as NSString).deletingLastPathComponent)):\"$PATH\"")
        }
        lines.append(command)
        let safeKind = c.kind.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("krites-accesso-\(safeKind).command")
        do {
            try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        } catch {
            loginError = String(format: L("Non riesco a preparare il comando di accesso: %@"), error.localizedDescription)
            return
        }
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            let kind = c.kind
            Task { @MainActor in
                if let error {
                    self.loginError = String(format: L("Il Terminale non si apre: %@"), error.localizedDescription)
                } else {
                    self.loginOpened.insert(kind) // solo se il Terminale si è aperto davvero
                }
            }
        }
    }

    func addClaude() {
        guard !selection.models.contains(where: { $0.kind == "claude-cli" }) else { return }
        selection.models.insert(SelModel(id: "claude", label: "Claude", kind: "claude-cli", provider: nil,
                                         model: "sonnet", fallback: nil, default: false, family: nil), at: 0)
        dirty = true
    }

    func setDefault(_ m: SelModel, _ on: Bool) {
        guard let i = selection.models.firstIndex(where: { $0.id == m.id }) else { return }
        selection.models[i].default = on
        dirty = true
    }

    func setModel(_ m: SelModel, _ value: String) {
        guard let i = selection.models.firstIndex(where: { $0.id == m.id }), selection.models[i].model != value else { return }
        selection.models[i].model = value
        dirty = true
    }

    func setAuto(_ on: Bool) {
        selection.auto = on
        dirty = true
    }

    /// Provider di una voce; le voci in abbonamento non hanno provider e prendono il nome dal tipo.
    func providerName(_ id: String?, kind: String? = nil) -> String {
        if id == nil {
            switch kind {
            case "codex-cli": return L("Abbonamento ChatGPT (Codex CLI)")
            case "copilot-cli": return L("Abbonamento GitHub Copilot (Copilot CLI)")
            default: break
            }
        }
        guard let id else { return L("Abbonamento Claude (Claude Code)") }
        return providers.first { $0.id == id }?.name ?? id
    }

    func save() async throws {
        let data = try JSONEncoder().encode(selection)
        _ = try await send("PUT", "/api/selection", body: data)
        dirty = false
        onSaved?()
    }
}

// MARK: - Interfaccia

/// Simbolo e colore di uno stato: il colore sta solo sul simbolo, il significato nel testo.
private func statusSymbol(_ s: String?) -> (String, Color) {
    switch s {
    case "ok": return ("checkmark.circle.fill", Brand.success)
    case "checking": return ("clock", Brand.secondaryText)
    case "busy": return ("hourglass", Brand.warning)
    case "nokey": return ("key", Brand.secondaryText)
    case "down", "quota", "gone", "auth", "error": return ("xmark.circle.fill", Brand.danger)
    default: return ("circle.dashed", Brand.secondaryText)
    }
}

private func statusText(_ h: HealthDTO?) -> String {
    switch h?.status {
    case "ok": return L("Risponde")
    case "checking": return L("Verifica in corso")
    case "busy": return L("Sovraccarico")
    case "down": return L("Non risponde")
    case "quota": return L("Quota esaurita")
    case "gone": return L("Ritirato dal provider")
    case "auth": return L("Chiave non valida")
    case "error": return L("Errore")
    case "nokey": return L("Manca la chiave")
    default: return L("Non verificato")
    }
}

private func probeText(_ p: ProbeDTO) -> String {
    switch p.status {
    case "ok": return String(format: L("Risponde in %@ s"), String(format: "%.1f", Double(p.ms) / 1000))
    case "busy": return L("Sovraccarico ora, riprova più tardi")
    case "quota": return L("Non incluso nel piano gratuito o quota esaurita")
    case "gone": return L("Non disponibile per il tuo account")
    case "auth": return L("Chiave non valida")
    default: return String(format: L("Non risponde: %@"), p.message ?? L("errore sconosciuto"))
    }
}

private func shortContext(_ n: Int?) -> String? {
    guard let n, n > 0 else { return nil }
    return n >= 1_000_000 ? String(format: L("%dM token"), n / 1_000_000) : String(format: L("%dk token"), n / 1000)
}

/// Mese nella lingua dell'interfaccia; il formatter è creato una volta sola (costoso da allocare a ogni riga).
private let monthFormatter: DateFormatter = {
    let f = DateFormatter()
    f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "it")
    f.dateFormat = "MMM yyyy"
    return f
}()

private func dateText(_ s: Double?) -> String? {
    guard let s, s > 0 else { return nil }
    return monthFormatter.string(from: Date(timeIntervalSince1970: s))
}

/// Stato con simbolo + testo.
private struct StatusLabel: View {
    let text: String
    let status: String?
    var body: some View {
        let (symbol, color) = statusSymbol(status)
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol).foregroundStyle(color)
        }
        .fixedSize()
    }
}

/// Etichetta di contenuto del catalogo: testo sempre presente, sfondo neutro, colore solo sul simbolo.
struct Badge: View {
    enum Kind { case free, paid, unknown, recommended }
    let kind: Kind

    private var text: String {
        switch kind {
        case .free: return L("Gratis")
        case .paid: return L("A pagamento")
        case .unknown: return L("Costo da verificare")
        case .recommended: return L("Consigliato")
        }
    }

    private var symbol: (String, Color) {
        switch kind {
        case .free: return ("gift", Brand.success)
        case .paid: return ("creditcard", Brand.warning)
        case .unknown: return ("questionmark.circle", Brand.secondaryText)
        case .recommended: return ("star.fill", Brand.accent)
        }
    }

    var body: some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol.0).foregroundStyle(symbol.1).imageScale(.small)
        }
        .font(Brand.Fonts.smallMedium)
        // Testo pieno anche dentro contesti in grigio (titolo di sezione): contrasto sul fondo tenue.
        .foregroundStyle(Brand.text)
        .padding(.horizontal, 7).padding(.vertical, 2)
        .background(.fill.tertiary, in: Capsule())
        .fixedSize()
    }

    static func cost(_ free: Bool?) -> Badge {
        switch free {
        case .some(true): return Badge(kind: .free)
        case .some(false): return Badge(kind: .paid)
        case .none: return Badge(kind: .unknown)
        }
    }
}

/// Campo di ricerca nello stile della barra laterale (come Claude): lente, testo 14 pt, ✕ per svuotarlo,
/// fondo grigio arrotondato. Esc svuota il campo.
struct BrandSearchField: View {
    @Binding var text: String
    let prompt: String
    var focus: FocusState<Bool>.Binding?
    var onEscapeEmpty: (() -> Void)?
    /// Altezza fissa della variante della barra laterale principale (angoli 12 e bordo, come la riga a riposo).
    var height: CGFloat?
    @FocusState private var ownFocus: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .frame(width: 18)
            field
                .textFieldStyle(.plain)
                .accessibilityLabel(prompt)
                .onExitCommand {
                    if text.isEmpty { onEscapeEmpty?() } else { text = "" }
                }
            if !text.isEmpty || onEscapeEmpty != nil {
                Button { if text.isEmpty { onEscapeEmpty?() } else { text = "" } } label: {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(Brand.secondaryText)
                }
                .buttonStyle(.plain)
                .help("Svuota")
                .accessibilityLabel("Svuota")
            }
        }
        .font(Brand.Fonts.body)
        .foregroundStyle(Brand.text)
        .padding(.horizontal, height == nil ? 8 : 10).padding(.vertical, height == nil ? 7 : 0)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(height == nil ? Brand.hover : Brand.chipFill))
        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(height == nil ? .clear : Brand.hairline, lineWidth: 1).allowsHitTesting(false))
    }

    private var radius: CGFloat { height == nil ? 8 : 12 }

    @ViewBuilder private var field: some View {
        if let focus {
            TextField(prompt, text: $text).focused(focus)
        } else {
            TextField(prompt, text: $text).focused($ownFocus)
        }
    }
}

struct ModelsTab: View {
    @Bindable var model: ModelsModel
    var ui: SettingsPageState
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let err = model.engineError {
                ContentUnavailableView {
                    Label("Motore non pronto", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(err)
                } actions: {
                    Button("Riprova") { Task { await model.load() } }
                        .buttonStyle(.brand)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                SettingsPage(L("Modelli")) {
                    councilSection
                    subscriptionsSection
                    catalogSection
                }
            }
            SettingsBar {
                let n = model.selection.models.count
                Text(String.localizedStringWithFormat(L("%d voci nel consiglio"), n)).foregroundStyle(Brand.secondaryText)
                if let saveError = ui.modelsError {
                    Text(saveError).foregroundStyle(Brand.danger).lineLimit(1).textSelection(.enabled)
                }
                Spacer()
                // Senza Esc: nel campo di ricerca Esc deve solo svuotarlo.
                // dirty = false subito: la chiusura non deve chiedere di salvare ciò che si annulla.
                Button("Annulla") { model.dirty = false; Task { await model.load() }; close() }
                    .buttonStyle(.brand)
                Button(ui.modelsSaving ? L("Salvataggio…") : L("Salva e attiva")) {
                    ui.modelsSaving = true
                    Task {
                        do { try await model.save(); ui.modelsError = nil; close() } catch { ui.modelsError = error.localizedDescription }
                        ui.modelsSaving = false
                    }
                }
                .buttonStyle(.brandProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!model.dirty || ui.modelsSaving)
            }
        }
    }

    // MARK: Voci del consiglio

    private var councilSection: some View {
        SettingsSection(L("Voci del consiglio"), footer: L("Ogni voce è una famiglia di modelli. Con “Automatico” l'app usa la variante migliore che risponde e tiene le altre come riserva. “Preselezionata” la include nelle nuove discussioni.")) {
            ForEach(model.selection.models) { m in voiceRow(m) }

            HStack(spacing: 8) {
                // "Aggiungi Claude" quando il motore non elenca le CLI (altrimenti c'è la riga in "Abbonamenti").
                if model.clis.isEmpty && !model.hasVoice(kind: "claude-cli") {
                    Button("Aggiungi Claude") { model.addClaude() }
                }
                Spacer()
                if model.checking {
                    ProgressView().controlSize(.small)
                    Text("Verifica dei modelli in corso…").foregroundStyle(Brand.secondaryText)
                }
                Button("Aggiorna stato") { Task { await model.recheckHealth() } }
                    .fixedSize()
            }

            SettingsRow(L("Scelta automatica all'avvio"),
                        detail: L("All'apertura l'app prova ogni voce; se un modello non risponde o è stato ritirato, passa a un'altra variante della stessa famiglia.")) {
                Toggle(L("Scelta automatica all'avvio"), isOn: Binding(get: { model.selection.auto }, set: { model.setAuto($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
        }
    }

    private func voiceDetail(_ m: SelModel, _ h: HealthDTO?) -> String {
        var parts = [model.providerName(m.provider, kind: m.kind)]
        let inUse = h?.using ?? h?.chain?.first ?? (m.model == autoModel ? nil : m.model)
        if let inUse { parts.append(String(format: L("In uso: %@"), model.modelName(inUse, provider: m.provider))) }
        let reserves = (h?.chain?.count ?? 0) - 1
        if reserves > 0 { parts.append(String.localizedStringWithFormat(L("%d riserve"), reserves)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func voiceRow(_ m: SelModel) -> some View {
        let h = model.health[m.id]
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.label).font(Brand.Fonts.bodyMedium).lineLimit(1)
                    Text(voiceDetail(m, h))
                        .font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText).textSelection(.enabled)
                }
                Spacer(minLength: 12)
                StatusLabel(text: statusText(h), status: h?.status)
            }
            if let note = h?.noteText {
                Text(note).font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            } else if h?.status == "nokey" {
                Text("Aggiungi la chiave API nel pannello “Chiavi API”.")
                    .font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText)
            }
            HStack(alignment: .center, spacing: 8) {
                Text("Modello")
                    .foregroundStyle(Brand.secondaryText)
                    .lineLimit(1)
                    .fixedSize()
                modelPicker(m)
                Spacer(minLength: 16)
                Toggle("Preselezionata", isOn: Binding(get: { m.default ?? false }, set: { model.setDefault(m, $0) }))
                    .toggleStyle(.checkbox)
                    .fixedSize()
                Button("Rimuovi", role: .destructive) { model.remove(m) }
                    .help(String(format: L("Togli %@ dal consiglio"), m.label))
                    .accessibilityLabel(String(format: L("Togli %@ dal consiglio"), m.label))
                    .fixedSize()
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            Button("Rimuovi dal consiglio", role: .destructive) { model.remove(m) }
        }
    }

    @ViewBuilder
    private func modelPicker(_ m: SelModel) -> some View {
        let binding = Binding(get: { m.model }, set: { model.setModel(m, $0) })
        if m.kind == "claude-cli" {
            Picker("Modello", selection: binding) {
                ForEach(claudeVariants, id: \.id) { Text($0.name).tag($0.id) }
                if !claudeVariants.contains(where: { $0.id == m.model }) { Text(m.model).tag(m.model) }
            }
            .labelsHidden().fixedSize()
        } else {
            let variants = model.variants(provider: m.provider, family: m.family)
            Picker("Modello", selection: binding) {
                Text("Automatico (consigliato)").tag(autoModel)
                if !variants.isEmpty { Divider() }
                ForEach(variants) { Text($0.name).tag($0.id) }
                // Modello fisso non (più) presente nel catalogo: resta selezionabile.
                if m.model != autoModel && !variants.contains(where: { $0.id == m.model }) {
                    Text(m.model).tag(m.model)
                }
            }
            .labelsHidden().fixedSize()
        }
    }

    // MARK: Abbonamenti (CLI)

    @ViewBuilder
    private var subscriptionsSection: some View {
        if !model.clis.isEmpty {
            SettingsSection(L("Abbonamenti"), footer: L("Queste voci usano il tuo abbonamento tramite la sua app a riga di comando, senza chiavi API. L'accesso si fa una volta nel Terminale con “Accedi…”; per Codex e Copilot l'app spegne comandi, file e ricerca web. Lo stato diventa “Pronta” dopo la prima risposta riuscita.")) {
                ForEach(model.clis) { c in cliRow(c) }
                if let err = model.loginError {
                    Text(err).font(Brand.Fonts.small).foregroundStyle(Brand.danger).textSelection(.enabled)
                }
            }
        }
    }

    private func cliDetail(_ c: CliInfo, _ state: CliState) -> String {
        switch state {
        case .notInstalled:
            return String(format: L("Installa “%@” e riapri questa scheda."), c.bin ?? c.name)
        case .needsLogin:
            return L("L'ultima richiesta ha chiesto l'accesso: usa “Accedi…”.")
        case .unverified:
            return L("Accesso non ancora verificato: se non l'hai fatto, usa “Accedi…”.")
        case .ready:
            return L("Collegata al tuo abbonamento.")
        }
    }

    private func cliRow(_ c: CliInfo) -> some View {
        let state = model.cliState(c)
        let added = model.hasVoice(kind: c.kind)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(c.name).font(Brand.Fonts.bodyMedium).lineLimit(1)
                    Text(model.providerName(nil, kind: c.kind))
                        .font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText)
                }
                Spacer(minLength: 12)
                StatusLabel(text: state.text, status: state.status)
            }
            Text(cliDetail(c, state))
                .font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .center, spacing: 8) {
                if let login = c.login, !login.isEmpty {
                    Text(login).font(.system(.body, design: .monospaced)).foregroundStyle(Brand.secondaryText)
                        .textSelection(.enabled).lineLimit(1)
                }
                Spacer(minLength: 16)
                Button("Accedi…") { model.openLogin(c) }
                    .help(String(format: L("Apre il Terminale con il comando di accesso di %@"), c.name))
                    .disabled(state == .notInstalled || (c.login ?? "").isEmpty)
                    .fixedSize()
                Button(added ? L("Nel consiglio") : L("Aggiungi al consiglio")) { model.addCli(c) }
                    .help(added ? String(format: L("%@ è già una voce del consiglio"), c.name)
                                : String(format: L("Aggiunge %@ alle voci del consiglio"), c.name))
                    .disabled(added || state == .notInstalled)
                    .fixedSize()
            }
        }
        .padding(.vertical, 4)
    }

    // MARK: Aggiungi una voce

    private var catalogSection: some View {
        SettingsSection(L("Aggiungi una voce"), footer: L("I modelli “Gratis” non costano nulla: con “Mostra solo modelli gratuiti” attivo vedi solo quelli. “Consigliato” è una stima basata su versione, data e dimensione del modello; usa “Prova” per sapere se un modello risponde davvero con il tuo account.")) {
            let withKey = model.providers.filter(\.hasKey)
            if withKey.isEmpty {
                Label {
                    Text("Nessun provider configurato. Aggiungi una chiave gratuita nel pannello “Chiavi API”.")
                } icon: {
                    Image(systemName: "key").foregroundStyle(Brand.secondaryText)
                }
                .foregroundStyle(Brand.secondaryText)
            } else {
                SettingsRow(L("Provider")) {
                    Picker("Provider", selection: $model.provider) {
                        ForEach(withKey) { p in Text(p.name).tag(p.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .onChange(of: model.provider) { _, _ in Task { await model.loadCatalog() } }
                }

                SettingsRow(L("Cerca")) {
                    BrandSearchField(text: $model.search, prompt: L("Cerca una famiglia o un modello"))
                        .frame(width: 280)
                }

                SettingsRow(L("Mostra solo modelli gratuiti")) {
                    Toggle(L("Mostra solo modelli gratuiti"), isOn: $model.onlyFree)
                        .toggleStyle(.switch)
                        .labelsHidden()
                }

                let families = model.visibleFamilies
                HStack(spacing: 8) {
                    if model.loadingCatalog {
                        ProgressView().controlSize(.small)
                        Text(String(format: L("Carico i modelli di %@…"), model.providerName(model.provider))).foregroundStyle(Brand.secondaryText)
                    } else if let e = model.catalogError {
                        Label {
                            Text(String(format: L("Catalogo non disponibile: %@"), e)).textSelection(.enabled)
                        } icon: {
                            Image(systemName: "xmark.octagon.fill").foregroundStyle(Brand.danger)
                        }
                    } else {
                        Text(String.localizedStringWithFormat(L("%d famiglie"), families.count))
                            .foregroundStyle(Brand.secondaryText)
                    }
                    Spacer()
                    Button("Ricarica catalogo") { Task { await model.loadCatalog(fresh: true) } }
                        .disabled(model.loadingCatalog)
                }

                if !model.loadingCatalog && model.catalogError == nil {
                    if families.isEmpty {
                        Text("Nessuna famiglia corrisponde alla ricerca o ai filtri.").foregroundStyle(Brand.secondaryText)
                    } else {
                        ForEach(families) { f in familyRow(f) }
                    }
                }
            }
        }
    }

    private func familyCost(_ f: ModelFamily) -> Badge {
        if f.items.contains(where: { $0.free == true }) { return Badge(kind: .free) }
        if f.items.allSatisfy({ $0.free == false }) { return Badge(kind: .paid) }
        return Badge(kind: .unknown)
    }

    @ViewBuilder
    private func familyRow(_ f: ModelFamily) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(f.label).font(Brand.Fonts.bodyMedium).lineLimit(1)
                        familyCost(f)
                        if f.best.recommended { Badge(kind: .recommended) }
                    }
                    Text(String(format: L("Migliore: %@"), f.best.name))
                        .font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText).lineLimit(1)
                }
                Spacer()
                if model.isVoice(f) {
                    Label {
                        Text("Nel consiglio")
                    } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Brand.success)
                    }
                    .foregroundStyle(Brand.secondaryText).fixedSize()
                } else {
                    Button("Aggiungi") { model.addFamily(f) }
                        .help(String(format: L("Aggiungi %@ come voce del consiglio"), f.label))
                        .accessibilityLabel(String(format: L("Aggiungi %@ come voce del consiglio"), f.label))
                        .fixedSize()
                }
            }
            WideDisclosure(title: String.localizedStringWithFormat(L("Mostra i %d modelli"), f.items.count),
                           isExpanded: Binding(
                get: { ui.modelsExpanded.contains("\(model.provider)/\(f.id)") },
                set: { on in
                    let k = "\(model.provider)/\(f.id)"
                    if on { ui.modelsExpanded.insert(k) } else { ui.modelsExpanded.remove(k) }
                })) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(f.items) { item in variantRow(item) }
                }
                .padding(.top, 6)
            }
        }
    }

    @ViewBuilder
    private func variantRow(_ item: CatalogItem) -> some View {
        let key = model.probeKey(model.provider, item.id)
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name).lineLimit(1)
                    Badge.cost(item.free)
                    if item.recommended { Badge(kind: .recommended) }
                }
                Text([item.id, dateText(item.created), shortContext(item.context)].compactMap { $0 }.joined(separator: " · "))
                    .font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText).textSelection(.enabled)
                if let note = item.freeNote {
                    Text(note).font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let p = model.probes[key] {
                    StatusLabel(text: probeText(p), status: p.status == "ok" ? "ok" : (p.status == "busy" ? "busy" : "error"))
                        .font(Brand.Fonts.small)
                }
            }
            .help(item.description ?? item.freeNote ?? "")
            Spacer()
            if model.probing.contains(key) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Prova in corso").font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText).lineLimit(1).fixedSize()
                }
            } else {
                Button("Prova") { model.probe(item) }
                    .buttonStyle(.brand)
                    .controlSize(.small)
                    .fixedSize()
                    .help("Manda una richiesta minima per vedere se risponde con il tuo account")
                    .accessibilityLabel(String(format: L("Prova %@"), item.name))
            }
        }
    }
}
