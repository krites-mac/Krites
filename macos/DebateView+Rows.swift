import SwiftUI
import AppKit

// DebateView: avanzamento, righe delle fasi e turni di seguito.

extension DebateView {
    // MARK: Avanzamento determinato e Interrompi

    var progressBar: some View {
        let pr = store.progress(debate)
        let current = steps.first { $0.state == .current }
        let label = debate.judging || current?.id == "verdict" ? debate.statusText : (current?.heading ?? debate.statusText)
        return HStack(alignment: .center, spacing: 16) {
            let count = CouncilStore.progressCount(done: pr.done, total: pr.total, streaming: pr.streaming)
            ProgressView(value: Double(pr.done), total: Double(pr.total)) {
                Text(label).font(Brand.Fonts.bodyMedium)
            } currentValueLabel: {
                Text(count).font(Brand.Fonts.small).foregroundStyle(Brand.secondaryText).monospacedDigit()
            }
            .progressViewStyle(.linear)
            // Barra nell'argilla dei marcatori delle fasi, non nell'azzurro di sistema.
            .tint(Brand.clay)
            .accessibilityValue(label + ", " + count)

            IconButton(L("Interrompi"), symbol: "stop.circle",
                       help: L("Interrompi (⌘.). Le risposte già arrivate restano salvate.")) {
                Task { await store.cancel() }
            }
            .keyboardShortcut(".", modifiers: .command)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .surfaceBox(radius: 12)
    }

    // MARK: Svolgimento (dibattito concluso)

    var courseHeading: some View {
        let answers = debate.phases.filter { $0.id != "research" }.reduce(0) { $0 + $1.cards.filter { $0.text != nil }.count }
        let rounds = store.roundCount(debate)
        let scope = String.localizedStringWithFormat(L("Risposte iniziali e %d round"), rounds)
        let count = String.localizedStringWithFormat(L("%d risposte"), answers)
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(L("Svolgimento")).font(Brand.Fonts.section)
                    .accessibilityAddTraits(.isHeader)
                Text(scope + " · " + count)
                    .font(Brand.Fonts.small)
                    .foregroundStyle(Brand.secondaryText)
            }
            Spacer(minLength: 8)
            HStack(spacing: 2) {
                IconButton(L("Espandi tutti"), symbol: "rectangle.expand.vertical",
                           help: L("Espandi tutti i round (⌥⌘→)")) { setAll(true) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                IconButton(L("Comprimi tutti"), symbol: "rectangle.compress.vertical",
                           help: L("Comprimi tutti i round (⌥⌘←)")) { setAll(false) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
            }
        }
    }

    func setAll(_ open: Bool) {
        for p in debate.phases { setExpanded(p.id, open) }
    }

    // MARK: Round

    /// Fase aperta? Scelta dell'utente o, in mancanza, aperta finché manca il risultato.
    func isExpanded(_ key: String, in t: DebateState? = nil) -> Bool {
        let fallback = t.map { $0.verdict == nil && $0.answer?.text == nil } ?? (debate.verdict == nil)
        return expanded[key] ?? store.expandedPhases[debate.id]?[key] ?? fallback
    }

    func setExpanded(_ id: String, _ open: Bool) {
        // Aprire o chiudere una fase è per leggerla: la vista non deve riportare in fondo.
        pinned = false
        expanded[id] = open
        store.expandedPhases[debate.id, default: [:]][id] = open
    }

    /// Tappa del percorso: numero su una linea verticale, intestazione cliccabile, card sotto.
    /// Restituisce più righe (intestazione + una riga per coppia di card) perché la pila pigra
    /// costruisca solo quelle visibili; la linea del percorso è disegnata riga per riga.
    /// `t`: turno di una domanda di seguito (nil = dibattito originale); le sue righe hanno
    /// identità e stato di apertura propri ("turn-<n>-…").
    @ViewBuilder
    func phaseRows(_ p: PhaseState, last: Bool, in t: DebateState? = nil) -> some View {
        let d = t ?? debate
        let prefix = t.map { "turn-\($0.turn)-" } ?? ""
        let key = prefix + p.id
        let open = isExpanded(key, in: t)
        let state = store.phaseState(p, in: d)
        let toggle = {
            if reduceMotion { setExpanded(key, !open) }
            else { withAnimation(.easeOut(duration: 0.18)) { setExpanded(key, !open) } }
        }
        // Card per riga: due se il contenuto è largo.
        // La ricerca ha una sola card (il dossier): sempre a tutta larghezza.
        let cols = p.id != "research" && contentWidth >= 652 ? 2 : 1
        let rows = open && !p.cards.isEmpty
            ? stride(from: 0, to: p.cards.count, by: cols).map { Array(p.cards[$0..<min($0 + cols, p.cards.count)]) }
            : []
        let gap: CGFloat = last ? 0 : 24

        // Fase aperta: la linea si interrompe, le card ne occupano il posto.
        TimelineRow(line: !last && rows.isEmpty, lineTop: 34, bottom: rows.isEmpty ? gap : 0) {
            StepMarker(phaseID: p.id, state: state, reduceMotion: reduceMotion)
        } content: {
            Button(action: toggle) {
                // Fase chiusa e non in corso: una sola riga con il riassunto (es. "Round 2 — Revisione:
                // A cambiamenti sostanziali, B nessun cambiamento").
                PhaseHeader(eyebrow: store.phaseEyebrow(p.id, in: d),
                            name: CouncilStore.phaseNames[p.id] ?? p.title,
                            description: CouncilStore.phaseDescriptions[p.id],
                            note: p.note, state: state, meta: phaseMeta(p, state),
                            expanded: open, canExpand: !p.cards.isEmpty,
                            reduceMotion: reduceMotion,
                            compact: open || state == .current ? nil
                                : (title: compactTitle(p), summary: store.phaseSummary(p, in: d)),
                            narrow: contentWidth > 0 && contentWidth < 600)
            }
            .buttonStyle(PhaseHeaderStyle())
            .disabled(p.cards.isEmpty)
            .accessibilityValue(p.cards.isEmpty ? "" : open ? L("espanso") : L("compresso"))
            .accessibilityRotorEntry(id: "\(prefix)phase-\(p.id)", in: rotorNS)
            .help(p.cards.isEmpty ? "" : open ? L("Comprimi la fase") : L("Espandi la fase"))
        }
        .readingRow("\(prefix)phase-\(p.id)", reading)
        .id("\(prefix)phase-\(p.id)")

        // Identità che cambia con le colonne: passando da 1 a 2 card per riga la pila pigra non
        // deve riusare l'altezza misurata per la riga a card singola (il testo uscirebbe dalla card).
        // Card senza rientro: a tutta larghezza, non nella colonna del percorso.
        ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
            CardsRow(cards: row, cols: cols, running: d.isRunning, since: p.startedAt,
                     roles: p.id == "critique" ? d.participants.compactMapValues(\.role) : [:])
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, i == 0 ? 10 : 12)
                .padding(.bottom, i == rows.count - 1 ? gap : 0)
                .readingRow("\(prefix)\(p.id)-\(cols)-\(i)", reading)
                .id("\(prefix)\(p.id)-\(cols)-\(i)")
            .transition(.opacity)
        }
    }

    /// Nome della fase nella riga compressa: "Risposte iniziali", "Round 2 — Revisione".
    func compactTitle(_ p: PhaseState) -> String {
        let name = CouncilStore.phaseNames[p.id] ?? p.title
        guard let i = CouncilStore.phaseOrder.firstIndex(of: p.id), i > 0 else { return name }
        return String(format: L("Round %d — %@"), i, name)
    }

    /// "3 di 5 risposte" (o "2 in arrivo · 0 di 5 complete" mentre scrivono) durante la fase;
    /// "5 risposte · fino a 41 s" a fase chiusa.
    func phaseMeta(_ p: PhaseState, _ state: StepState) -> String? {
        if p.cards.isEmpty { return nil }
        let arrived = p.cards.filter { !$0.waiting }.count
        if state == .current {
            return CouncilStore.progressCount(done: arrived, total: p.cards.count, streaming: p.cards.filter(\.streaming).count)
        }
        let answered = p.cards.filter { $0.text != nil }.count
        var parts = [String.localizedStringWithFormat(L("%d risposte"), answered)]
        let missing = p.cards.count - answered
        if missing > 0 { parts.append(String(format: L("%d senza risposta"), missing)) }
        if let longest = p.cards.compactMap(\.seconds).max() { parts.append(String(format: L("fino a %d s"), Int(longest.rounded()))) }
        return parts.joined(separator: " · ")
    }
}

extension DebateView {
    // MARK: Domande di seguito

    /// Un turno di seguito come righe della pila pigra: domanda, eventuale ricerca, poi la risposta
    /// rapida o le fasi del consiglio con il verdetto. Ogni riga ha un'identità con il turno.
    @ViewBuilder
    func turnRows(_ t: DebateState) -> some View {
        let n = t.turn
        TurnQuestion(turn: t)
            .accessibilityRotorEntry(id: "turn-\(n)-question", in: rotorNS)
            .readingRow("turn-\(n)-question", reading)
            .id("turn-\(n)-question")
            .padding(.top, 40)
            .padding(.bottom, 16)

        if t.isQuick {
            ForEach(Array(t.phases.enumerated()), id: \.element.id) { i, p in
                phaseRows(p, last: i == t.phases.count - 1, in: t)
            }
            if let a = t.answer {
                // La card è già un elemento unico per VoiceOver (chi risponde, stato, testo): il turno va
                // nel suggerimento, un contenitore attorno ne nasconderebbe l'etichetta.
                CardView(card: a, running: t.isRunning, since: t.startedAt)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHint(String(format: L("Risposta alla domanda di seguito %d"), n))
                    .accessibilityRotorEntry(id: "turn-\(n)-answer", in: rotorNS)
                    .readingRow("turn-\(n)-answer", reading)
                    .id("turn-\(n)-answer")
                    .padding(.top, t.phases.isEmpty ? 0 : 24)
            } else {
                turnStatus(t).id("turn-\(n)-status")
            }
        } else {
            // Turno del consiglio: come il dibattito originale, lo svolgimento e poi il risultato
            // (o il segnaposto mentre il giudice scrive).
            let gap: CGFloat = t.phases.isEmpty ? 0 : 32
            ForEach(Array(t.phases.enumerated()), id: \.element.id) { i, p in
                phaseRows(p, last: i == t.phases.count - 1, in: t)
            }
            // Segnaposto e verdetto in una sola riga con un solo id (vedi il verdetto del dibattito).
            if t.verdict != nil || (t.isRunning && t.judging) {
                DebateResult(debate: debate, text: t.verdict.map(t.named), draft: t.verdictDraft.map(t.named), verdictBy: t.verdictBy,
                             judgeParticipated: t.verdictJudgeParticipated, confidence: t.confidence, key: "turn-\(n)", copiedKey: $copiedKey)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(String(format: L("Verdetto della domanda di seguito %d"), n))
                    .accessibilityRotorEntry(id: "turn-\(n)-verdict", in: rotorNS)
                    .readingRow("turn-\(n)-verdict", reading)
                    .id("turn-\(n)-verdict")
                    .padding(.top, gap)
            } else if !t.isRunning || t.phases.isEmpty {
                turnStatus(t).id("turn-\(n)-status").padding(.top, gap)
            }
        }
    }

    /// Stato del turno senza risultato: in attesa (con la rotella) o fermato, con il motivo.
    func turnStatus(_ t: DebateState) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if t.isRunning {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: t.status == "failed" ? "xmark.octagon" : "stop.circle")
                    .foregroundStyle(t.status == "failed" ? AnyShapeStyle(Brand.danger) : AnyShapeStyle(Brand.secondaryText))
                    .accessibilityHidden(true)
            }
            Text(t.isRunning ? t.statusText : (t.status == "done" ? L("Nessuna risposta.") : t.statusText))
                .foregroundStyle(Brand.secondaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Brand.Fonts.body)
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surfaceBox(radius: 12)
        .accessibilityElement(children: .combine)
    }
}
