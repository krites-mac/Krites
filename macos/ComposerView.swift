// Riquadro di scrittura (composer): contatore, invio, allegati, stili dei pulsanti e layout che va a capo.

import AppKit
import SwiftUI

// MARK: - Pezzi comuni ai due riquadri di scrittura (composer e domanda di seguito)

/// "15.234 / 20.000": compare vicino al limite; colore di avviso, di pericolo oltre il limite.
struct QuestionCounter: View {
    let length: Int
    /// Spiegazione oltre il limite (dice cosa non si può fare finché la domanda è troppo lunga).
    let overHelp: String

    var body: some View {
        let n = length, max = AttachmentLimits.maxQuestion
        if n > AttachmentLimits.questionWarning {
            HStack {
                Spacer()
                Text(verbatim: "\(formatCount(n)) / \(formatCount(max))")
                    .font(Brand.Fonts.smallMedium)
                    .monospacedDigit()
                    .foregroundStyle(n > max ? Brand.danger : Brand.warning)
                    .help(n > max ? overHelp : String(format: L("La domanda può avere al massimo %@ caratteri."), formatCount(max)))
                    .accessibilityLabel(String(format: L("%@ caratteri su %@"), formatCount(n), formatCount(max)))
            }
        }
    }
}

/// Pulsante rotondo d'invio con la freccia (↩ nel campo, ⌘↩ ovunque); rotella mentre si invia.
struct SendButton: View {
    let enabled: Bool
    let busy: Bool
    let label: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().fill(Brand.primaryFill).opacity(enabled ? 1 : 0.4)
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(width: 40, height: 40)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .keyboardShortcut(.return, modifiers: .command)
        .help(help)
        .accessibilityLabel(label)
    }
}

/// Invio come nella chat di Claude: ↩ invia, ⇧↩ o ⌥↩ vanno a capo. ⌘↩ resta al pulsante d'invio.
struct SubmitOnReturn: ViewModifier {
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onKeyPress(.return, phases: .down) { press in
            if press.modifiers.contains(.command) { return .ignored }
            if !press.modifiers.isDisjoint(with: [.shift, .option]) {
                // Nel campo AppKit ⇧↩ chiude la modifica e seleziona tutto: l'a capo va inserito qui,
                // nel punto del cursore, come fa ⌥↩.
                NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                return .handled
            }
            action()
            return .handled
        }
    }
}

private var attachHelp: String {
    String(format: L("Allega PDF, file di testo o immagini (al massimo %d). Puoi anche trascinarli qui o incollarli."),
           AttachmentLimits.maxFiles)
}

/// Pulsante-icona rotondo del composer iniziale.
struct CircleButton: View {
    let label: String
    let symbol: String
    let help: String
    let size: CGFloat
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(isEnabled ? Brand.secondaryText : Brand.tertiaryText)
                .frame(width: size, height: size)
                .background(Circle().fill(hovering && isEnabled ? Brand.hover : Brand.chipFill))
                .overlay(Circle().strokeBorder(Brand.hairline, lineWidth: 1).allowsHitTesting(false))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(label)
    }
}

/// Graffetta: sceglie i file da allegare (al massimo `AttachmentLimits.maxFiles`).
struct AttachButton: View {
    let count: Int
    let add: ([URL]) -> Void

    var body: some View {
        IconButton(L("Allega file…"), symbol: "paperclip", help: attachHelp) {
            chooseAttachments(add)
        }
        .disabled(count >= AttachmentLimits.maxFiles)
    }
}

/// Avvisi sugli allegati: limite raggiunto o file non supportato, e cosa impedisce l'invio.
struct AttachmentWarnings: View {
    let notice: String?
    let items: [AttachmentItem]

    var body: some View {
        if let n = notice {
            Label(n, systemImage: "exclamationmark.triangle")
                .foregroundStyle(Brand.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let p = CouncilStore.problem(of: items), !items.contains(where: \.loading) {
            Label(p, systemImage: "exclamationmark.circle")
                .foregroundStyle(Brand.danger)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Riquadro di scrittura: superficie con ombra, bordo d'accento con il fuoco o con file trascinati
/// sopra, e rilascio dei file come allegati.
struct ComposerSurface: ViewModifier {
    let focused: Bool
    @Binding var dropTargeted: Bool
    let add: ([URL]) -> Void

    func body(content: Content) -> some View {
        content
            .surfaceBox(radius: Brand.Radius.composer,
                        stroke: dropTargeted ? Brand.accent : focused ? Brand.accent.opacity(0.45) : Brand.hairline, shadow: true)
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: Brand.Radius.composer, style: .continuous)
                        .fill(Brand.accent.opacity(0.06))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                let files = urls.filter(\.isFileURL)
                guard !files.isEmpty else { return false }
                add(files)
                return true
            } isTargeted: { dropTargeted = $0 }
    }
}

extension View {
    func composerSurface(focused: Bool, dropTargeted: Binding<Bool>, add: @escaping ([URL]) -> Void) -> some View {
        modifier(ComposerSurface(focused: focused, dropTargeted: dropTargeted, add: add))
    }
}

// MARK: - Composer

struct ComposerView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var store: CouncilStore
    var openSettings: () -> Void
    var openModels: () -> Void
    @FocusState private var focused: Bool
    /// File trascinati sopra il riquadro della domanda.
    @State private var dropTargeted = false
    @State private var pasteMonitor = AttachmentPasteMonitor()
    /// Consigli salvati: finestra del nome (salva o rinomina) e conferma di eliminazione.
    @State private var presetNaming: PresetNaming?
    @State private var presetName = ""
    @State private var presetToDelete: CouncilPreset?

    enum PresetNaming: Identifiable {
        case save
        case rename(UUID)
        var id: String { if case .rename(let u) = self { return u.uuidString } else { return "save" } }
    }

    private var hasOtherVoices: Bool { store.voices.contains { !$0.isClaude } }
    private var troubled: [VoiceInfo] { store.voices.filter { $0.problem != nil } }

    /// Invito secondo l'ora del giorno, sul tema del consiglio (non i saluti di Claude).
    private var greeting: String {
        switch Calendar.current.component(.hour, from: .now) {
        case 5..<13: return L("Cosa mettiamo ai voti stamattina?")
        case 13..<18: return L("Su cosa ci confrontiamo oggi?")
        case 18..<24: return L("Una questione per stasera?")
        default: return L("Il consiglio non dorme mai")
        }
    }

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: 32)
                    welcome.padding(.bottom, 28)

                    VStack(alignment: .leading, spacing: 10) {
                        composerBox
                        optionsRow.padding(.horizontal, 6)
                        messages.padding(.horizontal, 6)
                    }
                    .frame(maxWidth: 920)

                    Spacer(minLength: 48)
                }
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
        }
        .onAppear {
            focused = true
            pasteMonitor.start { [store] urls, image in
                if let image { store.addPastedImage(image) } else { store.addAttachments(urls) }
            }
        }
        .onDisappear { pasteMonitor.stop() }
    }

    // MARK: Benvenuto

    private var welcome: some View {
        VStack(spacing: 12) {
            CouncilLogo(size: 90, tile: false)
                .padding(.bottom, 4)
            Text(greeting)
                .font(Brand.Fonts.hero)
                .multilineTextAlignment(.center)
                // In una finestra stretta il saluto va a capo, mai troncato.
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("Fai una domanda: più AI ne discutono e un giudice decide.")
                .font(Brand.Fonts.subtitle)
                .foregroundStyle(Brand.secondaryText)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Riquadro della domanda

    private var composerBox: some View {
        VStack(alignment: .leading, spacing: 14) {
            TextField("Domanda", text: $store.question, prompt: Text("Cosa vuoi chiedere al consiglio?"), axis: .vertical)
                .textFieldStyle(.plain)
                .font(Brand.Fonts.subtitle)
                .lineLimit(2...12)
                .lineSpacing(2)
                .focused($focused)
                .modifier(SubmitOnReturn { Task { await store.start() } })
                .accessibilityLabel(L("Domanda"))

            if !store.attachments.isEmpty {
                AttachmentChips(items: store.attachments) { store.removeAttachment($0) }
            }

            QuestionCounter(length: store.questionLength,
                            overHelp: String(format: L("La domanda supera il limite di %@ caratteri: accorciala per avviare il dibattito."),
                                             formatCount(AttachmentLimits.maxQuestion)))

            Rectangle().fill(Brand.hairline).frame(height: 1).accessibilityHidden(true)

            // Finestra larga: tutto su una riga. Stretta: l'etichetta sopra le chip, che vanno a capo a tutta
            // larghezza, e graffetta e invio sotto a destra.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    participantsLabel.frame(height: 40)
                    participantChips.frame(maxWidth: .infinity, alignment: .leading)
                    composerButtons
                }
                VStack(alignment: .leading, spacing: 6) {
                    participantsLabel
                    participantChips
                    HStack(spacing: 10) { Spacer(minLength: 0); composerButtons }
                }
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 16)
        .composerSurface(focused: focused, dropTargeted: $dropTargeted) { store.addAttachments($0) }
    }

    private var participantsLabel: some View {
        Text(L("Partecipano"))
            .font(Brand.Fonts.bodyMedium)
            .foregroundStyle(Brand.secondaryText)
            .fixedSize()
            .accessibilityHidden(true)
    }

    private var participantChips: some View {
        FlowLayout(spacing: 6, lineSpacing: 6) {
            CircleButton(label: L("Aggiungi modelli…"), symbol: "plus",
                       help: store.lockedCount > 0
                           ? String.localizedStringWithFormat(L("Aggiungi modelli: %d voci richiedono una chiave API"), store.lockedCount)
                           : L("Aggiungi modelli (scheda Modelli delle Impostazioni)"),
                       size: 32, action: openModels)
            ForEach(store.voices) { v in
                Toggle(store.displayName(v), isOn: Binding(get: { store.selected.contains(v.id) },
                                                            set: { _ in store.toggle(v.id) }))
                    .toggleStyle(VoiceChipStyle(iconKey: v.id + " " + v.model, problem: v.problem, provider: v.provider,
                                                role: store.selected.contains(v.id) && store.rounds >= 1 ? store.roles[v.id] : nil))
                    .contextMenu {
                        Picker(L("Ruolo nel round di critica"), selection: roleBinding(v.id)) {
                            Text(L("Nessun ruolo")).tag("")
                            Text(L("Avvocato del diavolo")).tag("devil")
                            Text(L("Verificatore di fatti")).tag("checker")
                        }
                        .pickerStyle(.inline)
                    }
                    // Stesse azioni del clic destro, raggiungibili con VoiceOver e Accesso completo da tastiera.
                    .accessibilityAction(named: L("Assegna il ruolo: avvocato del diavolo")) { store.setRole("devil", for: v.id) }
                    .accessibilityAction(named: L("Assegna il ruolo: verificatore di fatti")) { store.setRole("checker", for: v.id) }
                    .accessibilityAction(named: L("Togli il ruolo")) { store.setRole(nil, for: v.id) }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Partecipano"))

    }

    @ViewBuilder private var composerButtons: some View {
        CircleButton(label: L("Allega file…"), symbol: "paperclip",
                     help: attachHelp, size: 40) { chooseAttachments { store.addAttachments($0) } }
            .disabled(store.attachments.count >= AttachmentLimits.maxFiles)

        SendButton(enabled: store.canStart, busy: store.starting, label: L("Avvia il dibattito"),
                   help: store.questionTooLong
                       ? String(format: L("La domanda supera il limite di %@ caratteri: accorciala per avviare il dibattito."), formatCount(AttachmentLimits.maxQuestion))
                       : store.attachmentProblem ?? L("Avvia il dibattito (↩)")) {
            Task { await store.start() }
        }
    }

    // MARK: Opzioni sotto il riquadro: menu leggeri e stima

    /// Finestra larga: i controlli su una riga. Più stretta: l'interruttore va sotto, poi anche i ruoli.
    /// La stima ha una riga tutta sua, sempre presente: la sua larghezza cambia con le scelte e, sulla
    /// stessa riga dei controlli, faceva cambiare disposizione a `ViewThatFits` mentre si sceglieva.
    /// I controlli tengono sempre la loro larghezza: le etichette non si troncano né si spezzano.
    private var optionsRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { presetsMenu; roundsMenu; judgeMenu; rolesMenu; webToggle }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) { presetsMenu; roundsMenu; judgeMenu; rolesMenu }
                    webToggle
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) { presetsMenu; roundsMenu; judgeMenu }
                    HStack(spacing: 10) { rolesMenu; webToggle }
                }
            }
            estimate
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .menuStyle(.button)
        .buttonStyle(PillStyle())
        .menuIndicator(.hidden)
        .font(Brand.Fonts.body)
        .foregroundStyle(Brand.secondaryText)
        .fixedSize(horizontal: false, vertical: true)
        // Foglio e non avviso: un avviso si chiude a ogni pulsante e non può dire sotto il campo che il nome è già usato.
        .sheet(item: $presetNaming) { mode in
            PresetNameSheet(mode: mode, name: $presetName, presets: store.presets,
                            commit: { commitPresetName(mode) }, cancel: { presetNaming = nil })
        }
        .confirmationDialog(presetToDelete.map { String(format: L("Eliminare il consiglio «%@»?"), $0.name) } ?? "",
                            isPresented: Binding(get: { presetToDelete != nil }, set: { if !$0 { presetToDelete = nil } }),
                            titleVisibility: .visible) {
            Button(L("Elimina"), role: .destructive) { if let p = presetToDelete { store.deletePreset(p.id) } }
            Button(L("Annulla"), role: .cancel) {}
        }
    }

    /// Se non riesce il foglio resta aperto col nome scritto (mai testo perso).
    private func commitPresetName(_ mode: PresetNaming) {
        let ok: Bool
        switch mode {
        case .save: ok = store.savePreset(named: presetName)
        case .rename(let id): ok = store.renamePreset(id, to: presetName)
        }
        if ok { presetNaming = nil } else { NSSound.beep() }
    }

    /// Consigli salvati: un clic applica la composizione (spunta su quello uguale alla scelta attuale).
    private var presetsMenu: some View {
        Menu {
            if store.presets.isEmpty {
                Text("Nessun consiglio salvato")
            } else {
                Picker("Consigli", selection: Binding(get: { store.activePresetID }, set: { if let id = $0 { store.applyPreset(id) } })) {
                    ForEach(store.presets) { p in Text(verbatim: p.name).tag(Optional(p.id)) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
            Divider()
            Button("Salva la composizione attuale…") { presetName = ""; presetNaming = .save }
                .disabled(store.selected.isEmpty)
            if !store.presets.isEmpty {
                Menu("Rinomina") {
                    ForEach(store.presets) { p in
                        Button(p.name) { presetName = p.name; presetNaming = .rename(p.id) }
                    }
                }
                Menu("Elimina") {
                    ForEach(store.presets) { p in
                        Button(p.name, role: .destructive) { presetToDelete = p }
                    }
                }
            }
        } label: {
            Label(L("Consigli"), systemImage: "bookmark")
        }
        .tint(Brand.text)
        .fixedSize()
        .help(L("Consigli salvati: composizioni di partecipanti, ruoli, giudice, ricerca e round da applicare in un clic"))
        .accessibilityLabel(L("Consigli salvati"))
    }

    private var roundsMenu: some View {
        Menu {
            Picker("Round", selection: $store.rounds) {
                ForEach([0, 1, 2, 3], id: \.self) { r in
                    Text(verbatim: CouncilStore.roundsTitles[r] ?? "\(r)").tag(r)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(String(format: L("Dibattito: %@"), CouncilStore.roundsLabel(store.rounds)), systemImage: "arrow.triangle.2.circlepath")
        }
        .tint(Brand.text)  // menu neutri come in Claude, non nell'accento
        .fixedSize()
        .help(L("Velocità: quanti round di critica tra i modelli prima del verdetto"))
        .accessibilityLabel(L("Round"))
    }

    private var judgeMenu: some View {
        Menu {
            Picker("Giudice", selection: judgeBinding) {
                Section("Abbonamento Claude") {
                    ForEach(store.claudeModels, id: \.self) { m in
                        Text(verbatim: "Claude \(m.capitalized)").tag("claude:\(m)")
                    }
                }
                let others = store.voices.filter { !$0.isClaude }
                if !others.isEmpty {
                    Section("Altri modelli") {
                        ForEach(others) { v in Text(v.label).tag("voice:\(v.id)") }
                    }
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Label(String(format: L("Giudice: %@"), store.judgeLabel), systemImage: "building.columns")
        }
        .tint(Brand.text)  // menu neutri come in Claude, non nell'accento
        .fixedSize()
        .help(L("Chi emette il verdetto"))
        .accessibilityLabel(L("Giudice"))
    }

    /// Ruoli del round di critica (gli stessi del clic destro sulle chip): un sottomenu per ogni
    /// partecipante, con la spunta sul ruolo attuale. Solo con almeno un round e un partecipante.
    @ViewBuilder private var rolesMenu: some View {
        let ids = store.orderedSelection
        if store.rounds >= 1, !ids.isEmpty {
            let n = store.activeRoles.count
            Menu {
                ForEach(store.voices.filter { ids.contains($0.id) }) { v in
                    Picker(store.displayName(v), selection: roleBinding(v.id)) {
                        Text(L("Nessun ruolo")).tag("")
                        Text(L("Avvocato del diavolo")).tag("devil")
                        Text(L("Verificatore di fatti")).tag("checker")
                    }
                    .pickerStyle(.menu)
                }
            } label: {
                // Etichetta fissa: un conteggio cambierebbe la larghezza e la disposizione di `ViewThatFits`.
                Label(L("Ruoli"), systemImage: "theatermasks")
            }
            .tint(Brand.text)  // menu neutri come in Claude, non nell'accento
            .fixedSize()
            .help(L("Ruoli nel round di critica: avvocato del diavolo o verificatore di fatti"))
            .accessibilityLabel(L("Ruoli"))
            .accessibilityValue(String.localizedStringWithFormat(L("%d ruoli assegnati"), n))
        }
    }

    private func roleBinding(_ id: String) -> Binding<String> {
        Binding(get: { store.roles[id] ?? "" }, set: { store.setRole($0.isEmpty ? nil : $0, for: id) })
    }

    private var webToggle: some View {
        // Senza modelli che cercano sul web l'interruttore resta spento (la scelta salvata non cambia).
        // Senza Claude e senza GPT-OSS su Groq resta visibile ma spento, con il motivo nel tooltip e sotto il
        // riquadro: nasconderlo lo farebbe sparire e ricomparire cambiando il giudice, senza dire perché.
        return Toggle(isOn: Binding(get: { store.webSearchActive }, set: { store.webSearch = $0 })) {
            Label(L("Cerca sul web"), systemImage: "globe")
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .padding(.leading, 12).padding(.trailing, 6)
        .frame(height: 30)
        .background(Capsule().fill(Brand.pillFill))
        .overlay(Capsule().strokeBorder(Brand.hairline, lineWidth: 1).allowsHitTesting(false))
        .fixedSize()
        .disabled(!store.composerWebSearchAvailable)
        .help(store.webSearchHelp)
        .accessibilityLabel(L("Cerca sul web"))
        .accessibilityHint(store.webSearchHelp)
    }

    /// Riga riservata della stima: senza stima resta vuota ma della stessa altezza, così il riquadro
    /// non salta quando la stima compare o sparisce (la spiegazione va nei messaggi sotto).
    private var estimate: some View {
        Label(store.canEstimate ? String(format: L("%d chiamate + 1 verdetto"), store.estimatedCalls)
                + (store.estimatedTime.map { " · " + $0 } ?? "") : " ",
              systemImage: "clock")
            .monospacedDigit()
            .lineLimit(1)
            .truncationMode(.tail)
            .opacity(store.canEstimate ? 1 : 0)
            .accessibilityHidden(!store.canEstimate)
            .help(store.canEstimate ? store.hint : "")
            .accessibilityLabel(store.hint)
            .contentTransition(.numericText())
            .animation(.snappy(duration: 0.2), value: store.estimatedCalls)
    }

    @ViewBuilder private var messages: some View {
        VStack(alignment: .leading, spacing: 6) {
            AttachmentWarnings(notice: store.attachmentNotice, items: store.attachments)
            if let err = store.startError {
                Label(err, systemImage: "exclamationmark.circle")
                    .foregroundStyle(Brand.danger)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !store.canEstimate {
                Text(store.hint)
                    .foregroundStyle(Brand.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Chi cercherà sul web (o perché non si può). La riga è sempre riservata: comparendo e
            // sparendo (scegliendo Claude, accendendo la ricerca) spostava il composer, centrato in verticale.
            // L'altezza è quella del messaggio più lungo, che in una finestra stretta va su due righe.
            ZStack(alignment: .topLeading) {
                Label(L("Senza Claude la ricerca sul web non è disponibile: scegli Claude come partecipante o come giudice."), systemImage: "globe")
                    .fixedSize(horizontal: false, vertical: true)
                    .hidden()
                if let note = store.webSearchNote {
                    Label(note, systemImage: "globe")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .foregroundStyle(Brand.secondaryText)

            // Problemi dei modelli: simbolo + testo sempre visibile, con l'azione per risolverli
            if !troubled.isEmpty {
                ForEach(troubled) { v in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .symbolRenderingMode(.multicolor)
                            .accessibilityHidden(true)
                        Text(verbatim: "\(store.displayName(v)): \(v.problem ?? "")")
                            .foregroundStyle(Brand.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button("Apri impostazioni…", action: openSettings)
                    .buttonStyle(.link)
                    .foregroundStyle(Brand.accentText)
                    .tint(Brand.accentText)
            }

            if !hasOtherVoices && store.engineReady {
                Button("Aggiungi le chiavi API…", action: openSettings)
                    .buttonStyle(.link)
                    .foregroundStyle(Brand.accentText)
                    .tint(Brand.accentText)
            }
        }
        .font(Brand.Fonts.small)
    }

    /// Valore unico del menu Giudice: "claude:<modello>" oppure "voice:<id>".
    private var judgeBinding: Binding<String> {
        Binding(
            get: { store.judge == "claude" ? "claude:\(store.claudeModel)" : "voice:\(store.judge)" },
            set: { tag in
                if tag.hasPrefix("claude:") {
                    store.claudeModel = String(tag.dropFirst(7))
                    store.judge = "claude"
                } else if tag.hasPrefix("voice:") {
                    store.judge = String(tag.dropFirst(6))
                }
            }
        )
    }
}

/// Capsula chiara dei menu sotto il riquadro della domanda.
struct PillStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PillBody(configuration: configuration) }

    struct PillBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false

        var body: some View {
            HStack(spacing: 8) {
                configuration.label.labelStyle(.titleAndIcon)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
            }
                .foregroundStyle(Brand.text)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .background(Capsule().fill(Brand.pillFill))
                .overlay(Capsule().fill(configuration.isPressed ? Brand.pressedFill : hover ? Brand.hover : .clear).allowsHitTesting(false))
                .overlay(Capsule().strokeBorder(Brand.hairline, lineWidth: 1).allowsHitTesting(false))
                .contentShape(Capsule())
                .onHover { hover = $0 }
        }
    }
}

/// Partecipante: chip compatta attivabile. Stato con colore del marchio **e** segno di spunta;
/// per VoiceOver resta un interruttore con tratto "selezionato".
struct VoiceChipStyle: ToggleStyle {
    let iconKey: String
    let problem: String?
    let provider: String
    var role: String? = nil

    private var roleTitle: String? {
        switch role {
        case "devil": return L("Avvocato del diavolo")
        case "checker": return L("Verificatore di fatti")
        default: return nil
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        func content(checked: Bool) -> some View {
            HStack(spacing: 4) {
                if checked {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Brand.accent)
                        .frame(width: 12)
                }
                // Spenta, il logo diventa una sagoma nel colore secondario: a colori sembrava già scelta
                // (in grigio attenuato, nello scuro, i loghi scuri sparivano).
                ProviderIcon(key: iconKey)
                    .opacity(on ? 1 : 0)
                    .overlay { if !on { Brand.secondaryText.mask { ProviderIcon(key: iconKey) } } }
                configuration.label
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let roleTitle {
                    Text(verbatim: "· " + roleTitle).font(Brand.Fonts.small).lineLimit(1)
                }
                if problem != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .imageScale(.small)
                }
            }
        }
        return Button { configuration.isOn.toggle() } label: {
            // La larghezza è sempre quella con la spunta: scegliendo, la pillola non si allarga e le
            // altre non si spostano; senza spunta il contenuto resta centrato.
            ZStack {
                content(checked: true).hidden()
                content(checked: on)
            }
            .font(Brand.Fonts.smallMedium)
            // Testo selezionato in `Brand.text` (l'accento come testo restava a 3,7:1): lo stato lo
            // dicono spunta e bordo d'accento, non il solo colore.
            .foregroundStyle(on ? AnyShapeStyle(Brand.text) : AnyShapeStyle(Brand.secondaryText))
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(Capsule().fill(on ? Brand.accent.opacity(0.16) : Color.clear))
            .overlay(Capsule().strokeBorder(on ? Brand.accent.opacity(0.7) : Brand.hairline, lineWidth: 1).allowsHitTesting(false))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(problem.map { String(format: L("Problema: %@"), $0) } ?? provider + L(" — clic destro per assegnare un ruolo"))
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityValue(problem.map { String(format: L("problema: %@"), $0) } ?? (on ? L("partecipa") : L("escluso")))
    }
}

// MARK: - Layout che va a capo

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = fitted(s, maxWidth)
            if x > 0 && x + size.width > maxWidth {
                y += lineHeight + lineSpacing
                x = 0
                lineHeight = 0
            }
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: proposal.width ?? widest, height: y + lineHeight)
    }

    /// Misura naturale, ristretta alla larghezza disponibile (il testo si tronca invece di uscire).
    private func fitted(_ s: LayoutSubview, _ maxWidth: CGFloat) -> CGSize {
        let natural = s.sizeThatFits(.unspecified)
        guard maxWidth.isFinite, natural.width > maxWidth else { return natural }
        return s.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for s in subviews {
            let size = fitted(s, bounds.width)
            if x > bounds.minX && x + size.width > bounds.maxX {
                y += lineHeight + lineSpacing
                x = bounds.minX
                lineHeight = 0
            }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// Nome di un consiglio da salvare o rinominare, come "Salva con nome" sul Mac. Rinominando con il nome di un altro
/// consiglio il pulsante resta disattivato e il motivo è scritto sotto il campo; salvando con un nome già usato si chiede
/// se sostituire quel consiglio (pulsante distruttivo "Sostituisci", HIG Alerts). Annulla ed Esc chiudono senza salvare.
private struct PresetNameSheet: View {
    let mode: ComposerView.PresetNaming
    @Binding var name: String
    let presets: [CouncilPreset]
    let commit: () -> Void
    let cancel: () -> Void
    @State private var replacing: CouncilPreset?
    @FocusState private var focused: Bool

    private var renamingID: UUID? { if case .rename(let id) = mode { id } else { nil } }
    private var clash: CouncilPreset? { CouncilPreset.named(name, in: presets, except: renamingID) }
    private var disabled: Bool { CouncilPreset.cleanName(name).isEmpty || (renamingID != nil && clash != nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(renamingID == nil ? L("Salva come consiglio") : L("Rinomina il consiglio")).font(.headline)
            Text("Partecipanti, ruoli, giudice, ricerca sul web e round attuali, applicabili in un clic.")
                .foregroundStyle(Brand.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                TextField(L("Nome"), text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit(confirm)
                if renamingID != nil, clash != nil {
                    Text(L("Esiste già un consiglio con questo nome"))
                        .font(.callout)
                        .foregroundStyle(Brand.danger)
                }
            }
            HStack {
                Spacer()
                Button(L("Annulla"), role: .cancel, action: cancel).keyboardShortcut(.cancelAction)
                Button(renamingID == nil ? L("Salva") : L("Rinomina"), action: confirm)
                    .keyboardShortcut(.defaultAction)
                    .disabled(disabled)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { focused = true }
        .confirmationDialog(replacing.map { String(format: L("Esiste già un consiglio «%@». Vuoi sostituirlo?"), $0.name) } ?? "",
                            isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }),
                            titleVisibility: .visible) {
            Button(L("Sostituisci"), role: .destructive, action: commit)
            Button(L("Annulla"), role: .cancel) {}
        } message: {
            Text(L("Il consiglio salvato prenderà la composizione attuale."))
        }
    }

    private func confirm() {
        guard !disabled else { NSSound.beep(); return }
        if renamingID == nil, let c = clash { replacing = c } else { commit() }
    }
}
