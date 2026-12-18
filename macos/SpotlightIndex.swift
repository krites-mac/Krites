// Discussioni cercabili in Spotlight: titolo, domanda e testo del verdetto (quando c'è). Un clic sul risultato
// apre la discussione (`application(_:continue:restorationHandler:)` in SystemIntegration.swift).
//
// Niente agganci nello store: l'indice si riallinea rileggendo la cronologia dal motore all'avvio e a ogni
// ricaricamento della barra laterale (fine di un dibattito, rinomina, eliminazione). Solo le discussioni cambiate
// si rileggono per intero (verdetto); lo stato indicizzato sta in `spotlight.json` nella cartella dati.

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
    /// Il motore restituisce al massimo 50 discussioni (`GET /api/debates`).
    private static let listLimit = 50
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
        guard CSSearchableIndex.isIndexingAvailable() else { return }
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

    /// Eliminata dalla barra laterale: fuori subito dall'indice.
    func remove(_ id: Int) {
        let key = String(id)
        loadState()
        indexed[key] = nil
        removed.insert(key)
        saveState()
        CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [Self.identifier(id)]) { _ in }
    }

    private func sync() async {
        let p = port()
        guard p != 0, let data = try? await Engine.call(p, "GET", "/api/debates"),
              let list = try? JSONDecoder().decode([DebateSummary].self, from: data) else { return }
        loadState()
        removed.removeAll()
        var items: [CSSearchableItem] = []
        /// Firme da registrare solo dopo l'indicizzazione riuscita (nil = da ritentare al prossimo passaggio).
        var signatures: [String: String?] = [:]
        var seen = Set<String>()
        for d in list {
            let key = String(d.id)
            seen.insert(key)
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
        }
        // Eliminata mentre si leggevano i dettagli: fuori da questo passaggio.
        items.removeAll { item in removed.contains(where: { Self.identifier(Int($0) ?? -1) == item.uniqueIdentifier }) }
        for k in removed { signatures[k] = nil }
        // Con la cronologia intera in mano (meno del limite) si tolgono anche le discussioni sparite.
        var gone: [String] = []
        if list.count < Self.listLimit {
            gone = indexed.keys.filter { !seen.contains($0) }
        }
        guard !items.isEmpty || !gone.isEmpty else { return }
        let index = CSSearchableIndex.default()
        if !items.isEmpty {
            do {
                try await index.indexSearchableItems(items)
                for (k, s) in signatures { if let s { indexed[k] = s } }
            } catch {
                // Niente firme: al prossimo passaggio si ritenta.
            }
        }
        if !gone.isEmpty {
            do {
                try await index.deleteSearchableItems(withIdentifiers: gone.compactMap(Int.init).map(Self.identifier))
                for k in gone { indexed[k] = nil }
            } catch {}
        }
        saveState()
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
