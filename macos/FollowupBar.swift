// Domanda di seguito: fumetto della domanda di un turno e campo fisso in fondo alla discussione.

import AppKit
import SwiftUI

/// Domanda di seguito: fumetto a destra come nella chat di Claude, con gli allegati del turno.
struct TurnQuestion: View {
    let turn: DebateState

    private var kind: String {
        let base = turn.isQuick ? L("Domanda di seguito · risposta rapida") : L("Domanda di seguito · il consiglio ridiscute")
        return CouncilStore.turnDuration(turn).map { base + " · " + $0 } ?? base
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            Label(kind, systemImage: turn.isQuick ? "bolt" : "person.3")
                .font(Brand.Fonts.small)
                .foregroundStyle(Brand.secondaryText)
                .accessibilityHidden(true)
            Text(turn.question)
                .font(Brand.Fonts.body)
                .foregroundStyle(Brand.text)
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: Brand.Radius.panel, style: .continuous).fill(Brand.selection))
                .accessibilityLabel(L("Domanda") + ": " + turn.question)
            if !turn.attachments.isEmpty {
                AttachmentTags(items: turn.attachments)
            }
        }
        .frame(maxWidth: 640, alignment: .trailing)
        .frame(maxWidth: .infinity, alignment: .trailing)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(String(format: L("Domanda di seguito %d"), turn.turn) + (turn.isQuick ? "" : ", " + L("il consiglio ridiscute")))
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Campo della domanda di seguito (fisso in fondo alla discussione)

struct FollowupBar: View {
    @Bindable var store: CouncilStore
    let debate: DebateState
    @FocusState private var focused: Bool
    @State private var dropTargeted = false
    @State private var pasteMonitor = AttachmentPasteMonitor()

    /// Una domanda di seguito è in corso: il campo aspetta e c'è il pulsante per fermare.
    private var running: Bool { debate.busy }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            box
            // Sotto il riquadro come nella domanda iniziale: opzioni come menu leggeri, non pillole.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { responderMenu; webToggle; Spacer(minLength: 0) }
                VStack(alignment: .leading, spacing: 8) { responderMenu; webToggle }
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.visible)
            .font(Brand.Fonts.body)
            .foregroundStyle(Brand.secondaryText)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            VStack(alignment: .leading, spacing: 4) {
                AttachmentWarnings(notice: store.followupNotice, items: store.followupAttachments)
                if store.followupMode == "council" && store.councilModels(debate).count < 2 {
                    Label(L("Per rilanciare il consiglio servono almeno 2 partecipanti della discussione ancora disponibili."),
                          systemImage: "exclamationmark.circle")
                        .foregroundStyle(Brand.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let e = store.followupError {
                    Label(e, systemImage: "exclamationmark.circle")
                        .foregroundStyle(Brand.danger)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(Brand.Fonts.small)
            .padding(.horizontal, 6)
        }
        // Larga quanto la colonna della discussione (980 − margini), allineata al verdetto.
        .frame(maxWidth: 924)
        .padding(.horizontal, 28)
        .padding(.top, 4)
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
        .onAppear {
            pasteMonitor.start { [store] urls, image in
                if let image { store.addPastedImage(image, to: .followup) } else { store.addAttachments(urls, to: .followup) }
            }
        }
        // "Verifica questi punti" ha preparato la domanda: il cursore va nel campo.
        .onChange(of: store.followupFocusRequest) {
            focused = true
            // Prendendo il fuoco il campo seleziona tutto: un tasto cancellerebbe la domanda preparata.
            // Al giro successivo del ciclo principale; se il campo non è ancora attivo si riprova ancora due volte.
            func moveCursorToEnd(retries: Int) {
                DispatchQueue.main.async {
                    if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
                        editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                    } else if retries > 0 {
                        moveCursorToEnd(retries: retries - 1)
                    }
                }
            }
            moveCursorToEnd(retries: 2)
        }
        .onDisappear { pasteMonitor.stop() }
    }

    private var box: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Campo, allegato e invio sulla stessa riga; crescendo il testo, i pulsanti restano in basso.
            HStack(alignment: .bottom, spacing: 12) {
                // Mai disabilitato: come nella chat di Claude si può scrivere mentre arriva la risposta,
                // si blocca solo l'invio (`canSendFollowup`). Un `TextField(axis: .vertical)` disabilitato e poi
                // riabilitato restava con il cursore ma non accettava più il testo.
                TextField("Domanda di seguito", text: $store.followup,
                          prompt: Text("Chiedi ancora qualcosa su questa discussione…"),
                          axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Brand.Fonts.lead)
                    .lineLimit(1...8)
                    .lineSpacing(2)
                    .focused($focused)
                    .modifier(SubmitOnReturn { Task { await store.sendFollowup() } })
                    .accessibilityLabel(L("Domanda di seguito"))
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                HStack(spacing: 12) {
                    attachButton
                    sendControl
                }
                .frame(height: 40)
            }

            if !store.followupAttachments.isEmpty {
                AttachmentChips(items: store.followupAttachments) { store.removeAttachment($0, from: .followup) }
            }

            QuestionCounter(length: store.followupLength,
                            overHelp: String(format: L("La domanda supera il limite di %@ caratteri: accorciala per inviarla."),
                                             formatCount(AttachmentLimits.maxQuestion)))
        }
        .padding(.leading, 20)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .composerSurface(focused: focused, dropTargeted: $dropTargeted) { store.addAttachments($0, to: .followup) }
    }

    private var attachButton: some View {
        AttachButton(count: store.followupAttachments.count) { store.addAttachments($0, to: .followup) }
            .disabled(running)
    }

    private var webToggle: some View {
        Toggle(isOn: Binding(get: { store.followupWebSearch && store.webSearchAvailable },
                             set: { store.followupWebSearch = $0 })) {
            Label(L("Cerca sul web"), systemImage: "globe")
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .fixedSize()
        .disabled(!store.webSearchAvailable || running)
        .help(webHelp)
        .accessibilityLabel(L("Cerca sul web"))
        .accessibilityHint(webHelp)
    }

    /// Invio, oppure il pulsante per fermare mentre arriva la risposta.
    @ViewBuilder private var sendControl: some View {
        if running {
            Button { Task { await store.cancel() } } label: {
                ZStack {
                    Circle().fill(Brand.text)
                    Image(systemName: "stop.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Brand.surface)
                }
                .frame(width: 40, height: 40)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("Interrompi (⌘.). Le risposte già arrivate restano salvate."))
            .accessibilityLabel(L("Interrompi"))
        } else {
            SendButton(enabled: store.canSendFollowup, busy: store.sendingFollowup, label: L("Invia la domanda"),
                       help: store.followupProblem(debate) ?? L("Invia la domanda (↩)")) {
                Task { await store.sendFollowup() }
            }
        }
    }

    private var webHelp: String {
        store.webSearchAvailable
            ? L("Prima di rispondere un modello cerca sul web informazioni aggiornate.")
            : L("Ricerca sul web non disponibile: nessun modello configurato può cercare sul web.")
    }

    private var roundsText: String {
        let r = debate.rounds ?? store.rounds
        return String.localizedStringWithFormat(L("%d round"), r)
    }

    /// Chi risponde: risposta rapida di un modello (predefinito il giudice) o tutto il consiglio.
    private var responderMenu: some View {
        let council = store.followupMode == "council"
        let label = council ? L("Rilancia il consiglio")
            : String(format: L("Risposta rapida: %@"), store.quickResponder(debate).label)
        return Menu {
            Picker("Chi risponde", selection: whoBinding) {
                Section("Risposta rapida") {
                    Text(String(format: L("Giudice della discussione (%@)"), store.discussionJudge(debate).label)).tag("quick|")
                    ForEach(store.claudeModels, id: \.self) { m in
                        Text(verbatim: "Claude \(m.capitalized)").tag("quick|claude:\(m)")
                    }
                    ForEach(store.voices.filter { !$0.isClaude }) { v in
                        Text(v.label).tag("quick|voice:\(v.id)")
                    }
                }
                Section("Tutto il consiglio") {
                    Text(L("Rilancia il consiglio") + " · " + String.localizedStringWithFormat(L("%d modelli"), store.councilModels(debate).count)
                         + " · " + roundsText).tag("council")
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            // Stessa forma dei menu sotto la domanda iniziale (Dibattito, Giudice).
            Label(label, systemImage: council ? "person.3.fill" : "bolt.fill")
                .lineLimit(1)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.visible)
        .tint(Brand.text)
        .fixedSize()
        .disabled(running)
        .help(council
              ? L("Il consiglio ridiscute la domanda con gli stessi partecipanti e round, poi il giudice emette un nuovo verdetto.")
              : L("Un solo modello risponde subito, tenendo conto del dibattito."))
        .accessibilityLabel(L("Chi risponde"))
        .accessibilityValue(label)
    }

    /// Valore unico del menu: "council" oppure "quick|" + scelta del modello ("" = giudice).
    private var whoBinding: Binding<String> {
        Binding(
            get: {
                guard store.followupMode != "council" else { return "council" }
                let r = store.responder
                let valid = r.hasPrefix("claude:") ? store.claudeModels.contains(String(r.dropFirst(7)))
                    : r.hasPrefix("voice:") ? store.voices.contains { $0.id == String(r.dropFirst(6)) } : false
                return "quick|" + (valid ? r : "")
            },
            set: { tag in
                if tag == "council" {
                    store.followupMode = "council"
                } else {
                    store.followupMode = "quick"
                    store.responder = String(tag.dropFirst(6))
                }
            }
        )
    }
}
