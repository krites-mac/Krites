// Contenuto della finestra principale in SwiftUI nativo: composer (nuova domanda) e dibattito.
// Sfondo e riquadri con i token di Brand.swift; nessun effetto vetro nel contenuto (linee guida macOS 26).

import AppKit
import SwiftUI

// MARK: - Radice

struct ContentRoot: View {
    var store: CouncilStore
    var openSettings: () -> Void
    var openModels: () -> Void
    var saveFile: (_ filename: String, _ text: String) -> Void

    var body: some View {
        Group {
            if let d = store.current {
                DebateView(store: store, debate: d, saveFile: saveFile)
                    .id(d.id)
            } else {
                ComposerView(store: store, openSettings: openSettings, openModels: openModels)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Corpo e colore del testo uguali in chat, barra laterale e Impostazioni; i testi piccoli
        // (didascalie, note) dichiarano il loro font e colore e restano come sono.
        .font(Brand.Fonts.body)
        .foregroundStyle(Brand.text)
        // Lo sfondo di marchio sta sotto tutta la finestra (main.swift): qui niente sfondo opaco.
        .tint(Brand.accent)
    }
}

// MARK: - Elementi comuni

/// Riquadro del contenuto: superficie del marchio, bordo sottile, angoli continui.
struct SurfaceBox: ViewModifier {
    var radius: CGFloat = 12
    var stroke: Color = Brand.hairline
    var shadow = false

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Brand.surface))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(stroke, lineWidth: 1).allowsHitTesting(false))
            .shadow(color: .black.opacity(shadow ? 0.08 : 0), radius: 14, y: 4)
    }
}

extension View {
    func surfaceBox(radius: CGFloat = 12, stroke: Color = Brand.hairline, shadow: Bool = false) -> some View {
        modifier(SurfaceBox(radius: radius, stroke: stroke, shadow: shadow))
    }
}

/// Pulsante-icona secondario: area di clic 30 pt, sfondo leggero al passaggio del mouse,
/// tooltip e nome per VoiceOver sempre presenti.
struct IconButton<Icon: View>: View {
    let label: String
    let help: String
    let action: () -> Void
    @ViewBuilder var icon: () -> Icon

    init(_ label: String, help: String? = nil, action: @escaping () -> Void, @ViewBuilder icon: @escaping () -> Icon) {
        self.label = label
        self.help = help ?? label
        self.action = action
        self.icon = icon
    }

    var body: some View {
        Button(action: action) {
            icon()
                .font(.system(size: 14))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(HoverIconStyle())
        .help(help)
        .accessibilityLabel(label)
    }
}

extension IconButton where Icon == Image {
    init(_ label: String, symbol: String, help: String? = nil, action: @escaping () -> Void) {
        self.init(label, help: help, action: action) { Image(systemName: symbol) }
    }
}

struct HoverIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { HoverBody(configuration: configuration) }

    struct HoverBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .foregroundStyle(enabled ? AnyShapeStyle(Brand.secondaryText) : AnyShapeStyle(Brand.tertiaryText))
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(configuration.isPressed ? AnyShapeStyle(Brand.pressedFill)
                              : hover && enabled ? AnyShapeStyle(Brand.hover) : AnyShapeStyle(Color.clear))
                )
                .onHover { hover = $0 }
        }
    }
}

// MARK: - Dibattito

struct DebateView: View {
    var store: CouncilStore
    let debate: DebateState
    var saveFile: (_ filename: String, _ text: String) -> Void

    @State var expanded: [String: Bool] = [:]
    /// Verdetto appena copiato ("verdict" o "turn-<n>"), per la spunta sul pulsante.
    @State var copiedKey: String?
    /// Domanda lunga mostrata per intero nell'intestazione.
    @State var questionExpanded = false
    /// Dibattito seguito dal vivo: la vista resta in fondo mentre il testo arriva e al verdetto
    /// le fasi si compattano.
    @State var watchedLive: Bool
    @State var userScrolling = false
    /// true quando la vista è lontana dal fondo (più di 300 punti). Solo un booleano: cambia di
    /// rado, mentre la distanza cambierebbe a ogni scatto e ricalcolerebbe tutta la vista.
    @State var awayFromBottom = false
    /// Agganciato in fondo, come `isPinned` della chat di Claude: finché vale, ogni cambio di altezza
    /// del contenuto riporta subito in fondo ("resnap"), quindi la vista segue il testo che arriva.
    @State var pinned: Bool
    /// Fino a questo istante gli spostamenti della vista sono di uno scorrimento animato del programma,
    /// non dell'utente (vedi la rotella in `onScrollGeometryChange`).
    @State var programmaticUntil = Date.distantPast
    /// Larghezza della colonna del contenuto: decide le card per riga.
    /// Larghezza della colonna a gradini: 0 (non ancora misurata), 1 (< 600), 600 (< 652) o 652.
    @State var contentWidth: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    /// Spazio dei nomi delle voci del rotore "Fasi" di VoiceOver.
    @Namespace var rotorNS
    /// Posizione di lettura (riga in cima e scarto): un oggetto di riferimento, scritto a ogni scatto
    /// senza ricalcolare la vista; si salva quando si lascia la discussione.
    @State var reading = ReadingTracker()

    init(store: CouncilStore, debate: DebateState, saveFile: @escaping (_ filename: String, _ text: String) -> Void) {
        self.store = store
        self.debate = debate
        self.saveFile = saveFile
        _watchedLive = State(initialValue: debate.isRunning)
        // Come una chat di Claude aperta mentre risponde: si parte agganciati in fondo anche se a scrivere è
        // una domanda di seguito (lo stato della discussione resta quello del dibattito originale, concluso).
        _pinned = State(initialValue: debate.isRunning || debate.turns.contains(where: \.isRunning))
    }

    /// Domanda di seguito in corso, se c'è.
    var runningTurn: Int? { debate.turns.last(where: \.isRunning)?.turn }

    var steps: [DebateStep] { store.steps(debate) }

    var body: some View {
        ScrollViewReader { proxy in
          // Come la chat di Claude: il contenuto scorre sopra, il campo della domanda di seguito
          // resta fisso sotto (fuori dalla vista che scorre).
          VStack(spacing: 0) {
            ScrollView {
                // Come la chat di Claude, che non virtualizza i messaggi mostrati (il "resnap" del
                // `ResizeObserver` funziona perché le altezze sono vere): la parte che può ancora crescere è una
                // pila normale. Senza domande di seguito è tutto lo svolgimento col verdetto; con le domande di
                // seguito è l'ultimo turno, e la pila pigra tiene solo la storia (dibattito e turni conclusi).
                // Con la sola ultima fase nella coda, a ogni cambio di fase la fase finita passava nella pila
                // pigra con altezze stimate: l'altezza del contenuto crollava e poi oscillava di migliaia di
                // punti, e la vista agganciata finiva dove non c'erano righe costruite (area bianca).
                // La divisione dipende dalla posizione, non da `isRunning`: alla fine del dibattito non si
                // sposta niente.
                VStack(alignment: .leading, spacing: 0) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        DebateHeader(store: store, debate: debate, questionExpanded: $questionExpanded)
                            .readingRow("debate-header", reading)
                            .id("debate-header")

                        if !debate.phases.isEmpty || debate.isRunning {
                            StepsRow(steps: steps, reduceMotion: reduceMotion) { id in
                                pinned = false
                                programmaticUntil = Date().addingTimeInterval(0.6)
                                let target = id == "verdict" && debate.verdict != nil ? "phase-verdict" : "phase-\(id)"
                                if reduceMotion { proxy.scrollTo(target, anchor: .top) }
                                else { withAnimation(.easeInOut(duration: 0.25)) { proxy.scrollTo(target, anchor: .top) } }
                            }
                            .padding(.top, 16)
                        }

                        if debate.isRunning { progressBar.padding(.top, 16) }

                        if !debate.phases.isEmpty {
                            courseHeading.padding(.top, 32)
                                .padding(.bottom, 16)
                        }

                        if !debate.turns.isEmpty {
                            ForEach(debate.phases, id: \.id) { p in
                                phaseRows(p, last: p.id == debate.phases.last?.id)
                            }
                            verdictRow
                            ForEach(Array(debate.turns.dropLast()), id: \.turn) { t in turnRows(t) }
                        }
                    }

                    // Coda.
                    if debate.turns.isEmpty {
                        ForEach(debate.phases, id: \.id) { p in phaseRows(p, last: p.id == debate.phases.last?.id) }
                        verdictRow
                    } else {
                        ForEach(Array(debate.turns.suffix(1)), id: \.turn) { t in turnRows(t) }
                    }

                    // La sonda sta su questa riga e non dietro tutta la pila: una vista AppKit alta quanto
                    // la discussione avrebbe un layer enorme.
                    Color.clear.frame(height: 1).id(Self.endID)
                        .background(BottomFollower(tracker: reading, pinned: pinned) { pinned })
                }
                // A gradini (0, stretta, una colonna, due colonne): conta solo per le soglie, e con la
                // larghezza esatta ogni pixel di ridimensionamento ricalcolava tutta la discussione.
                .onGeometryChange(for: CGFloat.self) { g in
                    let w = g.size.width
                    return w <= 0 ? 0 : w < 600 ? 1 : w < 652 ? 600 : 652
                } action: { contentWidth = $0 }
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: 980, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            // Rotore "Fasi" di VoiceOver: salta tra le intestazioni delle fasi, i verdetti e le domande
            // di seguito. La pila pigra non ha ancora costruito le righe lontane: `prepare` le porta in
            // vista prima che VoiceOver ci si sposti, sganciando dal fondo (altrimenti il resnap
            // riporterebbe subito giù).
            .accessibilityRotor(L("Fasi")) {
                ForEach(rotorTargets, id: \.id) { t in
                    AccessibilityRotorEntry(Text(t.label), id: t.id, in: rotorNS) {
                        pinned = false
                        programmaticUntil = Date().addingTimeInterval(0.6)
                        proxy.scrollTo(t.id, anchor: .top)
                    }
                }
            }
            // Si segue il testo che arriva come nella chat di Claude: agganciati, la vista scende con il
            // contenuto. Basta scorrere in su di 2 punti per sganciarsi e rileggere, e si torna agganciati
            // appena l'utente riporta la vista in fondo (nessuna soglia ampia, nessuna attesa della fine
            // dello scorrimento). Solo l'utente cambia `pinned`: la crescita del contenuto non lo tocca.
            .onScrollPhaseChange { _, new in
                userScrolling = new == .interacting || new == .decelerating
            }
            .onScrollGeometryChange(for: ScrollMetrics.self) { g in
                ScrollMetrics(offset: g.contentOffset.y,
                              distance: max(0, g.contentSize.height - g.visibleRect.maxY),
                              height: g.contentSize.height,
                              overshoot: g.visibleRect.maxY - g.contentSize.height > 2,
                              // Altezza in cui `scrollTo(id, anchor:)` allinea le righe: la vista meno gli
                              // inset (la toolbar sopra). Con `visibleRect.height` intero il ripristino della
                              // posizione di lettura finiva più in alto di y × inset (17 pt misurati).
                              viewport: g.visibleRect.height - g.contentInsets.top - g.contentInsets.bottom,
                              atTop: g.contentOffset.y + g.contentInsets.top <= 1)
            } action: { old, new in
                reading.atBottom = new.distance <= 2
                reading.viewport = new.viewport
                reading.atTop = new.atTop
                let away = new.distance > 300
                if away != awayFromBottom { awayFromBottom = away }
                // La rotella ha il suo ascolto (`WheelMonitor`, sotto). Qui restano la barra di scorrimento
                // trascinata e la tastiera, che non hanno fasi: contano solo col tasto del mouse premuto o
                // con un tasto appena premuto. Dedurre l'utente da uno spostamento ad altezza invariata
                // sganciava da solo: mentre la pila pigra si assesta la vista si muove anche così.
                // Con la barra trascinata il testo in arrivo cambia l'altezza quasi a ogni passo: col tasto
                // premuto basta che la vista salga. Dei tasti contano solo quelli di spostamento, perché
                // l'ultimo evento resta lì anche molto dopo (per esempio ⌘↩ dell'invio).
                let dragged = NSEvent.pressedMouseButtons & 1 != 0
                    && (new.height == old.height || new.offset < old.offset)
                let keyed = NSApp.currentEvent.map { $0.type == .keyDown && Self.scrollKeys.contains($0.keyCode) } ?? false
                var manual = new.offset != old.offset && Date() >= programmaticUntil && (dragged || keyed)
                // Durante il ripristino della posizione `programmaticUntil` copre l'assestamento; uno
                // spostamento a contenuto invariato lontano dall'ultimo salto del ripristino è dell'utente:
                // il ripristino si ferma e lo scorrimento torna normale.
                if reading.restoreTask != nil, new.height == old.height, new.offset != old.offset,
                   Date().timeIntervalSince(reading.lastRestoreJump) > 0.15 {
                    reading.cancelRestore()
                    programmaticUntil = .distantPast
                    manual = true
                }
                if userScrolling || manual {
                    reading.userMoved = true
                    // Sul bordo il rimbalzo non sgancia; per riagganciare bisogna scendere fino in fondo,
                    // così anche un trackpad mosso piano verso l'alto riesce a staccarsi.
                    if new.offset < old.offset - 2, new.distance > 2 { pinned = false }
                    else if new.distance <= 2, new.offset > old.offset { pinned = true }
                } else if new.overshoot && !old.overshoot {
                    // Vista oltre la fine del contenuto (righe più corte della stima della pila pigra).
                    jumpToEnd(proxy)
                } else if pinned && new.distance > 2 {
                    // Il contenuto cresce anche senza che la vista AppKit cambi cornice.
                    reading.follower?.follow()
                }
            }
            // Mentre il testo arriva l'altezza cambia di continuo e la rotella non si distingue dalla
            // crescita del contenuto: la si legge dall'evento, come l'ascolto di `wheel` di Claude.
            .background(WheelMonitor { up in
                if up {
                    // Contenuto che sta tutto nella vista: non c'è niente da rileggere.
                    guard !(reading.atTop && reading.atBottom) else { return }
                    reading.userMoved = true
                    if reading.restoreTask != nil { reading.cancelRestore() }
                    pinned = false
                } else {
                    // L'evento arriva prima che la vista si muova: si guarda dov'è finita subito dopo.
                    if reading.atBottom { pinned = true }
                    DispatchQueue.main.async { if reading.atBottom { pinned = true } }
                }
            })
            // Con il campo di seguito sotto, il testo sfuma verso il basso invece di essere tagliato di netto.
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    if store.canFollowUp(debate) {
                        LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                            .frame(height: 28)
                    }
                }
                // Sopra, la maschera arriva fin sotto la toolbar: il testo che scorre passa sotto i
                // pulsanti con l'effetto bordo, invece di essere tagliato di netto al bordo della toolbar.
                .ignoresSafeArea(.container, edges: .top)
            }
            // Come nella chat di Claude: un pulsante rotondo con la freccia, in basso al centro,
            // compare quando non si è in fondo (dal vivo: quando ci si è sganciati).
            .overlay(alignment: .bottom) {
                let live = debate.isRunning || runningTurn != nil
                let show = live ? !pinned : awayFromBottom
                ZStack {
                if show {
                    let title = L("Vai in fondo")
                    Button {
                        // Come `scrollToBottom` di Claude: salto immediato e aggancio.
                        pinned = true
                        jumpToEnd(proxy)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: Brand.bodySize))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .background(Circle().fill(Brand.surface))
                    .shadow(color: .black.opacity(0.15), radius: 4, y: 1)
                    .help(title)
                    .accessibilityLabel(title)
                    .padding(.bottom, 18)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: show)
            }

            if store.canFollowUp(debate) {
                FollowupBar(store: store, debate: debate)
            }
          }
          // Posizione di lettura, come la chat di Claude: si salva lasciando la discussione (la vista si
          // ricrea a ogni discussione) e si ripristina riaprendola.
          .onAppear { restoreReading(proxy) }
          .onDisappear { saveReading() }
          // VoiceOver: un solo annuncio quando arrivano risposte, mai uno per ogni aggiornamento. Solo
          // dal vivo: aprendo una discussione dalla cronologia le risposte ci sono già.
          .onChange(of: answeredCards) { old, new in
              guard debate.isRunning else { return }
              let before = Set(old.map(\.key))
              let names = new.filter { !before.contains($0.key) }.map(\.title)
              guard !names.isEmpty else { return }
              let text = names.count == 1 ? String(format: L("Ha risposto %@"), names[0])
                  : String(format: L("Hanno risposto: %@"), names.joined(separator: ", "))
              AccessibilityNotification.Announcement(text).post()
          }
          // Inviata una domanda di seguito: si va in fondo e si resta agganciati mentre arriva la
          // risposta, come nella chat di Claude.
          .onChange(of: debate.turns.count) { old, new in
              guard new > old, runningTurn != nil else { return }
              pinned = true
              Task { @MainActor in
                  try? await Task.sleep(for: .milliseconds(60))
                  jumpToEnd(proxy)
              }
          }
          // Arrivato il verdetto (scelta dell'utente): le fasi del dibattito si compattano da sole e
          // la vista va all'inizio del risultato. Una fase si riapre con un clic sull'intestazione.
          .onChange(of: debate.verdict != nil) { had, has in
              // Solo dal vivo: aperta dalla cronologia la discussione ha già le fasi compresse.
              guard !had, has, watchedLive else { return }
              collapsePhases(debate.phases, prefix: "")
              pinned = false
              scrollToResult("phase-verdict", proxy)
          }
          // Lo stesso per il verdetto di un turno del consiglio; nella risposta rapida si compattano solo
          // le fasi (la ricerca) e la vista resta agganciata in fondo mentre arriva il testo.
          .onChange(of: debate.turns.map { $0.verdict != nil || $0.answer?.text != nil }) { old, new in
              // Solo turni già presenti prima (arrivati dal vivo), non quelli caricati aprendo la discussione.
              for (i, t) in debate.turns.enumerated() where i < old.count && i < new.count && new[i] && !old[i] {
                  collapsePhases(t.phases, prefix: "turn-\(t.turn)-")
                  guard !t.isQuick, t.verdict != nil else { continue }
                  pinned = false
                  scrollToResult("turn-\(t.turn)-verdict", proxy)
              }
          }
        }
    }

    /// Come in una chat, il risultato viene dopo lo svolgimento e prima delle domande di seguito: il
    /// verdetto, con la sintesi del dibattito in fondo. Una sola riga con un'identità sola per segnaposto e
    /// verdetto: con due rami `if/else` entrambi con id "phase-verdict" la pila pigra aveva due righe con lo
    /// stesso id nello stesso aggiornamento e restava bloccata sul segnaposto (e con lei la vista).
    @ViewBuilder
    var verdictRow: some View {
        if debate.verdict != nil || (debate.isRunning && debate.judging) {
            DebateResult(debate: debate, text: debate.verdict.map(debate.named), draft: debate.verdictDraft.map(debate.named), verdictBy: debate.verdictBy,
                         judgeParticipated: debate.verdictJudgeParticipated,
                         confidence: debate.confidence, key: "verdict", copiedKey: $copiedKey)
                .accessibilityRotorEntry(id: "phase-verdict", in: rotorNS)
                .readingRow("phase-verdict", reading)
                .id("phase-verdict")
                .padding(.top, 32)
        }
    }

}
