// Pulsante "Collega OpenRouter": accesso nel browser (OAuth PKCE, vedi OpenRouterAuth.swift) e chiave
// salvata da sola nel Portachiavi, senza copiare nulla. Usato nella guida di primo avvio e in Impostazioni.

import AppKit
import SwiftUI

struct OpenRouterConnectView: View {
    var model: SettingsModel
    /// Con Observation la vista segue anche lo stato del collegamento letto da qui (prima serviva un secondo `@ObservedObject`).
    private var connect: OpenRouterConnect { model.openRouter }

    private var hasKey: Bool { model.hasKey("openrouter") }

    static func message(_ failure: OpenRouterConnect.Failure) -> String {
        switch failure {
        case .timeout: L("Collegamento scaduto: dal browser non è arrivata nessuna risposta. Riprova.")
        case .denied: L("Collegamento annullato o rifiutato nel browser.")
        case .exchange(let code): String(format: L("OpenRouter ha rifiutato lo scambio (errore %d). Riprova."), code)
        case .network: L("Connessione non riuscita. Controlla la rete e riprova.")
        case .listener: L("Impossibile aprire il collegamento locale per il ritorno dal browser. Incolla la chiave a mano.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                if connect.state == .waiting {
                    ProgressView().controlSize(.small)
                    Text(L("In attesa del browser…")).foregroundStyle(Brand.secondaryText)
                    Button(L("Annulla")) { connect.cancel() }
                } else {
                    Button {
                        model.connectOpenRouter()
                    } label: {
                        Label(hasKey ? L("Ricollega OpenRouter") : L("Collega OpenRouter"), systemImage: "link")
                    }
                    .buttonStyle(.brandProminent)
                    .disabled(model.saving)
                    .help(L("Si apre il browser: accedi o registrati su OpenRouter e torna qui. Niente chiavi da copiare."))
                }
            }
            if case .failed(let failure) = connect.state {
                TestResultView(state: .fail(Self.message(failure)))
            }
            if let e = model.connectSaveError {
                TestResultView(state: .fail(e))
            }
        }
    }
}
