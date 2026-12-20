// Modelli e opzioni: voci, giudice, ruoli, preferenze salvate.
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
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

    func persist(_ value: Any, _ key: String) {
        guard loadedPrefs, !syncing else { return }
        defaults.set(value, forKey: key)
    }

    /// Salva la scelta tenendo le voci salvate che ora non sono disponibili (l'utente non può
    /// averle tolte: non sono mostrate), così tornano scelte quando il modello torna.
    func persistSelected() {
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

    func setRole(_ role: String?, for id: String) {
        if let role { roles[id] = role } else { roles.removeValue(forKey: id) }
    }

    /// Solo i ruoli delle voci che partecipano.
    var activeRoles: [String: String] { roles.filter { selected.contains($0.key) } }
}
