import Foundation

/// Testo e azione per i codici d'errore stabili del motore (`error_code` su messaggi ed eventi,
/// vedi `src/errors.ts`). Il motore scrive sempre anche il testo italiano (`error`): resta per la
/// cronologia, le esportazioni e come dettaglio; all'utente si mostra il testo tradotto con un'azione.
/// Codici sconosciuti (motore più nuovo), `unknown` o assenti (discussioni vecchie):
/// si mostra il testo del motore com'è.
enum ErrorText {
    struct Info: Equatable {
        /// Cosa è successo, in una frase.
        let message: String
        /// Cosa può fare l'utente.
        let action: String
        /// Testo completo da mostrare: "Messaggio Azione".
        var text: String { "\(message) \(action)" }
    }

    static func info(_ code: String?) -> Info? {
        switch code {
        case "rate_limited":
            return Info(message: L("Servizio occupato o limite di richieste raggiunto."), action: L("Riprova tra qualche minuto."))
        case "quota_exhausted":
            return Info(message: L("Quota del piano esaurita."), action: L("Riprova più tardi (le quote giornaliere tornano il giorno dopo) o togli questa voce dal consiglio."))
        case "invalid_key":
            return Info(message: L("Chiave API rifiutata dal provider."), action: L("Controllala in Impostazioni ▸ Chiavi API."))
        case "missing_key":
            return Info(message: L("Chiave API mancante."), action: L("Aggiungila in Impostazioni ▸ Chiavi API."))
        case "network":
            return Info(message: L("Provider non raggiungibile."), action: L("Controlla la connessione a Internet."))
        case "model_retired":
            return Info(message: L("Modello ritirato dal provider."), action: L("Scegline un altro in Impostazioni ▸ Modelli."))
        case "timeout":
            return Info(message: L("Nessuna risposta in tempo."), action: L("Il servizio è lento: riprova più tardi."))
        case "interrupted":
            return Info(message: L("Risposta interrotta a metà."), action: L("Rilancia la domanda."))
        case "too_long":
            return Info(message: L("Domanda o allegati troppo lunghi per questo modello."), action: L("Accorcia la domanda o togli qualche allegato."))
        case "empty":
            return Info(message: L("Il modello ha restituito una risposta vuota."), action: L("Riprova o scegli un altro modello."))
        case "claude_unavailable":
            return Info(message: L("Claude non si avvia."), action: L("Controlla che Claude Code sia installato e collegato al tuo account."))
        case "cli_unavailable":
            return Info(message: L("L'app a riga di comando di questa voce non si avvia."), action: L("Controlla che sia installata e aggiornata in Impostazioni ▸ Modelli ▸ Abbonamenti."))
        case "cli_auth":
            return Info(message: L("Accesso all'abbonamento non fatto."), action: L("Usa “Accedi…” in Impostazioni ▸ Modelli ▸ Abbonamenti."))
        case "claude_credits":
            return Info(message: L("Claude chiede un credito o un piano a parte per l'uso da altre app."), action: L("Usa un altro giudice o un'altra voce al posto di Claude."))
        case "provider_error":
            return Info(message: L("Errore del provider."), action: L("Riprova più tardi."))
        case "no_answer":
            return Info(message: L("Nessun modello ha risposto."), action: L("Controlla chiavi e modelli nelle Impostazioni."))
        case "no_verdict":
            return Info(message: L("Nessun giudice ha prodotto il verdetto."), action: L("Rilancia la domanda o scegli un altro giudice."))
        default:
            return nil
        }
    }

    /// Testo da mostrare per un errore: tradotto con l'azione se il codice è noto, altrimenti quello del motore.
    static func text(code: String?, raw: String) -> String {
        // "cancelled" non ha un'azione da suggerire: il motore manda "Turno annullato" o "Dibattito annullato".
        if code == "cancelled" { return raw.hasPrefix("Turno") ? L("Turno annullato") : L("Dibattito annullato") }
        return info(code)?.text ?? raw
    }
}

/// Note dei controlli dei modelli (`note_code` e `note_args` in `health`, vedi `src/health.ts`): il motore scrive sempre
/// anche il testo italiano (`note`), che resta il ripiego per codici sconosciuti o argomenti mancanti.
enum HealthNote {
    static func text(code: String?, args: [String]?, raw: String) -> String {
        let a = args ?? []
        switch (code, a.count) {
        case ("health_promoted", 2): return String(format: L("%@ non ha risposto: la voce ora usa %@"), a[0], a[1])
        case ("health_retired", 1): return String(format: L("%@ non esiste più: ora la voce sceglie da sola il modello migliore"), a[0])
        case ("health_using_other", 2): return String(format: L("%@ non risponde: uso %@"), a[0], a[1])
        case ("health_no_variant", 1): return String(format: L("non risponde nessuna variante (%@)"), a[0])
        case ("health_check_failed", 1): return String(format: L("controllo non riuscito: %@"), a[0])
        case ("health_paid_only", _): return L("questa famiglia non ha più modelli gratuiti presso il provider: sostituisci la voce nelle Impostazioni")
        case ("health_no_family_model", _): return L("nessun modello di questa famiglia disponibile")
        case ("health_invalid_key", _): return L("chiave non valida")
        case ("health_all_busy", _): return L("tutte le varianti sono sovraccariche: durante il dibattito riproverà")
        case ("health_timeout", _): return L("non ha risposto nel tempo previsto")
        default: return raw
        }
    }
}

/// Errori delle richieste HTTP al motore (`error_code` e `error_args` accanto a `error`, vedi `src/server.ts`).
enum HTTPErrorText {
    static func text(code: String?, args: [String]?, raw: String) -> String {
        let a = args ?? []
        switch (code, a.count) {
        case ("not_found", _): return L("non trovato")
        case ("debate_busy", _): return L("la discussione è ancora in corso")
        case ("debate_not_running", _): return L("dibattito non in corso")
        case ("title_missing", _): return L("titolo mancante")
        case ("title_empty", _): return L("titolo vuoto")
        case ("title_too_long", 1): return String(format: L("titolo troppo lungo (max %@ caratteri)"), a[0])
        case ("title_multiline", _): return L("il titolo non può andare a capo")
        case ("selection_not_saved", 1): return String(format: L("selezione non salvata: %@"), a[0])
        case ("unauthorized", _): return L("non autorizzato")
        default: return raw
        }
    }
}
