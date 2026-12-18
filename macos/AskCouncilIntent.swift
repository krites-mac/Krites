// "Chiedi al consiglio" per Comandi Rapidi e Siri (App Intents).
//
// File autonomo apposta: build-app.sh lo ricontrolla da solo (swiftc -typecheck con -emit-const-values-path) per
// estrarre i valori costanti che appintentsmetadataprocessor trasforma in Contents/Resources/Metadata.appintents.
// Senza quei metadati Comandi Rapidi non vede l'intent. Qui quindi solo AppIntents e Foundation, nessun tipo
// dell'app: la domanda passa ad AppDelegate tramite `AskCouncilInbox` (SystemIntegration.swift).

import AppIntents
import Foundation

struct AskCouncilIntent: AppIntent {
    static let title: LocalizedStringResource = "Chiedi al consiglio"
    static let description = IntentDescription("Apre Krites e avvia una discussione con i partecipanti, i round e il giudice scelti nell'app.")
    /// La discussione si segue nella finestra principale: l'app passa in primo piano.
    static let openAppWhenRun = true

    @Parameter(title: "Domanda", requestValueDialog: "Cosa vuoi chiedere al consiglio?")
    var question: String

    static var parameterSummary: some ParameterSummary {
        Summary("Chiedi al consiglio \(\.$question)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { throw $question.needsValueError("Cosa vuoi chiedere al consiglio?") }
        AskCouncilInbox.deliver(q)
        return .result()
    }
}

struct KritesShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskCouncilIntent(),
            phrases: [
                "Chiedi al consiglio di \(.applicationName)",
                "Fai una domanda a \(.applicationName)",
            ],
            shortTitle: "Chiedi al consiglio",
            systemImageName: "bubble.left.and.bubble.right")
    }
}

/// Domande arrivate da Comandi Rapidi. L'intent può girare prima che l'app sia pronta (avvio a freddo):
/// restano in coda finché AppDelegate non imposta `handler`.
@MainActor
enum AskCouncilInbox {
    private static var pending: [String] = []
    static var handler: ((String) -> Void)? {
        didSet {
            guard let handler else { return }
            let queued = pending
            pending = []
            queued.forEach(handler)
        }
    }

    static func deliver(_ question: String) {
        if let handler { handler(question) } else { pending.append(question) }
    }
}
