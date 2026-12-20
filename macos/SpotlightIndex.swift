// Discussioni cercabili in Spotlight: titolo, domanda e testo del verdetto (quando c'è). Un clic sul risultato
// apre la discussione (`application(_:continue:restorationHandler:)` in SystemIntegration.swift).
//
// Niente agganci nello store: l'indice si riallinea rileggendo la cronologia dal motore all'avvio e a ogni
// ricaricamento della barra laterale (fine di un dibattito, rinomina, eliminazione). La cronologia si legge intera,
// a pagine (`GET /api/debates?limit=&offset=`); solo le discussioni cambiate si rileggono per intero (verdetto) e si
// indicizzano a lotti. Lo stato indicizzato sta in `spotlight.json` nella cartella dati.
//
// Interruttore in Impostazioni ▸ Generale (`enabledKey`, acceso se non c'è): spento, l'indice del dominio di Krites
// si cancella e non si riallinea più; riacceso, si reindicizza tutto.

import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

@MainActor
final class SpotlightIndex {
    static let shared = SpotlightIndex()

    /// Con `COUNCIL_DATA` (prove) un dominio a parte: i risultati di prova non aprono id della cronologia reale.
    private static let domain: String = {
        let custom = ProcessInfo.processInfo.environment["COUNCIL_DATA"] ?? ""
        return custom.isEmpty ? "discussions" : "discussions-test"
    }()
    /// Preferenza "Mostra le discussioni in Spotlight" (`UserDefaults`); assente = accesa.
    static let enabledKey = "SpotlightEnabled"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    /// Discussioni per pagina della cronologia (il motore ne accetta fino a 500).
    private static let pageSize = 200
    /// Elementi per chiamata a `indexSearchableItems`: la prima indicizzazione di una cronologia lunga avanza a lotti.
    private static let batchSize = 100
    /// Abbastanza per trovare un verdetto per parole, senza riempire l'indice.
    private static let maxVerdictChars = 8000

    private let stateFile = Paths.dataDir.appendingPathComponent("spotlight.json")
    /// id → firma (stato, ultima attività, titolo) della versione indicizzata.
    private var indexed: [String: String] = [:]
    private var loadedState = false
    private var running = false
    private var again = false
    /// Eliminate durante un passaggio in corso: il passaggio non deve rimetterle nell'indice.
    private var removed = Set<String>()
    /// Cresce a ogni spegnimento: un passaggio iniziato prima si ferma e non registra firme.
    private var generation = 0
    private var port: () -> Int = { 0 }

    private init() {}

    static func identifier(_ id: Int) -> String { "\(domain)/\(id)" }

    static func debateId(from activity: NSUserActivity) -> Int? {
        guard let ident = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        let prefix = domain + "/"
        guard ident.hasPrefix(prefix) else { return nil }
        return Int(ident.dropFirst(prefix.count))
    }

    func configure(port: @escaping () -> Int) { self.port = port }

    /// Riallinea l'indice; le richieste ravvicinate si raccolgono in un solo passaggio.
    func refresh() {
        guard Self.isEnabled, CSSearchableIndex.isIndexingAvailable() else { return }
        if running { again = true; return }
        running = true
        Task { @MainActor in
            repeat {
                again = false
                await sync()
            } while again
            running = false
        }
    }

    /// Interruttore delle Impostazioni (la preferenza è già salvata): acceso reindicizza, spento cancella l'indice.
    func setEnabled(_ on: Bool) {
        if on { refresh(); return }
        generation += 1
        again = false
        loadState()
        indexed = [:]
        removed.removeAll()
        saveState()
        // Tutto il dominio, anche elementi che lo stato su disco non conosce più.
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: [Self.domain]) { _ in }
    }

    /// Eliminata dalla barra laterale: fuori subito dall'indice.
    func remove(_ id: Int) {
        let key = String(id)
        loadState()
        indexed[key] = nil
        removed.insert(key)
        saveState()
        CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [Self.identifier(id)]) { _ in }
    }

    /// Cronologia intera, a pagine. `whole` = tutte le pagine lette (solo allora si tolgono le discussioni sparite).
    private func fetchList(_ p: Int) async -> (list: [DebateSummary], whole: Bool)? {
        var list: [DebateSummary] = []
        var offset = 0
        while true {
            guard p == port(), let data = try? await Engine.call(p, "GET", "/api/debates?limit=\(Self.pageSize)&offset=\(offset)"),
                  let page = try? JSONDecoder().decode([DebateSummary].self, from: data) else {
                return list.isEmpty ? nil : (list, false)
            }
            list += page
            if page.count < Self.pageSize { return (list, true) }
            offset += page.count
        }
    }

    private func sync() async {
        let p = port()
        let gen = generation
        // Prima della lettura: una remove() che arriva mentre si leggono le pagine resta valida per questo passaggio.
        removed.removeAll()
        guard p != 0, Self.isEnabled, let fetched = await fetchList(p), gen == generation else { return }
        let (list, whole) = fetched
        loadState()
        var items: [CSSearchableItem] = []
        /// Firme da registrare solo dopo l'indicizzazione riuscita (nil = da ritentare al prossimo passaggio).
        var signatures: [String: String?] = [:]
        var seen = Set<String>()
        for d in list {
            let key = String(d.id)
            // Tra una pagina e l'altra una discussione può salire in cima e ripresentarsi: conta una volta.
            guard seen.insert(key).inserted else { continue }
            let signature = [d.status, d.activity, d.title ?? ""].joined(separator: "|")
            guard indexed[key] != signature else { continue }
            // Il verdetto c'è solo a discussione finita; prima bastano titolo e domanda.
            var verdict: String?
            var complete = true
            if d.status != "running" {
                if p == port(), let detail = try? await Engine.call(p, "GET", "/api/debates/\(d.id)"),
                   let j = try? JSONSerialization.jsonObject(with: detail) as? [String: Any] {
                    verdict = j["verdict"] as? String
                } else {
                    complete = false // dettaglio non letto: si indicizza senza verdetto e si ritenta
                }
            }
            items.append(Self.item(d, verdict: verdict))
            signatures[key] = complete ? signature : nil
            if items.count >= Self.batchSize {
                guard await index(items, signatures, gen) else { return }
                items = []
                signatures = [:]
            }
        }
        guard await index(items, signatures, gen) else { return }
        // Con la cronologia intera in mano si tolgono anche le discussioni sparite. Una discussione scivolata di pagina
        // durante la lettura (un'altra eliminata o fissata) può mancare dalla lista: si toglie solo se il motore conferma
        // che non esiste più (il dettaglio non si legge), altrimenti resta nell'indice.
        if whole {
            var gone: [String] = []
            for k in indexed.keys where !seen.contains(k) {
                guard gen == generation, p == port() else { return }
                if removed.contains(k) { gone.append(k); continue }
                do { _ = try await Engine.call(p, "GET", "/api/debates/\(k)") } catch let e as NSError where e.domain == "council" && e.code == 404 {
                    gone.append(k) // solo un 404 conferma: un errore di rete o un timeout la lasciano nell'indice
                } catch {}
            }
            guard p == port() else { return }
            if !gone.isEmpty {
                do {
                    try await CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: gone.compactMap(Int.init).map(Self.identifier))
                    if gen == generation { for k in gone { indexed[k] = nil } }
                } catch {}
            }
        }
        if gen == generation { saveState() }
    }

    /// Indicizza un lotto e ne registra le firme. false = Spotlight spento nel frattempo: il passaggio si ferma.
    private func index(_ batch: [CSSearchableItem], _ signatures: [String: String?], _ gen: Int) async -> Bool {
        guard gen == generation, Self.isEnabled else { return false }
        // Eliminate mentre si leggevano i dettagli: fuori da questo lotto.
        let items = batch.filter { item in !removed.contains(where: { Self.identifier(Int($0) ?? -1) == item.uniqueIdentifier }) }
        guard !items.isEmpty else { return true }
        do {
            try await CSSearchableIndex.default().indexSearchableItems(items)
        } catch {
            return true // niente firme: al prossimo passaggio si ritenta
        }
        // Spento mentre Spotlight indicizzava: la cancellazione del dominio è arrivata dopo, niente firme.
        guard gen == generation else { return false }
        for (k, s) in signatures where !removed.contains(k) { if let s { indexed[k] = s } }
        saveState()
        return true
    }

    private static func item(_ d: DebateSummary, verdict: String?) -> CSSearchableItem {
        let a = CSSearchableItemAttributeSet(contentType: .text)
        a.title = d.displayTitle
        a.displayName = d.displayTitle
        a.contentDescription = String(d.question.prefix(300))
        var text = d.question
        if let v = verdict?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty {
            text += "\n\n" + String(v.prefix(maxVerdictChars))
        }
        a.textContent = text
        if let date = parseDate(d.activity) { a.contentModificationDate = date }
        if let date = parseDate(d.created_at) { a.contentCreationDate = date }
        return CSSearchableItem(uniqueIdentifier: identifier(d.id), domainIdentifier: domain, attributeSet: a)
    }

    /// Date del motore: "yyyy-MM-dd HH:mm:ss" in UTC (SQLite `datetime('now')`).
    private static func parseDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.date(from: s)
    }

    // MARK: Stato su disco

    private func loadState() {
        guard !loadedState else { return }
        loadedState = true
        if let data = try? Data(contentsOf: stateFile),
           let dict = try? JSONDecoder().decode([String: String].self, from: data) { indexed = dict }
    }

    private func saveState() {
        guard let data = try? JSONEncoder().encode(indexed) else { return }
        // Cartella dati 0700, file 0600 (regola del progetto).
        if !FileManager.default.createFile(atPath: stateFile.path, contents: data, attributes: [.posixPermissions: 0o600]) { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateFile.path)
    }
}
