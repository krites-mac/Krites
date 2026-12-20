// Avvio di un dibattito.
// Estensione di CouncilStore (le proprietà memorizzate restano in CouncilStore.swift).

import AppKit
import SwiftUI

extension CouncilStore {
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
}
