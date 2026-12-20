// Prove delle funzioni pure dell'app (compilate da tests/swift/run.sh con i file puri di macos/).
// Ogni prova descrive il comportamento attuale: se cambia, la prova va aggiornata di proposito.

import Foundation

var total = 0
var failures: [String] = []

// Swift 6: il codice di primo livello è sul main actor, come i contatori; anche `check`.
@MainActor func check<T: Equatable>(_ got: T, _ want: T, _ name: String, line: Int = #line) {
    total += 1
    if got != want { failures.append("riga \(line) – \(name)\n    atteso:  \(want)\n    ottenuto: \(got)") }
}

// MARK: parseMarkdownBlocks

check(parseMarkdownBlocks(""), [], "testo vuoto")
check(parseMarkdownBlocks("# Titolo"), [.heading(level: 1, text: "Titolo")], "titolo")
check(parseMarkdownBlocks("### Sotto ###"), [.heading(level: 3, text: "Sotto")], "titolo con # in chiusura")
check(parseMarkdownBlocks("a\nb\n\nc"), [.paragraph("a\nb"), .paragraph("c")], "paragrafi")
check(parseMarkdownBlocks("a\r\nb"), [.paragraph("a\nb")], "a capo di Windows")
check(parseMarkdownBlocks("- uno\n- due"),
      [.list([MarkdownListItem(level: 0, marker: "•", ordered: false, text: "uno"),
              MarkdownListItem(level: 0, marker: "•", ordered: false, text: "due")])], "elenco puntato")
check(parseMarkdownBlocks("1. a\n2. b"),
      [.list([MarkdownListItem(level: 0, marker: "1.", ordered: true, text: "a"),
              MarkdownListItem(level: 0, marker: "2.", ordered: true, text: "b")])], "elenco numerato")
check(parseMarkdownBlocks("- uno\n  segue"),
      [.list([MarkdownListItem(level: 0, marker: "•", ordered: false, text: "uno\nsegue")])], "continuazione di un punto")
check(parseMarkdownBlocks("| A | B |\n|---|---|\n| 1 | 2 |"), [.table(header: ["A", "B"], rows: [["1", "2"]])], "tabella")
check(parseMarkdownBlocks("| A |\n|---|\n| 1 | 2 |"), [.table(header: ["A"], rows: [["1"]])], "riga di tabella troppo lunga")
check(parseMarkdownBlocks("```swift\nlet x = 1\n```"), [.code(language: "swift", text: "let x = 1")], "codice")
check(parseMarkdownBlocks("```\naperto"), [.code(language: "", text: "aperto")], "codice non chiuso")
check(parseMarkdownBlocks("---"), [.rule], "riga orizzontale")
check(parseMarkdownBlocks("> citazione"), [.quote([.paragraph("citazione")])], "citazione")
check(parseMarkdownBlocks(String(repeating: ">", count: 50) + " x").count, 1, "citazioni annidate a fondo")
check(parseMarkdownBlocks("<b>html</b>"), [.paragraph("<b>html</b>")], "l'HTML resta testo")

// MARK: UpdateCheck.isNewer (ReleaseText)

check(ReleaseText.isNewer("0.10.0", than: "0.9.1"), true, "confronto numerico")
check(ReleaseText.isNewer("0.5.5", than: "0.5.5"), false, "stessa versione")
check(ReleaseText.isNewer("1.0", than: "1.0.0"), false, "componenti mancanti = 0")
check(ReleaseText.isNewer("0.5.6-beta", than: "0.5.5"), true, "suffisso ignorato")
check(ReleaseText.isNewer("0.5.4", than: "0.5.5"), false, "più vecchia")

// MARK: ReleaseNotesMarkdown.clean

check(ReleaseNotesMarkdown.clean("## What's Changed\n* fix crash by @someone in https://github.com/a/b/pull/1\n\n**Full Changelog**: https://github.com/a/b/compare/v1...v2"),
      "* fix crash", "note generate da GitHub")
check(ReleaseNotesMarkdown.clean("## Novità\n- **Nuovo** [pagina](https://example.com) `codice`"),
      "## Novità\n- **Nuovo** [pagina](https://example.com) `codice`", "il Markdown resta")
check(ReleaseNotesMarkdown.clean("## What's Changed\n\n**Full Changelog**: https://x"), "", "niente di utile")
check(ReleaseNotesMarkdown.clean("a\r\n\n\n\nb\n\n"), "a\n\nb", "una sola riga vuota di fila, nessuna in coda")
check(parseMarkdownBlocks("a\rb"), [.paragraph("a\nb")], "a capo del vecchio Mac")

// MARK: debateTitle

check(debateTitle("  Titolo del giudice  ", question: "q"), "Titolo del giudice", "titolo del giudice")
check(debateTitle("", question: "come funziona il nucleare? e poi altro"), "Come funziona il nucleare?", "prima frase con ?")
check(debateTitle(nil, question: "uno due tre quattro cinque sei sette otto nove dieci"),
      "Uno due tre quattro cinque sei sette…", "prime 7 parole")
check(debateTitle(nil, question: "  spazi \n  e a capo  "), "Spazi e a capo", "spazi compressi")

// MARK: machineValue (MachineLine)

let changes = ["nessuno": "nessuno", "minori": "minori", "sostanziali": "sostanziali",
               "none": "nessuno", "minor": "minori", "substantial": "sostanziali"]
let trust = ["alta": "alta", "media": "media", "bassa": "bassa", "high": "alta", "medium": "media", "low": "bassa"]
check(MachineLine.value("testo\nCAMBIAMENTI: minori", keys: "CAMBIAMENTI|CHANGES", map: changes), "minori", "riga semplice")
check(MachineLine.value("**FIDUCIA:** alta", keys: "FIDUCIA|CONFIDENCE", map: trust), "alta", "con asterischi")
check(MachineLine.value("Confidence: High", keys: "FIDUCIA|CONFIDENCE", map: trust), "alta", "inglese, maiuscole")
check(MachineLine.value("FIDUCIA: bassa\n…\nFIDUCIA: media", keys: "FIDUCIA|CONFIDENCE", map: trust), "media", "vale l'ultima")
check(MachineLine.value("nessuna riga", keys: "FIDUCIA|CONFIDENCE", map: trust), nil, "assente")

// MARK: MachineLine.rewrite

func rewritten(_ text: String, _ kind: MachineLine.Kind = .changes) -> String? {
    MachineLine.rewrite(text, kind: kind) { "<\($0)>" }?.text
}
check(rewritten("testo\nCAMBIAMENTI: minori"), "testo\n\n*<minori>*", "riga in coda diventa frase")
check(rewritten("- voce\n**FIDUCIA:** Alta.", .trust), "- voce\n\n*<alta>*", "con asterischi, paragrafo suo")
check(rewritten("testo\n\n**CHANGES: substantial**\n"), "testo\n\n*<sostanziali>*", "inglese")
check(rewritten("a\nCAMBIAMENTI: minori (la data)"), "a\n\n*<minori>* (la data)", "commento tra parentesi")
check(rewritten("a\nCAMBIAMENTI: minori — corretta la data."), "a\n\n*<minori>* — corretta la data", "commento con trattino")
check(rewritten("a\nCAMBIAMENTI: minori, rinominato `foo`"), "a\n\n*<minori>* — rinominato `foo`", "codice in coda intatto")
check(rewritten("a\n**CAMBIAMENTI: minori** corretto *3*"), "a\n\n*<minori>* — corretto *3*", "corsivo in coda intatto")
check(rewritten("    codice\n\nCAMBIAMENTI: minori"), "    codice\n\n*<minori>*", "rientro iniziale intatto")
check(MachineLine.rewrite("a\nFIDUCIA: bassa", kind: .trust) { $0 }?.value, "bassa", "valore restituito")
check(rewritten("CAMBIAMENTI: nessuno | minori | sostanziali"), nil, "istruzioni ricopiate")
check(rewritten("i CAMBIAMENTI: minori restano"), nil, "in mezzo a una frase")
check(rewritten("```\nCAMBIAMENTI: minori\n```"), nil, "nel codice")
check(rewritten("FIDUCIA: alta"), nil, "riga dell'altra fase")
check(rewritten("CAMBIAMENTI: minorità"), nil, "parola più lunga")
check(rewritten("*<minori>*"), nil, "già riscritta")

func hidden(_ text: String) -> String { MachineLine.hidingTrailing(text, kind: .changes) }
check(hidden("testo\nCAMBIAMENTI: minori"), "testo", "riga completa nascosta")
check(hidden("testo\n**CAMBI"), "testo", "riga a metà")
check(hidden("testo\nCAMBIAMENTI"), "testo", "chiave senza due punti")
check(hidden("testo\nCambiare idea è lecito"), "testo\nCambiare idea è lecito", "prosa intatta")
check(hidden("testo\nCAMBIAMENTI climatici"), "testo\nCAMBIAMENTI climatici", "titolo maiuscolo intatto")
check(hidden("testo\nCamb"), "testo\nCamb", "inizio di parola in minuscolo intatto")
check(hidden("CAMBIAMENTI: minori\naltro testo"), "CAMBIAMENTI: minori\naltro testo", "solo in coda")

// MARK: VerifyPoints

let verdict = "## Risposta\nSì.\n\n## Dove divergono\nConcordano.\n\n## Da verificare\n- Il dato del **40%** [B].\n- La data [A, C].\n\n## Perché questa risposta\nPerché sì."
let section = VerifyPoints.section(in: verdict)
check(section?.body, "- Il dato del **40%** [B].\n- La data [A, C].", "sezione estratta")
check(section?.language, "it", "lingua italiana")
check(section.map { verdict.components(separatedBy: "\n")[$0.end] }, "## Perché questa risposta", "fine della sezione")
func body(_ title: String, _ text: String = "- x [A]") -> VerifyPoints.Section? {
    VerifyPoints.section(in: "## Risposta\nr\n## \(title)\n\(text)")
}
for (title, lang) in [("To Verify", "en"), ("Points to be verified", "en"), ("**Por verificar**", "es"), ("À vérifier", "fr"),
                      ("Zu überprüfen", "de"), ("Te verifiëren", "nl"), ("Da verificare:", "it")] {
    check(body(title)?.language, lang, "titolo \(title)")
}
check(body("A verificar", "- Não há dados [A]")?.language, "pt", "portoghese")
check(VerifyPoints.section(in: "## Risposta\nr\n## Perché questa risposta\np"), nil, "sezione assente")
check(body("Da verificare", ""), nil, "sezione vuota")
check(body("Da verificare", "Nessun punto da verificare."), nil, "dichiarata vuota")
check(body("To verify", "- None."), nil, "dichiarata vuota in inglese")
check(body("Da verificare", "Nessuno studio conferma il dato [B].") != nil, true, "punto che inizia con Nessuno")
check(body("Da verificare", "Nessuna fonte indipendente conferma l'efficacia dichiarata.") != nil, true, "punto senza citazioni che inizia con Nessuna")
check(body("Da verificare", "Non ci sono dati indipendenti sull'efficacia.") != nil, true, "mancanza di dati è un punto")
for real in ["Nulla conferma l'efficacia dichiarata.", "None of the answers cite a source for the speed claim.", "Niente prova che il dato sia aggiornato."] {
    check(body("Da verificare", real) != nil, true, "punto vero: \(real)")
}
for empty in ["Nulla da verificare.", "None to report.", "Nothing significant.", "Nessuno.", "Niente da segnalare.", "Non ci sono punti da verificare.", "No major factual claims need verification.", "Nothing to verify.", "Aucun point à vérifier."] {
    check(body("Da verificare", empty), nil, "dichiarata vuota: \(empty)")
}
check(VerifyPoints.section(in: "## 答え\na\n## 相違点\nb\n## 要確認\n- c [A]\n## 理由\nd")?.body, "- c [A]", "altra lingua: terza sezione")
check(VerifyPoints.section(in: "## 答え\na\n## 理由\nd"), nil, "altra lingua senza quattro sezioni")
check(VerifyPoints.section(in: "## Risposta\na\n## Extra\nb\n## Dove divergono\nc\n## Perché questa risposta\nd"), nil, "italiano senza sezione")
check(VerifyPoints.section(in: "## Risposta\n```\n## Da verificare\n- no\n```"), nil, "titolo nel codice")

check(VerifyPoints.points("- uno\n  segue\n  - sotto\n- due\n\nparagrafo"), ["- uno\n  segue\n  - sotto", "- due", "paragrafo"], "punti")
let fallback = (intro: "Intro:", answer: "R")
let q = VerifyPoints.question(section!, maxLength: 10_000, fallback: fallback)
check(q.text.hasSuffix(":\n\n- Il dato del 40% Risposta B.\n- La data Risposta A, Risposta C."), true, "domanda con le lettere a parole")
check([q.included, q.total], [2, 2], "tutti i punti")
let unknown = VerifyPoints.Section(body: "uno [A]\n\n- due", end: 0, language: nil)
check(VerifyPoints.question(unknown, maxLength: 100, fallback: fallback).text, "Intro:\n\n- uno R A\n- due", "frase dell'interfaccia")
let short = VerifyPoints.question(unknown, maxLength: 18, fallback: fallback)
check(short.text, "Intro:\n\n- uno R A", "punti interi entro il limite")
check([short.included, short.total], [1, 2], "punti esclusi contati")
let tiny = VerifyPoints.question(.init(body: "- " + String(repeating: "😀", count: 50), end: 0, language: nil), maxLength: 20, fallback: fallback)
check(tiny.text.utf16.count <= 20 && tiny.text.hasSuffix("…"), true, "primo punto accorciato entro il limite UTF-16")
check([tiny.cut, short.cut], [true, false], "accorciamento segnalato")

// MARK: RenameTitle

check(RenameTitle.clean("  Titolo  "), "Titolo", "spazi ai lati tolti")
check(RenameTitle.clean("riga uno\nriga due"), "riga uno riga due", "a capo diventa spazio")
check(RenameTitle.clean("a\r\nb\n\nc"), "a b c", "a capo di Windows e righe vuote")
check(RenameTitle.clean(" \n "), "", "solo spazi e a capo: vuoto")
check(RenameTitle.clean("\tTab\t"), "Tab", "tabulazioni ai lati tolte")
check(RenameTitle.clean("Città è già"), "Città è già", "accenti invariati")
check(RenameTitle.maxLength, 120, "limite uguale al motore")

// MARK: JudgeUsed

check(JudgeUsed(["id": "gemini", "label": "Gemini", "participated": true]),
      JudgeUsed(["id": "gemini", "label": "Gemini", "participated": true]), "campi letti")
check(JudgeUsed(["id": "gemini", "label": "Gemini 3.5 Flash", "participated": true])?.label, "Gemini 3.5 Flash", "etichetta")
check(JudgeUsed(["id": "gemini", "label": "Gemini", "participated": true])?.participated, true, "ha partecipato")
check(JudgeUsed(["id": "gpt-oss", "label": "GPT-OSS"])?.participated, false, "participated assente = false")
check(JudgeUsed(["id": "qwen"])?.label, "qwen", "senza etichetta: l'id")

let names = ["A": "Gemini", "B": "Qwen"]
check(VerdictNames.apply("[A] ha ragione, [A, B] concordano.", names: names), "Gemini ha ragione, Gemini, Qwen concordano.", "citazioni tra parentesi quadre")
check(VerdictNames.apply("La risposta B sbaglia. Risposte A e B: ok (A, B).", names: names), "La risposta di Qwen sbaglia. Risposte di Gemini e Qwen: ok (Gemini, Qwen).", "forme dei verdetti vecchi")
check(VerdictNames.apply("A differenza di prima, vitamina B. [A](https://x.it) [C] Risposta C, Risposta Al", names: names), "A differenza di prima, vitamina B. [A](https://x.it) [C] Risposta C, Risposta Al", "niente falsi positivi")
check(VerdictNames.apply("| Punto | [A] | B |\n|---|---|---|\n| x | A | no |", names: names), "| Punto | Gemini | Qwen |\n|---|---|---|\n| x | A | no |", "intestazione della tabella")
check(VerdictNames.apply("[Risposta A]: la risposta corretta è la (B), Risposta B.", names: names), "Gemini: la risposta corretta è la (B), Risposta B.", "scelta multipla nel formato attuale")
check(VerdictNames.apply("[A]", names: [:]), "[A]", "senza partecipanti")
check(JudgeUsed(["id": "", "label": " "]) == nil, true, "vuoto: nessun giudice")
check(JudgeUsed(nil) == nil, true, "assente (discussioni vecchie)")
check(JudgeUsed(NSNull()) == nil, true, "null")
check(JudgeUsed("gemini") == nil, true, "tipo sbagliato")

// MARK: formule

let taylor = "Definizione di serie di Taylor – Per una funzione \\(f\\) con derivate di tutti gli ordini in un punto \\(a\\), la serie di Taylor è\n\\[\nf(x)=\\sum_{n=0}^{\\infty}\\frac{f^{(n)}(a)}{n!}(x-a)^{n}.\n\\]\n(OpenStax, 2023-2024 edizione, sezione 6.3)"
check(parseMarkdownBlocks(taylor), [
    .paragraph("Definizione di serie di Taylor – Per una funzione \\(f\\) con derivate di tutti gli ordini in un punto \\(a\\), la serie di Taylor è"),
    .math("f(x)=\\sum_{n=0}^{\\infty}\\frac{f^{(n)}(a)}{n!}(x-a)^{n}."),
    .paragraph("(OpenStax, 2023-2024 edizione, sezione 6.3)"),
], "esempio di Taylor")
check(extractInlineMath("Definizione di serie di Taylor – Per una funzione \\(f\\) con derivate di tutti gli ordini in un punto \\(a\\), la serie di Taylor è").formulas.map(\.latex), ["f", "a"], "formule nel testo")
check(parseMarkdownBlocks("$$\na = 1\n- b\n$$"), [.math("a = 1\n- b")], "formula su più righe")
check(parseMarkdownBlocks("\\[ x^2 \\]."), [.math("x^2 .")], "formula su una riga con punto")
check(parseMarkdownBlocks("$$x$$ e poi"), [.paragraph("$$x$$ e poi")], "frase che continua: formula nel testo")
check(parseMarkdownBlocks("\\[\nx\n\\] dove"), [.math("x"), .paragraph("dove")], "testo dopo la chiusura")
check(parseMarkdownBlocks("testo\n\\[\nf(x)"), [.paragraph("testo\n\\[\nf(x)")], "formula non chiusa")
check(extractInlineMath("la \\(x + y").formulas.count, 0, "formula nel testo non chiusa")
check(extractInlineMath("sia $x \\to 0$ e $y=mx+q$, $2x$").formulas.map(\.latex), ["x \\to 0", "y=mx+q", "2x"], "dollaro singolo")
for money in ["costa $5 o $10", "da 5 $ a 10 $", "$5/$10", "US$ 3 e US$ 4", "$HOME/$USER", "prezzo: $5, sconto $2 \\$"] {
    check(extractInlineMath(money).formulas.count, 0, "valuta: \(money)")
}
check(extractInlineMath("usa `\\(x\\)` e `$y$`").formulas.count, 0, "dentro il codice")
check(parseMarkdownBlocks("```\n\\[\nx\n\\]\n```"), [.code(language: "", text: "\\[\nx\n\\]")], "blocco di codice")
check(extractInlineMath("fonte \\[1\\] citata").formulas.count, 0, "parentesi quadre con escape")
check(parseMarkdownBlocks("| A |\n|---|\n| \\(|x|\\) |"), [.table(header: ["A"], rows: [["\\(|x|\\)"]])], "formula in cella di tabella")
check(parseMarkdownBlocks("- serie:\n  \\[\n  - x\n  \\]\n- due"),
      [.list([MarkdownListItem(level: 0, marker: "•", ordered: false, text: "serie:\n\\[\n- x\n\\]"),
              MarkdownListItem(level: 0, marker: "•", ordered: false, text: "due")])], "formula in un punto di elenco")
check(parseMarkdownBlocks("1. \\[\nx\n\\]"),
      [.list([MarkdownListItem(level: 0, marker: "1.", ordered: true, text: "\\[\nx\n\\]")])], "punto che apre la formula")
check(latexToUnicode("\\frac{f^{(n)}(a)}{n!}(x-a)^{n}"), "(f⁽ⁿ⁾(a))/(n!)(x−a)ⁿ", "frazione in Unicode")
check(latexToUnicode("\\sum_{n=0}^{\\infty} \\alpha\\to\\sqrt{x+1}"), "∑ₙ₌₀^∞ α → √(x+1)", "sommatoria e radice")
check(latexToUnicode("\\left( \\foo \\right."), "( foo", "comando sconosciuto")
check(parseMarkdownBlocks("\\[1\\]"), [.paragraph("\\[1\\]")], "rimando alle fonti da solo su una riga")
check(extractInlineMath("\\(a senza chiusura\n\n\\(b\\) e \\(c\\)").formulas.map(\.latex), ["b", "c"], "chiusura mancante prima di una riga vuota")
for broken in ["\\frac", "{{{", "}", "x^", "\\", "\\sqrt[", String(repeating: "{", count: 5000), String(repeating: "^", count: 5000)] {
    check(latexToUnicode(broken).count >= 0, true, "mai in errore")
}

// MARK: Nomi nel verdetto: lettere nude dei verdetti vecchi, risposta rapida (accodate)

let vn = ["A": "Gemini", "B": "Qwen", "C": "Claude"]
check(VerdictNames.apply("- A e B: concordano\n**A, B e C**: no\n2. B e C: forse", names: vn),
      "- Gemini e Qwen: concordano\n**Gemini, Qwen e Claude**: no\n2. Qwen e Claude: forse", "verdetto vecchio, lettere nude a inizio riga")
check(VerdictNames.apply("Vitamine A e B: utili\nA: sì\nA e D: boh\nA e Bari: no", names: vn),
      "Vitamine A e B: utili\nA: sì\nA e D: boh\nA e Bari: no", "lettere nude: niente falsi positivi")
check(VerdictNames.apply("[A] ha ragione.\nA e B: ok", names: vn), "Gemini ha ragione.\nA e B: ok", "formato attuale: lettere nude intatte")
check(VerdictNames.apply("Come diceva [C], la (B) è giusta; Risposta A no.", names: vn, bracketsOnly: true),
      "Come diceva Claude, la (B) è giusta; Risposta A no.", "risposta rapida: solo le parentesi quadre")

// MARK: MachineLine: segni in coda al commento (accodate)

check(rewritten("a\nCAMBIAMENTI: minori, usato A*"), "a\n\n*<minori>* — usato A*", "asterisco del commento intatto")
check(rewritten("a\nFIDUCIA: alta — vedi MAX_", .trust), "a\n\n*<alta>* — vedi MAX_", "trattino basso del commento intatto")
check(rewritten("a\nFIDUCIA: media — i dati su p* sono *parziali*", .trust), "a\n\n*<media>* — i dati su p* sono *parziali*", "corsivo dopo un asterisco dispari")
check(rewritten("a\n**CAMBIAMENTI: minori, sì**"), "a\n\n*<minori>* — sì", "grassetto aperto prima della chiave")
check(rewritten("a\n*FIDUCIA: alta, **fonti solide***", .trust), "a\n\n*<alta>* — **fonti solide**", "corsivo esterno, grassetto interno")
check(rewritten("a\n**_FIDUCIA: alta, sì_**", .trust), "a\n\n*<alta>* — sì", "due segni annidati")
check(rewritten("a\nCAMBIAMENTI: **minori, sì**"), "a\n\n*<minori>* — sì", "grassetto aperto dopo i due punti")
check(rewritten("a\n**FIDUCIA:** alta — *nota*", .trust), "a\n\n*<alta>* — *nota*", "chiave in grassetto chiusa")


// MARK: DebateReducer: flussi SSE registrati dal motore col provider finto (accodate)
// Fixture in tests/swift/fixtures/ (mock-provider su 4993): dibattito a 3 round con una voce esclusa (vuoto), una che cade
// a metà dello streaming (cut, `delta` con reset), un round saltato (flaky, `skipped`), giudice scelto che fallisce e
// riserva esterna (`judge_used`); poi una risposta rapida (turno 1), un consiglio rilanciato (turno 2) e un annullamento.

func fixture(_ name: String) -> Any {
    let url = URL(fileURLWithPath: "tests/swift/fixtures/\(name).json")
    guard let data = try? Data(contentsOf: url), let v = try? JSONSerialization.jsonObject(with: data) else {
        print("fixture mancante: \(url.path)"); exit(1)
    }
    return v
}
func events(_ name: String) -> [[String: Any]] { fixture(name) as? [[String: Any]] ?? [] }

/// Come lo store: i `delta` passano dall'accumulatore (testo intero), `message` ed `error` chiudono il testo in corso.
@discardableResult
func replay(_ list: [[String: Any]], into d: inout DebateState, _ r: DebateReducer, _ acc: inout DeltaAccumulator,
            until stop: (([String: Any]) -> Bool)? = nil) -> [DebateReducer.Outcome] {
    var outs: [DebateReducer.Outcome] = []
    for e in list {
        if let stop, stop(e) { break }
        var ev = e
        let type = e["type"] as? String
        if type == "delta" { ev = acc.merge(e, debateId: d.id).event }
        if type == "message" || type == "error" { acc.drop(e, debateId: d.id) }
        outs.append(r.apply(ev, to: &d, customTitle: nil, now: Date(timeIntervalSince1970: 0)))
    }
    return outs
}
func running(_ id: Int = 7) -> DebateState {
    DebateState(id: id, question: "Conviene usare il treno o l'aereo per Roma–Milano?", rounds: 3, judgeLabel: "Voce tj",
                status: "running", statusText: "", startedAt: nil)
}
func card(_ d: DebateState, _ phase: String, _ id: String) -> CardState? {
    d.phases.first { $0.id == phase }?.cards.first { $0.id == id }
}

let red = DebateReducer()
let evMain = events("debate-events")
let startEv = evMain.first { $0["type"] as? String == "start" } ?? [:]
let letterOf: [String: String] = Dictionary(uniqueKeysWithValues: (startEv["participants"] as? [[String: Any]] ?? []).map {
    ($0["id"] as? String ?? "", $0["letter"] as? String ?? "") })
let doneEv = evMain.last { $0["type"] as? String == "done" } ?? [:]
let verdictMsg = evMain.first { $0["type"] as? String == "message" && $0["phase"] as? String == "verdict" } ?? [:]

// Dibattito completo.
var acc = DeltaAccumulator()
var deb = running()
let outs = replay(evMain, into: &deb, red, &acc)
check(evMain.count > 50 && evMain.contains { $0["type"] as? String == "delta" }, true, "fixture con i delta dello streaming")
check(outs.allSatisfy(\.applied), true, "dibattito: ogni evento applicato")
check(outs.filter(\.finished).count, 1, "dibattito: un solo done")
check(deb.status, "done", "dibattito: stato finale")
check(deb.statusText, "Concluso", "dibattito: testo dello stato")
check(deb.judging, false, "dibattito: giudice non più al lavoro")
check(outs.last?.verdictReady, deb.displayTitle, "dibattito: avviso verdetto pronto col titolo")
check(deb.phases.map(\.id), ["initial", "critique", "revise", "final"], "dibattito: fasi in ordine")
check(deb.verdict, verdictMsg["text"] as? String, "dibattito: verdetto definitivo")
check(deb.verdictDraft, nil, "dibattito: bozza del verdetto tolta")
check(deb.verdictJudge, JudgeUsed(["id": "ext", "label": "Voce ext", "participated": false]), "dibattito: giudice di riserva (judge_used)")
check(deb.verdictBy, "Voce ext", "dibattito: nome del giudice di riserva")
check(deb.verdictJudgeParticipated, false, "dibattito: riserva esterna")
check(deb.judgeParticipated, false, "dibattito: giudice scelto non partecipante")
check(deb.participants.count, 5, "dibattito: partecipanti da start")
check(card(deb, "initial", "oka")?.title, "Voce oka · Risposta \(letterOf["oka"] ?? "?")", "dibattito: titolo della card con la lettera")
check(card(deb, "initial", "vuoto")?.error != nil && card(deb, "initial", "vuoto")?.skipped == false, true, "risposta iniziale mancata: errore, non salto")
check(card(deb, "initial", "cut")?.error != nil && card(deb, "initial", "cut")?.partial == nil, true, "caduta a metà streaming: errore e niente parziale")
check(card(deb, "critique", "flaky")?.skipped, true, "round saltato (skipped)")
check(card(deb, "critique", "flaky")?.errorCode != nil, true, "round saltato: codice dell'errore")
check(Set(deb.phases.first { $0.id == "critique" }?.cards.map(\.id) ?? []), ["oka", "pac", "flaky"], "critica: solo le voci in gioco")
check(card(deb, "revise", "oka")?.machineValue, "minori", "revisione: riga CAMBIAMENTI letta")
check(card(deb, "final", "oka")?.machineValue, "media", "posizione finale: riga FIDUCIA letta")
check(card(deb, "final", "oka")?.text?.contains("FIDUCIA:"), false, "posizione finale: riga macchina riscritta")
check(deb.phases.flatMap(\.cards).allSatisfy { $0.partial == nil && $0.partialModel == nil }, true, "fine: nessun testo a metà")
check(card(deb, "initial", "pac")?.text, (evMain.first { $0["type"] as? String == "message" && $0["modelId"] as? String == "pac" && $0["phase"] as? String == "initial" }?["text"] as? String), "messaggio: testo definitivo")
check(acc.texts.isEmpty, true, "accumulatore vuoto dopo i messaggi")

// Eventi ripetuti dopo la fine (ricollegamento): ignorati, stato invariato.
var again = deb
check(replay(evMain, into: &again, red, &acc).contains(where: \.applied), false, "eventi ripetuti dopo il done: ignorati")
check(again, deb, "eventi ripetuti: stato invariato")

// A metà: lo streaming di pac nella fase iniziale e la bozza del verdetto.
var mid = running()
var acc2 = DeltaAccumulator()
let firstPacDelta = evMain.firstIndex { $0["type"] as? String == "delta" && $0["modelId"] as? String == "pac" } ?? 0
replay(Array(evMain[...firstPacDelta]), into: &mid, red, &acc2)
check(card(mid, "initial", "pac")?.streaming, true, "streaming: card che sta scrivendo")
check(card(mid, "initial", "pac")?.text, nil, "streaming: testo definitivo non ancora arrivato")
check(mid.isRunning, true, "streaming: dibattito in corso")
let pacDeltas = evMain.filter { $0["type"] as? String == "delta" && $0["modelId"] as? String == "pac" && $0["phase"] as? String == "initial" }
replay(Array(pacDeltas.dropFirst().prefix(2)), into: &mid, red, &acc2)
check(card(mid, "initial", "pac")?.partial, pacDeltas.prefix(3).map { $0["text"] as? String ?? "" }.joined(), "streaming: pezzi accumulati")
var verdictMid = running()
var acc3 = DeltaAccumulator()
replay(evMain, into: &verdictMid, red, &acc3, until: { $0["type"] as? String == "message" && $0["phase"] as? String == "verdict" })
check(verdictMid.judging, true, "verdetto in arrivo: giudice al lavoro")
check(verdictMid.verdict, nil, "verdetto in arrivo: niente verdetto definitivo")
check(verdictMid.verdictDraft?.isEmpty, false, "verdetto in arrivo: bozza")
// Il reset ("" = tentativo fallito) toglie il parziale.
let cutReset = evMain.first { $0["type"] as? String == "delta" && $0["reset"] as? Bool == true }
check(cutReset != nil, true, "fixture con un delta di reset")
var resetState = running()
var acc4 = DeltaAccumulator()
let resetAt = evMain.firstIndex { $0["type"] as? String == "delta" && $0["reset"] as? Bool == true } ?? 0
replay(Array(evMain[...resetAt]), into: &resetState, red, &acc4)
let resetId = cutReset?["modelId"] as? String ?? ""
check(card(resetState, cutReset?["phase"] as? String ?? "", resetId)?.partial,
      (cutReset?["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }, "reset: il testo accumulato viene sostituito")

// Fine a metà scrittura (annullato o fallito): via parziali e bozza del verdetto.
var cut1 = mid
_ = red.apply(["type": "done", "status": "failed", "error": "rotto", "error_code": "network"], to: &cut1)
check(card(cut1, "initial", "pac")?.partial, nil, "fallito a metà: parziale tolto")
check(cut1.statusText, "rotto", "fallito: testo del motore")
var cut2 = verdictMid
_ = red.apply(["type": "done", "status": "cancelled"], to: &cut2)
check(cut2.verdictDraft, nil, "annullato durante il verdetto: bozza tolta")
check(cut2.judging, false, "annullato durante il verdetto: giudice fermo")

// Ripiego "ha saltato" per gli eventi senza il campo skipped (motori vecchi).
let legacy = evMain.map { e -> [String: Any] in var x = e; x["skipped"] = nil; return x }
var old = running()
var acc5 = DeltaAccumulator()
replay(legacy, into: &old, red, &acc5)
check(card(old, "critique", "flaky")?.skipped, true, "senza skipped: riconosciuto dal testo")
check(SkippedRound.isSkipped(["skipped": true], error: "altro testo"), true, "skipped vince sul testo")
check(SkippedRound.isSkipped(["skipped": false], error: "ha saltato questo round (x)"), false, "skipped false vince sul testo")
check(SkippedRound.isSkipped([:], error: "ha saltato questo round (x)"), true, "ripiego sul prefisso")
check(SkippedRound.isSkipped([:], error: "timeout"), false, "errore normale")
check(SkippedRound.reason("ha saltato questo round (troppo lento)"), "troppo lento", "motivo del round saltato")

// Turno 1: risposta rapida.
let evQuick = events("followup-quick-events")
var withQuick = deb
var acc6 = DeltaAccumulator()
let qOuts = replay(evQuick, into: &withQuick, red, &acc6)
check(withQuick.turns.map(\.turn), [1], "rapida: turno aggiunto da \"turn\"")
check(withQuick.turns.first?.mode, "quick", "rapida: modo")
check(withQuick.turns.first?.status, "done", "rapida: turno concluso")
check(withQuick.status, "done", "rapida: dibattito originale invariato")
// Il turno rapido non ha partecipanti: il nome viene dal catalogo delle voci (qui assente → id).
check(withQuick.turns.first?.answer?.title, "Risposta rapida · pac", "rapida: chi ha risposto (id senza catalogo)")
var withQuickNamed = deb
var acc6b = DeltaAccumulator()
replay(evQuick, into: &withQuickNamed, DebateReducer(voiceLabel: { "Catalogo \($0)" }), &acc6b)
check(withQuickNamed.turns.first?.answer?.title, "Risposta rapida · Catalogo pac", "rapida: nome dal catalogo delle voci")
let quickMsg = evQuick.first { $0["type"] as? String == "message" }?["text"] as? String ?? ""
check(withQuick.turns.first?.answer?.text, VerdictNames.apply(quickMsg, names: withQuick.turns.first?.letterNames ?? [:], bracketsOnly: true), "rapida: testo con i nomi")
check(withQuick.turns.first?.answer?.partial, nil, "rapida: niente parziale")
check(qOuts.last?.verdictReady, deb.displayTitle, "rapida: avviso col titolo della discussione")
check(withQuick.turns.first?.letterNames.count, 5, "rapida: lettere del dibattito originale")

// Turno 2: consiglio rilanciato.
let evCouncil = events("followup-council-events")
var withCouncil = withQuick
var acc7 = DeltaAccumulator()
replay(evCouncil, into: &withCouncil, red, &acc7)
let t2 = withCouncil.turns.last
check(withCouncil.turns.map(\.turn), [1, 2], "consiglio: secondo turno")
check(t2?.mode, "council", "consiglio: modo")
check(t2?.status, "done", "consiglio: concluso")
check(Set(t2?.participants.keys.map { $0 } ?? []), ["oka", "pac"], "consiglio: partecipanti del turno (non quelli vecchi)")
check(t2?.phases.map(\.id), ["initial", "critique"], "consiglio: fasi del turno")
check(t2?.verdict != nil, true, "consiglio: verdetto del turno")
check(t2?.verdictJudge?.id, "pac", "consiglio: giudice del turno")
check(t2?.verdictJudgeParticipated, true, "consiglio: giudice partecipante")
check(withCouncil.verdict, deb.verdict, "consiglio: verdetto originale invariato")
// Evento "turn" perso: il turno si ricostruisce dagli eventi successivi.
var lost = deb
var acc8 = DeltaAccumulator()
replay(evCouncil.filter { $0["type"] as? String != "turn" }, into: &lost, red, &acc8)
check(lost.turns.map(\.turn), [2], "turn perso: turno ricostruito")
check(lost.turns.first?.mode, "council", "turn perso: modo dedotto dalle fasi")
check(lost.turns.first?.status, "done", "turn perso: concluso")

// Annullamento.
var canc = running()
var acc9 = DeltaAccumulator()
let cOuts = replay(events("cancelled-events"), into: &canc, red, &acc9)
check(canc.status, "cancelled", "annullato: stato")
check(canc.statusText, "Dibattito annullato", "annullato: testo del motore senza traduzione")
check(cOuts.last?.verdictReady, nil, "annullato: nessun avviso di verdetto")
check(cOuts.last?.finished, true, "annullato: cronologia da ricaricare")
check(canc.phases.flatMap(\.cards).allSatisfy { $0.partial == nil }, true, "annullato: parziali tolti")
let translated = DebateReducer(L: { "[\($0)]" }, errorText: { code, raw in "\(code ?? "-"): \(raw)" })
var canc2 = running()
var acc10 = DeltaAccumulator()
replay(events("cancelled-events"), into: &canc2, translated, &acc10)
check(canc2.statusText, "cancelled: Dibattito annullato", "annullato: testo dal codice d'errore")
check(canc2.phases.first?.title, "[Risposte iniziali]", "testi tradotti dal parametro L")

// Titolo del giudice nel done; uno dato dall'utente non viene sostituito.
var titled = evMain
titled[titled.count - 1]["title"] = "Titolo del giudice"
for custom in [nil, "Mio titolo"] as [String?] {
    var s = running()
    var a = DeltaAccumulator()
    for e in titled {
        var ev = e
        if e["type"] as? String == "delta" { ev = a.merge(e, debateId: s.id).event }
        let o = red.apply(ev, to: &s, customTitle: custom)
        if e["type"] as? String == "done" { check(o.verdictReady, custom ?? "Titolo del giudice", "avviso col titolo mostrato") }
    }
    check(s.title, custom ?? "Titolo del giudice", custom == nil ? "titolo dal done" : "titolo dato dall'utente")
}

// Cronologia (GET /api/debates/:id): stesso stato delle card.
let hist = fixture("debate-history") as? [String: Any] ?? [:]
let msgs0 = (hist["messages"] as? [[String: Any]] ?? []).filter { ($0["turn"] as? Int ?? 0) == 0 }
var fromHist = DebateState(id: 7, question: "", rounds: 3, judgeLabel: nil, status: "done", statusText: "", startedAt: nil)
red.fill(&fromHist, msgs0)
check(fromHist.phases.map(\.id), ["initial", "critique", "revise", "final"], "cronologia: fasi")
check(card(fromHist, "critique", "flaky")?.skipped, true, "cronologia: round saltato dal campo skipped")
check(card(fromHist, "initial", "vuoto")?.skipped, false, "cronologia: esclusione non è un salto")
check(fromHist.verdictJudge?.id, "ext", "cronologia: judge_used del verdetto")
check(card(fromHist, "final", "oka")?.machineValue, "media", "cronologia: riga FIDUCIA")
check(fromHist.participants.count, 5, "cronologia: partecipanti da _meta")
var fromOld = DebateState(id: 7, question: "", rounds: 3, judgeLabel: nil, status: "done", statusText: "", startedAt: nil)
red.fill(&fromOld, msgs0.map { var m = $0; m["skipped"] = nil; return m })
check(card(fromOld, "critique", "flaky")?.skipped, true, "cronologia vecchia: salto dal testo")
let histTurns = Dictionary(grouping: hist["messages"] as? [[String: Any]] ?? []) { $0["turn"] as? Int ?? 0 }
check(DebateReducer.hasResult(histTurns[1] ?? []), true, "cronologia: turno con risultato")
check(DebateReducer.hasResult([["model_id": "_user", "content": "x"]]), false, "cronologia: solo la domanda")

// Accumulatore dei pezzi.
var accU = DeltaAccumulator()
_ = accU.merge(["type": "delta", "phase": "initial", "modelId": "a", "text": "Ciao"], debateId: 1)
check(accU.merge(["type": "delta", "phase": "initial", "modelId": "a", "text": " mondo"], debateId: 1).event["text"] as? String, "Ciao mondo", "delta: pezzi accodati")
check(accU.merge(["type": "delta", "phase": "initial", "modelId": "a", "text": "Da capo", "reset": true], debateId: 1).event["text"] as? String, "Da capo", "delta: reset")
check(accU.merge(["type": "delta", "phase": "initial", "modelId": "a", "text": "x", "turn": 1], debateId: 1).event["text"] as? String, "x", "delta: turni separati")
check(accU.drop(["phase": "initial", "modelId": "a"], debateId: 1), "1|0|initial|a", "delta: chiave")
check(accU.texts.keys.sorted(), ["1|1|initial|a"], "delta: testo chiuso tolto")

// MARK: Consigli salvati: nome già usato

let presetA = CouncilPreset(name: "Fatti verificati", selected: ["a"], roles: [:], judge: "claude", webSearch: false, rounds: 2)
let presetB = CouncilPreset(name: "Rapido", selected: ["b"], roles: [:], judge: "claude", webSearch: false, rounds: 0)
check(CouncilPreset.named("  fatti   VERIFICATI ", in: [presetA, presetB])?.id, presetA.id, "consiglio: nome già usato (maiuscole e spazi)")
check(CouncilPreset.named("Fatti verificati", in: [presetA, presetB], except: presetA.id)?.id, nil, "consiglio: il proprio nome non è un conflitto")
check(CouncilPreset.named("Rapido", in: [presetA, presetB], except: presetA.id)?.id, presetB.id, "consiglio: nome di un altro consiglio")
check(CouncilPreset.named("   ", in: [presetA, presetB])?.id, nil, "consiglio: nome vuoto, nessun conflitto")

// MARK: String Catalog: ogni lingua ha tutte le chiavi e gli stessi segnaposto della sorgente (accodate)

/// Segnaposto di un formato printf/NSString, normalizzati a "posizione:tipo" e ordinati (%% escluso).
func formatSpecifiers(_ s: String) -> [String] {
    let re = try! NSRegularExpression(pattern: "%(?:(\\d+)\\$)?[-+ #0]*\\d*(?:\\.\\d+)?(hh|h|ll|l|q|z|t|j)?([@dDiuUxXoOfFeEgGcCsSpaA%])")
    var next = 0
    var out: [String] = []
    for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
        let conv = String(s[Range(m.range(at: 3), in: s)!])
        if conv == "%" { continue }
        let len = Range(m.range(at: 2), in: s).map { String(s[$0]) } ?? ""
        let pos: Int
        if let r = Range(m.range(at: 1), in: s), let n = Int(s[r]) { pos = n } else { next += 1; pos = next }
        out.append("\(pos):\(len)\(conv)")
    }
    return out.sorted()
}

/// Tutti i testi di una localizzazione: il valore semplice o quelli delle varianti (plurale, dispositivo).
func catalogValues(_ loc: Any?) -> [String] {
    guard let d = loc as? [String: Any] else { return [] }
    var out: [String] = []
    if let v = (d["stringUnit"] as? [String: Any])?["value"] as? String {
        // Sostituzioni (chiavi con più numeri): "%2$#@total@" si espande in ogni forma, con %arg → %2$<formatSpecifier>.
        var texts = [v]
        for (name, sub) in (d["substitutions"] as? [String: Any] ?? [:]) {
            guard let s = sub as? [String: Any], let arg = s["argNum"] as? Int, let spec = s["formatSpecifier"] as? String else {
                texts = [""]; break // sostituzione malformata: conta come traduzione mancante
            }
            let forms = ((s["variations"] as? [String: Any])?["plural"] as? [String: Any] ?? [:]).values.flatMap(catalogValues)
            if forms.isEmpty { texts = [""]; break }
            texts = texts.flatMap { t in
                forms.map { t.replacingOccurrences(of: "%\(arg)$#@\(name)@", with: $0.replacingOccurrences(of: "%arg", with: "%\(arg)$\(spec)")) }
            }
        }
        out += texts
    }
    for group in (d["variations"] as? [String: Any] ?? [:]).values {
        for variant in (group as? [String: Any] ?? [:]).values { out += catalogValues(variant) }
    }
    return out
}

check(formatSpecifiers("%1$@ e %2$d di %d, 100%%"), ["1:@", "1:d", "2:d"], "segnaposto normalizzati")
do {
    let url = URL(fileURLWithPath: "macos/l10n/Localizable.xcstrings")
    let root = (try? JSONSerialization.jsonObject(with: Data(contentsOf: url))) as? [String: Any] ?? [:]
    let source = root["sourceLanguage"] as? String
    check(source, "it", "catalogo: lingua sorgente italiana")
    let strings = root["strings"] as? [String: [String: Any]] ?? [:]
    check(strings.count > 500, true, "catalogo letto (\(strings.count) chiavi)")
    let langs = Set(strings.values.flatMap { (($0["localizations"] as? [String: Any]) ?? [:]).keys }).subtracting(["it"])
    check(langs.isSuperset(of: ["en", "es", "fr", "de", "pt-BR", "zh-Hans", "ja"]), true, "catalogo: lingue \(langs.sorted())")
    for lang in langs.sorted() {
        var missing: [String] = []
        var mismatched: [String] = []
        for (key, entry) in strings.sorted(by: { $0.key < $1.key }) {
            let values = catalogValues((entry["localizations"] as? [String: Any])?[lang])
            if values.isEmpty || values.contains(where: \.isEmpty) { missing.append(key); continue }
            let want = formatSpecifiers(key)
            // Le varianti di plurale possono omettere il numero ("un modello"): basta che non ne inventino.
            let plural = values.count > 1
            for v in values where plural ? !Set(formatSpecifiers(v)).isSubset(of: Set(want)) : formatSpecifiers(v) != want {
                mismatched.append(key); break
            }
        }
        check(missing.count, 0, "\(lang): chiavi senza traduzione \(missing.prefix(5))")
        check(mismatched.count, 0, "\(lang): segnaposto diversi dalla sorgente \(mismatched.prefix(5))")
    }
}

// Frasi di Comandi Rapidi (macos/l10n/AppShortcuts.xcstrings): le stesse frasi del codice, tutte le lingue del
// catalogo dell'interfaccia, ognuna con almeno una frase e sempre col nome dell'app.
do {
    let jsonAt = { (path: String) -> [String: Any] in
        ((try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path)))) as? [String: Any]) ?? [:]
    }
    let shortcuts = jsonAt("macos/l10n/AppShortcuts.xcstrings")
    check(shortcuts["sourceLanguage"] as? String, "it", "frasi di Comandi Rapidi: lingua sorgente italiana")
    let strings = shortcuts["strings"] as? [String: [String: Any]] ?? [:]
    let source = (try? String(contentsOfFile: "macos/AskCouncilIntent.swift", encoding: .utf8)) ?? ""
    let re = try! NSRegularExpression(pattern: #""([^"\n]*\\\(\.applicationName\)[^"\n]*)""#)
    let code = Set(re.matches(in: source, range: NSRange(source.startIndex..., in: source)).map {
        String(source[Range($0.range(at: 1), in: source)!]).replacingOccurrences(of: "\\(.applicationName)", with: "${applicationName}")
    })
    check(code.count >= 2, true, "frasi di Comandi Rapidi lette dal codice (\(code.count))")
    check(Set(strings.keys), code, "frasi di Comandi Rapidi: catalogo uguale al codice")
    let catalog = jsonAt("macos/l10n/Localizable.xcstrings")["strings"] as? [String: [String: Any]] ?? [:]
    let langs = Set(catalog.values.flatMap { (($0["localizations"] as? [String: Any]) ?? [:]).keys }).union(["it"])
    for lang in langs.sorted() {
        let bad = strings.filter { _, entry in
            let set = ((entry["localizations"] as? [String: Any])?[lang] as? [String: Any])?["stringSet"] as? [String: Any]
            let values = set?["values"] as? [String] ?? []
            return values.isEmpty || values.contains { !$0.contains("${applicationName}") }
        }.keys.sorted()
        check(bad.count, 0, "\(lang): frasi di Comandi Rapidi mancanti o senza il nome dell'app \(bad.prefix(3))")
    }
}

// Testi del motore con codici (note di fase, "Fonti", avviso di troncatura, passi della ricerca).
var nt = running()
translated.applyEvent("phase", ["phase": "critique", "note": "Round saltati: x", "note_code": "rounds_skipped_single"], to: &nt)
check(nt.phases.first?.note, "[Round saltati: ha risposto un solo modello, non c'è nessuno con cui discutere.]", "nota di fase: tradotta dal codice")
var nt2 = running()
translated.applyEvent("phase", ["phase": "final", "note": "Round 3 saltato: testo nuovo del motore"], to: &nt2)
check(nt2.phases.first?.note, "Round 3 saltato: testo nuovo del motore", "nota di fase: senza codice resta il testo del motore")
var nt3 = running()
red.fill(&nt3, [["model_id": "_note", "phase": "final", "content": "Round 3 saltato: x", "error_code": "round3_skipped"]])
check(nt3.phases.first?.note, "Round 3 saltato: nessun partecipante ha cambiato posizione.", "nota salvata: codice in error_code (L identità)")
check(translated.localized("Testo\n\n## Fonti\n- [a](https://a.it)\n\n[…risposta troncata dal limite di lunghezza]"),
      "Testo\n\n## [Fonti]\n- [a](https://a.it)\n\n[[…risposta troncata dal limite di lunghezza]]", "fonti e troncatura: righe intere tradotte")
check(translated.localized("## Fonti del dossier"), "## [Fonti del dossier]", "fonti del dossier tradotte")
check(translated.localized("vedi ## Fonti qui, e ## Fontine"), "vedi ## Fonti qui, e ## Fontine", "fonti: solo righe intere")
let steps = "**Passi della ricerca**\n\n- …altri 3 passi prima\n- Pagina aperta: [a.it/x](https://a.it/x) — non riuscita\n- Ricerca: «gatti » neri» — 2 fonti: [a.it](https://a.it), [b.it](https://b.it)\n- Ricerca: «cani» — 1 fonte: [c.it](https://c.it)\n- Ricerca: «x» — non riuscita\n\n---\n\nBozza"
check(translated.localizedResearchProgress(steps).hasPrefix("**[Passi della ricerca]**\n\n"), true, "ricerca: titolo tradotto")
check(translated.localizedResearchProgress(steps).contains("[- Pagina aperta: ][a.it/x](https://a.it/x) — [non riuscita]"), true, "ricerca: pagina non riuscita")
check(translated.localizedResearchProgress(steps).contains("[- Ricerca: ]«cani» — [1 fonte]: [c.it](https://c.it)"), true, "ricerca: una fonte")
check(translated.localizedResearchProgress(steps).contains("«gatti » neri» — [2 fonti]: [a.it](https://a.it)"), true, "ricerca: più fonti")
check(translated.localizedResearchProgress(steps).contains("[- …altri 3 passi prima]"), true, "ricerca: passi precedenti")
check(translated.localizedResearchProgress(steps).hasSuffix("\n\n---\n\nBozza"), true, "ricerca: la bozza non si tocca")
check(red.localizedResearchProgress(steps), steps, "ricerca: con L identità il testo resta quello del motore")

// MARK: OpenRouterConnect (OAuth PKCE)

final class Box<T>: @unchecked Sendable { var value: T; init(_ v: T) { value = v } }

@MainActor func waitUntil(_ seconds: Double = 3, _ cond: @MainActor () async -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { if await cond() { return true }; try? await Task.sleep(nanoseconds: 20_000_000) }
    return await cond()
}

/// GET su un URL; restituisce lo stato HTTP, o nil se la connessione fallisce.
func httpStatus(_ s: String) async -> Int? {
    guard let u = URL(string: s) else { return nil }
    let session = URLSession(configuration: .ephemeral)
    defer { session.finishTasksAndInvalidate() }
    guard let (_, r) = try? await session.data(from: u) else { return nil }
    return (r as? HTTPURLResponse)?.statusCode
}

check(OpenRouterConnect.codeChallenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
      "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM", "PKCE: vettore RFC 7636")
let rnd = OpenRouterConnect.randomURLSafe(bytes: 32)
check(rnd.count, 43, "random: 32 byte in base64url senza padding")
check(rnd.contains(where: { "+/=".contains($0) }), false, "random: alfabeto URL-safe")
check(OpenRouterConnect.randomURLSafe(bytes: 32) != rnd, true, "random: valori diversi")

check(OpenRouterConnect.parseCallback(requestLine: "GET /callback/abc?code=XYZ HTTP/1.1\r\n", expectedNonce: "abc"), .code("XYZ"), "callback: valido")
check(OpenRouterConnect.parseCallback(requestLine: "GET /callback/abc?code=XYZ&x=1 HTTP/1.1", expectedNonce: "abc"), .code("XYZ"), "callback: altri parametri")
check(OpenRouterConnect.parseCallback(requestLine: "GET /callback/zzz?code=XYZ HTTP/1.1", expectedNonce: "abc"), .notFound, "callback: nonce sbagliato")
check(OpenRouterConnect.parseCallback(requestLine: "GET /altro?code=XYZ HTTP/1.1", expectedNonce: "abc"), .notFound, "callback: altro percorso")
check(OpenRouterConnect.parseCallback(requestLine: "POST /callback/abc?code=XYZ HTTP/1.1", expectedNonce: "abc"), .notFound, "callback: solo GET")
check(OpenRouterConnect.parseCallback(requestLine: "GET /callback/abc?error=access_denied HTTP/1.1", expectedNonce: "abc"), .denied, "callback: error")
check(OpenRouterConnect.parseCallback(requestLine: "GET /callback/abc?error=x&code=XYZ HTTP/1.1", expectedNonce: "abc"), .denied, "callback: error prevale")
check(OpenRouterConnect.parseCallback(requestLine: "GET /callback/abc HTTP/1.1", expectedNonce: "abc"), .denied, "callback: senza code")
check(OpenRouterConnect.parseCallback(requestLine: "GET /callback/abc?code= HTTP/1.1", expectedNonce: "abc"), .denied, "callback: code vuoto")
check(OpenRouterConnect.parseCallback(requestLine: "", expectedNonce: "abc"), .notFound, "callback: riga vuota")
check(OpenRouterConnect.parseCallback(requestLine: "garbage", expectedNonce: "abc"), .notFound, "callback: riga senza senso")

let authURL = OpenRouterConnect.authorizationURL(base: URL(string: "https://openrouter.ai/auth")!, port: 5555, nonce: "n0nce", verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
check(authURL?.absoluteString,
      "https://openrouter.ai/auth?callback_url=http%3A%2F%2Flocalhost%3A5555%2Fcallback%2Fn0nce&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM&code_challenge_method=S256", "URL di autorizzazione")

/// Porta e percorso del callback ricavati dall'URL di autorizzazione.
func callbackBase(_ auth: URL) -> (port: String, path: String)? {
    guard let cb = URLComponents(url: auth, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "callback_url" })?.value,
          let u = URL(string: cb), let p = u.port else { return nil }
    return (String(p), u.path)
}

@MainActor func flowTests() async {
    for host in ["localhost", "127.0.0.1", "[::1]"] {
        let got = Box<(String, String)?>(nil)
        let conn = OpenRouterConnect(exchange: { code, verifier in
            got.value = (code, verifier)
            return "sk-or-test"
        })
        let key = Box<String?>(nil)
        let ready = Box<(port: String, path: String, challenge: String)?>(nil)
        conn.start(open: { url in
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let ch = items.first(where: { $0.name == "code_challenge" })?.value ?? ""
            if let b = callbackBase(url) { ready.value = (b.port, b.path, ch) }
        }, onKey: { key.value = $0 })
        check(conn.state, .waiting, "flusso \(host): in attesa")
        _ = await waitUntil { ready.value != nil }
        guard let r = ready.value else { check(false, true, "flusso \(host): open chiamato"); conn.cancel(); continue }
        let s1 = await httpStatus("http://\(host):\(r.port)/callback/sbagliato?code=X")
        let s2 = await httpStatus("http://\(host):\(r.port)/altro?code=X")
        check([s1, s2], [404, 404], "flusso \(host): nonce o percorso sbagliato = 404")
        check(conn.state, .waiting, "flusso \(host): dopo il 404 resta in attesa")
        let ok = await httpStatus("http://\(host):\(r.port)\(r.path)?code=CODICE")
        check(ok, 200, "flusso \(host): callback valido = 200")
        _ = await waitUntil { key.value != nil && conn.state == .idle }
        check(key.value, "sk-or-test", "flusso \(host): la chiave arriva a onKey")
        check(got.value?.0, "CODICE", "flusso \(host): scambio col codice")
        check(got.value.map { OpenRouterConnect.codeChallenge(for: $0.1) }, r.challenge, "flusso \(host): verifier coerente con la challenge")
        check(conn.state, .idle, "flusso \(host): torna idle")
        check(await httpStatus("http://localhost:\(r.port)\(r.path)?code=ANCORA"), nil, "flusso \(host): listener chiuso dopo il successo")
    }

    // rifiuto: ?error=
    do {
        let conn = OpenRouterConnect(exchange: { _, _ in "mai" })
        let ready = Box<(port: String, path: String)?>(nil)
        let key = Box<String?>(nil)
        conn.start(open: { if let b = callbackBase($0) { ready.value = b } }, onKey: { key.value = $0 })
        _ = await waitUntil { ready.value != nil }
        if let r = ready.value { _ = await httpStatus("http://localhost:\(r.port)\(r.path)?error=access_denied") }
        _ = await waitUntil { conn.state != .waiting }
        check(conn.state, .failed(.denied), "rifiuto: failed(denied)")
        check(key.value, nil, "rifiuto: nessuna chiave")
    }

    // scambio fallito
    do {
        let conn = OpenRouterConnect(exchange: { _, _ in throw OpenRouterExchangeError.status(403) })
        let ready = Box<(port: String, path: String)?>(nil)
        conn.start(open: { if let b = callbackBase($0) { ready.value = b } }, onKey: { _ in })
        _ = await waitUntil { ready.value != nil }
        if let r = ready.value { _ = await httpStatus("http://localhost:\(r.port)\(r.path)?code=C") }
        _ = await waitUntil { conn.state != .waiting }
        check(conn.state, .failed(.exchange(403)), "scambio: failed(exchange(403))")
    }
    do {
        let conn = OpenRouterConnect(exchange: { _, _ in throw URLError(.notConnectedToInternet) })
        let ready = Box<(port: String, path: String)?>(nil)
        conn.start(open: { if let b = callbackBase($0) { ready.value = b } }, onKey: { _ in })
        _ = await waitUntil { ready.value != nil }
        if let r = ready.value { _ = await httpStatus("http://localhost:\(r.port)\(r.path)?code=C") }
        _ = await waitUntil { conn.state != .waiting }
        check(conn.state, .failed(.network), "scambio: errore di rete = failed(network)")
    }

    // cancel chiude il listener
    do {
        let conn = OpenRouterConnect(exchange: { _, _ in "mai" })
        let ready = Box<(port: String, path: String)?>(nil)
        conn.start(open: { if let b = callbackBase($0) { ready.value = b } }, onKey: { _ in })
        _ = await waitUntil { ready.value != nil }
        conn.cancel()
        check(conn.state, .idle, "cancel: torna idle")
        if let r = ready.value {
            _ = await waitUntil { await httpStatus("http://localhost:\(r.port)/callback/x") == nil }
            check(await httpStatus("http://localhost:\(r.port)/callback/x"), nil, "cancel: listener chiuso")
        } else { check(false, true, "cancel: open chiamato") }
    }

    // timeout
    do {
        let conn = OpenRouterConnect(exchange: { _, _ in "mai" }, timeout: 0.3)
        let ready = Box<(port: String, path: String)?>(nil)
        conn.start(open: { if let b = callbackBase($0) { ready.value = b } }, onKey: { _ in })
        _ = await waitUntil { conn.state != .waiting }
        check(conn.state, .failed(.timeout), "timeout: failed(timeout)")
        if let r = ready.value { check(await httpStatus("http://localhost:\(r.port)/callback/x"), nil, "timeout: listener chiuso") }
    }
}
await flowTests()

// MARK: VerdictText (verdetto e sintesi del dibattito)

do {
    let m = VerdictText.debateMarker
    let p = VerdictText.parts("Verdetto.\n\n\(m)\n\nSintesi.\n")
    check(p.verdict, "Verdetto.", "verdetto: testo prima del separatore, senza spazi")
    check(p.debate, "Sintesi.", "verdetto: sintesi dopo il separatore")
    let old = VerdictText.parts("Solo verdetto")
    check(old.verdict, "Solo verdetto", "verdetto vecchio senza separatore: intero")
    check(old.debate, nil, "verdetto vecchio: nessuna sintesi")
    check(VerdictText.parts("V \(m)   \n").debate, nil, "sintesi vuota: nil")
    check(VerdictText.plain("V\n\(m)\nS", heading: "Il dibattito in breve"), "V\n---\n\n**Il dibattito in breve**\nS",
          "testo da copiare: il separatore diventa un titolo")
    check(VerdictText.plain("V", heading: "x"), "V", "testo da copiare senza separatore: invariato")
}

if failures.isEmpty {
    print("swift: \(total) prove, tutte passate")
} else {
    print("swift: \(failures.count) di \(total) prove fallite")
    for f in failures { print(f) }
    exit(1)
}
