// Krites — app nativa macOS.
// Avvia il motore Node incluso nel bundle e ne mostra l'interfaccia in una finestra nativa.

import AppKit
import Combine
import Security
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

// MARK: - Percorsi

enum Paths {
    static let dataDir: URL = {
        // COUNCIL_DATA (solo sviluppo e prove): cartella dati alternativa, mai quella reale.
        if let custom = ProcessInfo.processInfo.environment["COUNCIL_DATA"], !custom.isEmpty {
            let dir = URL(fileURLWithPath: custom, isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            return dir
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = base.appendingPathComponent("Krites", isDirectory: true)
        // Se il passaggio dai vecchi nomi non è riuscito a spostarla, si resta sulla cartella vecchia.
        if !FileManager.default.fileExists(atPath: dir.path),
           let legacy = LegacyMigration.oldFolders.map({ base.appendingPathComponent($0, isDirectory: true) })
               .first(where: { FileManager.default.fileExists(atPath: $0.path) }) { dir = legacy }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir
    }()
    static let envFile = dataDir.appendingPathComponent(".env")
    static let logFile = dataDir.appendingPathComponent("server.log")
    static let serverDir = Bundle.main.resourceURL!.appendingPathComponent("server", isDirectory: true)

    /// Chiavi, cronologia e log leggibili solo dall'utente: cartelle 0700, file 0600.
    /// Il motore crea i file nuovi già così; qui si sistemano quelli delle versioni precedenti.
    /// Solo i file noti: con `COUNCIL_DATA` la cartella potrebbe contenere altro.
    static func secure() {
        let fm = FileManager.default
        let set = { (url: URL, mode: Int) in try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path) }
        set(dataDir, 0o700)
        for name in [".env", "selection.json", "health.json", "server.log"] { set(dataDir.appendingPathComponent(name), 0o600) }
        let db = dataDir.appendingPathComponent("data", isDirectory: true)
        set(db, 0o700)
        for name in (try? fm.contentsOfDirectory(atPath: db.path)) ?? [] where name.hasPrefix("council.db") {
            set(db.appendingPathComponent(name), 0o600)
        }
    }
}

// MARK: - Passaggio dal vecchio nome

/// Una sola volta, prima di tutto: l'app si chiamava "AI Council" (bundle id `local.peppe.aicouncil`),
/// poi "Conclave" (stesso bundle id di oggi, `io.github.peppolone.conclave`, rimasto per non perdere
/// preferenze e chiavi). Porta le preferenze dal vecchio dominio e sposta la cartella dati.
enum LegacyMigration {
    private static let doneKey = "migratedFromAICouncil"
    /// Cartelle dati dei nomi precedenti, dalla più recente.
    static let oldFolders = ["Conclave", "AI Council"]

    static func run() {
        let d = UserDefaults.standard
        if !d.bool(forKey: doneKey) {
            // Solo le chiavi assenti nel dominio nuovo (non `object(forKey:)`, che guarda anche i globali).
            let current = Bundle.main.bundleIdentifier.flatMap { d.persistentDomain(forName: $0) } ?? [:]
            for (k, v) in d.persistentDomain(forName: "local.peppe.aicouncil") ?? [:] where current[k] == nil {
                d.set(v, forKey: k)
            }
            d.set(true, forKey: doneKey)
        }
        // La cartella si sposta finché serve (se non riesce, `Paths` intanto usa quella vecchia).
        guard (ProcessInfo.processInfo.environment["COUNCIL_DATA"] ?? "").isEmpty else { return }
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let new = base.appendingPathComponent("Krites", isDirectory: true)
        guard !fm.fileExists(atPath: new.path),
              let old = oldFolders.map({ base.appendingPathComponent($0, isDirectory: true) })
                  .first(where: { fm.fileExists(atPath: $0.path) }) else { return }
        // Mai sotto i piedi della vecchia app ancora aperta: il suo motore scrive in quella cartella.
        // "Conclave.app" ha lo stesso bundle id di questa: conta ogni altra istanza.
        let me = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: "local.peppe.aicouncil")
            + NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .filter { $0.processIdentifier != me }
        guard others.isEmpty else { return }
        try? fm.moveItem(at: old, to: new)
    }
}

// MARK: - Finestra

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSToolbarDelegate, NSSharingServicePickerToolbarItemDelegate, NSMenuItemValidation, NSToolbarItemValidation, NSMenuDelegate {
    var window: NSWindow!
    /// Icona nella barra dei menu (facoltativa, Impostazioni ▸ Generale).
    var statusItem: NSStatusItem?
    private var split: NSSplitViewController!
    var sidebarItem: NSSplitViewItem!
    private var observers: Set<AnyCancellable> = []
    private var helpWindow: NSWindow?
    /// Contenuto nativo SwiftUI (composer e dibattito).
    private var content: NSView!
    private var loading: NSView!
    private let engineStatus = EngineStatusModel()
    private let server = ServerController()
    /// Creata alla prima richiesta, non durante l'avvio: legge le chiavi (Portachiavi) e i modelli.
    private lazy var settings: SettingsWindowController = {
        let s = SettingsWindowController(port: { [weak self] in self?.port ?? 0 })
        s.model.onSaved = { [weak self] in self?.settingsSaved() }
        s.models.onSaved = { [weak self] in self?.settingsSaved() }
        return s
    }()
    lazy var sidebar = SidebarModel(port: { [weak self] in self?.port ?? 0 })
    lazy var store = CouncilStore(port: { [weak self] in self?.port ?? 0 })
    private var port = 0
    /// Impostazioni salvate durante un dibattito: il motore si riavvia quando finisce.
    private var restartPending = false
    /// Verdetti arrivati mentre l'app era in secondo piano (badge del Dock).
    private var unreadVerdicts = 0
    /// nil = autorizzazione alle notifiche non ancora chiesta in questa sessione.
    private var notificationsAllowed: Bool?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Una sola finestra principale: niente voci "Mostra la barra dei pannelli" nel menu Vista.
        NSWindow.allowsAutomaticWindowTabbing = false
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Esci dal Dock, logout, riavvio e spegnimento arrivano come Apple Event "quit": il gestore di AppKit
        // chiamerebbe terminate con il foglio del primo avvio attaccato, e AppKit rifiuterebbe l'uscita senza
        // chiedere al delegate (provato il 28 nov 2026). Passano da `quit(_:)`, che chiude prima il foglio.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(handleQuitEvent(_:withReplyEvent:)),
                                                     forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
        Paths.secure()
        // Prima del motore e delle Impostazioni: le chiavi rimaste nel .env passano al Portachiavi.
        KeyStore.migrateEnvFile()
        _ = AppLanguage.launched
        // Il motore parte prima della finestra (~1 s per essere pronto): intanto si costruisce l'interfaccia.
        // I callback arrivano sempre con DispatchQueue.main.async, quindi dopo questo metodo: finestra già pronta.
        server.onReady = { [weak self] port in
            guard let self else { return }
            self.port = port
            self.engineReady()
        }
        server.onCrash = { [weak self] message in self?.showCrash(message) }
        server.start()
        // Tema salvato (Sistema / Chiaro / Scuro) prima di creare la finestra.
        AppAppearance.apply()
        buildMenu()
        buildWindow()
        // Domanda rapida (scorciatoia globale), Comandi Rapidi e Spotlight: SystemIntegration.swift.
        setUpSystemIntegration()
        SpotlightIndex.shared.configure(port: { [weak self] in self?.port ?? 0 })
        // Primo avvio senza chiavi: foglio di primo avvio (Onboarding.swift), mai più dopo "Salta". Con Claude già pronto
        // ma senza chiavi gratuite il consiglio non parte (serve più di una voce): si apre al passo delle chiavi.
        // Dopo applicationDidFinishLaunching: creare le Impostazioni e leggere le chiavi costa fino a 1–2 s su
        // un Mac lento (il motore intanto le legge in background, quindi qui di solito arrivano dalla cache).
        DispatchQueue.main.async { [weak self] in
            guard let self, !Onboarding.isDone else { return }
            // La lettura delle chiavi è asincrona: si decide solo quando è finita.
            self.settings.whenKeysLoaded { [weak self] hasKey in
                guard !hasKey else { return }
                Task { @MainActor [weak self] in
                    let claude = await ClaudeDetector.detect()
                    guard let self, !Onboarding.isDone, self.window.isVisible else { return }
                    self.onboardingSheet.present(over: self.window, claude: claude, startAt: claude == .ready ? .keys : .claude)
                }
            }
        }

        UpdateCheck.isBusy = { [weak self] in self?.store.hasRunning ?? false }
        UpdateCheck.reportFailedInstall(over: window)
        UpdateCheck.Installer.removeLeftovers()
        Task { await UpdateCheck.run(manual: false, over: window) }
        updateStatusItem()
        NotificationCenter.default.addObserver(forName: MenuBarPreference.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatusItem() }
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Con l'icona nella barra dei menu l'app resta attiva anche a finestra chiusa.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !MenuBarPreference.enabled }

    // ⌘Q con modifiche non salvate nelle Impostazioni: si chiede prima, come per la chiusura della finestra.
    // Con un foglio attaccato a una finestra AppKit rifiuta l'uscita (⌘Q e Dock) senza chiamare questo metodo:
    // per questo l'avanzamento dell'aggiornamento sta nella barra laterale (mai in un foglio) e `quit(_:)` chiude
    // prima ogni foglio aperto. Un aggiornamento ancora in preparazione non ferma l'uscita: si annulla in
    // `applicationWillTerminate` (launchIfStaged) e si ripropone al prossimo avvio.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Chiusura annullata: un aggiornamento pronto non deve riaprire l'app alla prossima; si rimanda.
        // Lo stesso per il riavvio chiesto dalla lingua.
        let r = settings.shouldTerminate { ok in
            if !ok { UpdateCheck.Installer.deferStaged(); AppLanguage.relaunchPending = false }
            NSApp.reply(toApplicationShouldTerminate: ok)
        }
        if r == .terminateCancel { UpdateCheck.Installer.deferStaged(); AppLanguage.relaunchPending = false }
        return r
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Anche con Impostazioni o Aiuto aperti il clic sul Dock riporta la finestra principale.
        if !window.isVisible { showMainWindow(nil) }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        server.stop()
        UpdateCheck.Installer.launchIfStaged()
        AppLanguage.launchIfPending()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        unreadVerdicts = 0
        NSApp.dockTile.badgeLabel = nil
    }

    private func buildWindow() {
        // Contenuto della finestra interamente nativo (SwiftUI).
        let root = ContentRoot(
            store: store,
            openSettings: { [weak self] in self?.openSettings(nil) },
            openModels: { [weak self] in self?.settings.show(tab: .models) },
            saveFile: { [weak self] name, text in self?.saveMarkdown(filename: name, text: text) })
        content = NSHostingView(rootView: root)
        content.isHidden = true
        store.onHistoryChanged = { [weak self] in
            self?.sidebar.reload()
            // Dopo l'evento in corso: lo stato "in corso" si aggiorna subito dopo questa chiamata.
            DispatchQueue.main.async { self?.restartIfPending() }
        }
        store.onCurrentChanged = { [weak self] id in self?.sidebar.selected = id }
        sidebar.onLoaded = { [weak self] list in
            self?.store.followRunning(list)
            // Fine di un dibattito, rinomina, eliminazione: Spotlight si riallinea sulla cronologia del motore.
            SpotlightIndex.shared.refresh()
        }
        store.onVerdictReady = { [weak self] q in
            self?.verdictReady(title: L("Verdetto pronto"), body: q.count > 80 ? String(q.prefix(80)) + "…" : q)
        }

        // Avvio ed errore del motore: vista SwiftUI con i token di marchio (testo e azioni nella vista).
        engineStatus.onRetry = { [weak self] in self?.restartServer(nil) }
        engineStatus.onShowLog = { [weak self] in self?.openLog(nil) }
        loading = NSHostingView(rootView: EngineStatusView(model: engineStatus))

        // Area del contenuto: i controlli restano nella safe area sotto la toolbar, il vetro resta alla navigazione.
        let container = NSView()
        for v in [content!, loading!] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        let safe = container.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            // Il contenuto arriva fin sotto la toolbar (come Note e Mail): SwiftUI lo dispone nella safe area
            // e il testo che scorre passa sotto i pulsanti su vetro.
            content.topAnchor.constraint(equalTo: container.topAnchor),
            content.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            loading.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            loading.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            loading.topAnchor.constraint(equalTo: safe.topAnchor),
            loading.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        let contentVC = NSViewController()
        contentVC.view = container

        // Barra laterale nativa: su macOS 26 diventa automaticamente un pannello Liquid Glass.
        sidebar.onOpen = { [weak self] id in
            guard let self else { return }
            Task { await self.store.open(id) }
        }
        sidebar.onDeleted = { [weak self] id in
            self?.store.deleted(id)
            SpotlightIndex.shared.remove(id)
            // Era il dibattito che teneva in sospeso il riavvio per le nuove impostazioni.
            self?.restartIfPending()
        }
        sidebar.onExport = { [weak self] id in self?.exportDiscussion(id) }
        sidebar.onRenamed = { [weak self] id, title in self?.store.renamed(id, title: title) }
        sidebar.onNew = { [weak self] in self?.newDebate(nil) }
        sidebar.onSettings = { [weak self] in self?.openSettings(nil) }
        sidebarItem = NSSplitViewItem(sidebarWithViewController: NSHostingController(rootView: SidebarView(model: sidebar).background(Brand.sidebarTint.ignoresSafeArea())))
        sidebarItem.minimumThickness = 220
        sidebarItem.maximumThickness = 380
        sidebarItem.canCollapse = true
        let contentItem = NSSplitViewItem(viewController: contentVC)
        contentItem.minimumThickness = 480

        split = NSSplitViewController()
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        split.splitView.autosaveName = "MainSplit"

        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = L("Nuova discussione")
        // La domanda è già il titolo della pagina: nella toolbar non si ripete (resta per il menu Finestra).
        window.titleVisibility = .hidden
        // Su macOS 26 la barra del titolo sopra il contenuto dipinge il fondo di sistema (bianco):
        // trasparente, sotto la toolbar si vede lo sfondo di marchio senza stacchi.
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 760, height: 520)
        // Sfondo coerente con il marchio (si vede durante l'avvio e dietro la toolbar);
        // la barra laterale resta il vetro di sistema.
        window.backgroundColor = NSColor(Brand.canvas)
        // Toolbar, dimensioni e posizione salvata prima del contenuto: ogni cambio successivo (safe area
        // della toolbar, nuova dimensione) rifarebbe il layout delle viste SwiftUI già montate.
        // Toolbar unificata: i pulsanti fluttuano su Liquid Glass sopra il contenuto.
        // Identificatore nuovo quando cambia la disposizione predefinita: quella salvata non vale più.
        let toolbar = NSToolbar(identifier: "MainToolbar5")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        // Impostazioni non è di default (HIG): si può aggiungere da Vista ▸ Personalizza la barra strumenti.
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        // Icona dell'aggiornamento: solo con la barra laterale chiusa (lì starebbe l'avanzamento).
        // `$phase` emette prima del cambio: si usa il valore ricevuto, non quello letto dalla proprietà.
        observeUpdatePhase()
        sidebarItem.publisher(for: \.isCollapsed).sink { [weak self] _ in self?.refreshUpdateItem(phase: UpdateProgress.shared.phase) }.store(in: &observers)
        window.setContentSize(NSSize(width: 1200, height: 800))
        window.center()
        window.setFrameAutosaveName("MainWindow")
        // Sfondo di marchio sotto tutta la finestra: si vede anche dietro e intorno alla barra
        // laterale (vetro di sistema), senza stacchi tra barra e contenuto.
        let windowRoot = NSViewController()
        // Già della misura della finestra: assegnato come contentViewController non la ridimensiona.
        windowRoot.view = NSView(frame: window.contentRect(forFrameRect: window.frame))
        let backdrop = NSHostingView(rootView: BrandBackground())
        windowRoot.addChild(split)
        for v in [backdrop, split.view] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            windowRoot.view.addSubview(v)
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: windowRoot.view.leadingAnchor),
                v.trailingAnchor.constraint(equalTo: windowRoot.view.trailingAnchor),
                v.topAnchor.constraint(equalTo: windowRoot.view.topAnchor),
                v.bottomAnchor.constraint(equalTo: windowRoot.view.bottomAnchor),
            ])
        }
        window.contentViewController = windowRoot
        window.makeKeyAndOrderFront(nil)

        // Titolo = domanda, sottotitolo = meta; si aggiornano con la discussione mostrata.
        observeCurrentTitle()
    }

    /// Titolo e sottotitolo seguono la discussione mostrata. `onChange` arriva prima del cambio (willSet): si rilegge
    /// e ci si riscrive al giro dopo del main actor, come faceva `.receive(on: RunLoop.main)`.
    private func observeCurrentTitle() {
        withObservationTracking { updateTitle(store.current) } onChange: { [weak self] in
            Task { @MainActor in self?.observeCurrentTitle() }
        }
    }

    private func observeUpdatePhase() {
        withObservationTracking { refreshUpdateItem(phase: UpdateProgress.shared.phase) } onChange: { [weak self] in
            Task { @MainActor in self?.observeUpdatePhase() }
        }
    }

    private static let titleDate: DateFormatter = {
        let f = DateFormatter()
        f.locale = AppLanguage.locale
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()

    private func updateTitle(_ d: DebateState?) {
        guard let d else {
            window.title = L("Nuova discussione")
            window.subtitle = ""
            updateToolbarItems(hasDebate: false)
            return
        }
        window.title = d.displayTitle
        var parts: [String] = []
        if d.isRunning {
            let phase = d.phases.last?.title
            window.subtitle = phase.map { String(format: L("In corso — %@"), $0) } ?? L("In corso")
        } else if d.busy {
            window.subtitle = String(format: L("In corso — %@"), L("domanda di seguito"))
        } else {
            if let r = d.rounds { parts.append(String.localizedStringWithFormat(L("%d round"), r)) }
            if !d.participants.isEmpty { parts.append(String(format: L("%d modelli"), d.participants.count)) }
            if let s = d.startedAt { parts.append(Self.titleDate.string(from: s)) }
            if d.status != "done" { parts.append(CouncilStore.statusText(d.status)) }
            window.subtitle = parts.joined(separator: " · ")
        }
        updateToolbarItems(hasDebate: true)
    }

    /// Le azioni del dibattito compaiono nella toolbar solo con una discussione aperta.
    private func updateToolbarItems(hasDebate: Bool) {
        for item in window.toolbar?.items ?? [] where item.itemIdentifier == Self.copyItem || item.itemIdentifier == Self.exportItem || item.itemIdentifier == Self.shareItem {
            item.isHidden = !hasDebate
        }
        for item in window.toolbar?.items ?? [] where item.itemIdentifier == Self.shareItem { item.isEnabled = hasDebate && store.current?.verdict != nil }
    }

    private func showCrash(_ message: String) {
        content.isHidden = true
        store.engineStopped()
        loading.isHidden = false
        // L'errore sta nella pagina, con le azioni per uscirne (Riprova, registro): niente foglio sopra.
        engineStatus.state = .failed(message)
        NSAccessibility.post(element: window as Any, notification: .announcementRequested,
                             userInfo: [.announcement: L("Krites non riesce a funzionare"),
                                        .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    @objc func newDebate(_ sender: Any?) {
        if !window.isVisible { showMainWindow(nil) }
        sidebar.selected = nil
        store.newDiscussion()
    }

    @objc func checkForUpdates(_ sender: Any?) {
        Task { await UpdateCheck.run(manual: true, over: window) }
    }

    @objc func zoomTextIn(_ sender: Any?) { TextZoom.step(1) }
    @objc func zoomTextOut(_ sender: Any?) { TextZoom.step(-1) }
    @objc func zoomTextReset(_ sender: Any?) { TextZoom.reset() }

    @objc func toggleSidebar(_ sender: Any?) {
        split.toggleSidebar(sender)
    }

    /// Porta in vista la barra laterale se è nascosta (serve a ricerca ed eliminazione).
    private func revealSidebar() {
        if sidebarItem.isCollapsed { sidebarItem.animator().isCollapsed = false }
    }

    @objc func findDiscussions(_ sender: Any?) {
        revealSidebar()
        window.makeKeyAndOrderFront(nil)
        if window.toolbar?.isVisible == false { window.toggleToolbarShown(nil) }
        sidebar.focusSearch()
    }

    /// Campo del titolo nella barra laterale per la discussione aperta (o quella selezionata).
    @objc func renameDiscussion(_ sender: Any?) {
        guard let id = store.current?.id ?? sidebar.selected else { NSSound.beep(); return }
        revealSidebar()
        sidebar.beginRename(id)
    }

    @objc func deleteDiscussion(_ sender: Any?) {
        revealSidebar()
        sidebar.requestDelete()
    }

    /// ⌘↩: avvia il dibattito dal composer o invia la domanda di seguito nella discussione aperta.
    @objc func startDebate(_ sender: Any?) {
        Task {
            if store.current == nil { await store.start() } else { await store.sendFollowup() }
        }
    }

    @objc func stopDebate(_ sender: Any?) {
        Task { await store.cancel() }
    }

    @objc func copyVerdict(_ sender: Any?) {
        guard let d = store.current, let v = d.verdict else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(CouncilStore.plainVerdict(d.named(v)), forType: .string)
    }

    /// Testo del verdetto da condividere (lo stesso di "Copia verdetto").
    private var shareItems: [Any] {
        guard let d = store.current, let v = d.verdict else { return [] }
        return [CouncilStore.plainVerdict(d.named(v))]
    }

    /// File ▸ Condividi il verdetto…: stesso selettore della toolbar, ancorato al pulsante se c'è.
    @objc func shareVerdict(_ sender: Any?) {
        let items = shareItems
        guard !items.isEmpty, window.attachedSheet == nil else { NSSound.beep(); return }
        let picker = NSSharingServicePicker(items: items)
        let anchor = window.toolbar?.items.first { $0.itemIdentifier == Self.shareItem && !$0.isHidden }?.view
        if let anchor {
            picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        } else if let v = window.contentView {
            picker.show(relativeTo: NSRect(x: v.bounds.midX, y: v.bounds.maxY - 1, width: 1, height: 1), of: v, preferredEdge: .minY)
        }
    }

    func items(for pickerToolbarItem: NSSharingServicePickerToolbarItem) -> [Any] { shareItems }

    /// Esporta una discussione della cronologia: se non è quella mostrata la apre prima.
    private func exportDiscussion(_ id: Int) {
        if store.current?.id == id { exportDebate(nil); return }
        Task {
            await store.open(id)
            // Apertura non riuscita o superata da un altro clic: mai esportare un'altra discussione.
            guard store.current?.id == id else { NSSound.beep(); return }
            exportDebate(nil)
        }
    }

    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch item.itemIdentifier {
        case Self.copyItem, Self.exportItem: return store.current?.verdict != nil
        default: return true
        }
    }

    // MARK: Toolbar

    private static let newItem = NSToolbarItem.Identifier("newDebate")
    private static let settingsItem = NSToolbarItem.Identifier("settings")
    private static let copyItem = NSToolbarItem.Identifier("copyVerdict")
    private static let exportItem = NSToolbarItem.Identifier("export")
    private static let updateItem = NSToolbarItem.Identifier("update")
    private static let shareItem = NSToolbarItem.Identifier("shareVerdict")

    // "Nuova discussione" e "Cerca" stanno in cima alla barra laterale (scelta dell'utente). Copia ed
    // Esporta stanno sulla scheda del verdetto (2 dic 2026: una sola sede); restano disponibili da
    // Vista ▸ Personalizza la barra strumenti. A destra, nascosta, l'icona dell'aggiornamento.
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.shareItem, Self.updateItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, .space,
         Self.shareItem, Self.copyItem, Self.exportItem, Self.newItem, Self.settingsItem, Self.updateItem]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == Self.shareItem {
            // Condivisione nativa: il pulsante apre da solo il selettore dei servizi (AirDrop, Messaggi, Mail…).
            let share = NSSharingServicePickerToolbarItem(itemIdentifier: id)
            share.label = L("Condividi il verdetto")
            share.toolTip = L("Condividi il verdetto")
            share.delegate = self
            share.isHidden = store.current == nil
            share.isEnabled = store.current?.verdict != nil
            return share
        }
        let item = NSToolbarItem(itemIdentifier: id)
        // Pulsanti-icona con tooltip; label e paletteLabel per VoiceOver, menu di overflow e Personalizza.
        func symbol(_ name: String, _ description: String) {
            item.image = NSImage(systemSymbolName: name, accessibilityDescription: description)
            item.isBordered = true
        }
        switch id {
        case Self.newItem:
            item.label = L("Nuova discussione")
            item.toolTip = L("Nuova discussione (⌘N)")
            symbol("square.and.pencil", L("Nuova discussione"))
            item.action = #selector(newDebate(_:))
        case Self.copyItem:
            item.label = L("Copia verdetto")
            item.toolTip = L("Copia il verdetto (⇧⌘C)")
            symbol("doc.on.doc", L("Copia verdetto"))
            item.action = #selector(copyVerdict(_:))
            item.isHidden = store.current == nil
        case Self.exportItem:
            item.label = L("Esporta")
            item.paletteLabel = L("Esporta come Markdown")
            item.toolTip = L("Esporta come Markdown (⇧⌘E)")
            symbol("square.and.arrow.up", L("Esporta come Markdown"))
            item.action = #selector(exportDebate(_:))
            item.isHidden = store.current == nil
        case Self.updateItem:
            item.label = L("Aggiornamento")
            item.toolTip = L("Mostra lo stato dell'aggiornamento")
            symbol("arrow.down.circle", L("Aggiornamento"))
            item.action = #selector(showUpdate(_:))
            item.isHidden = true
        case Self.settingsItem:
            item.label = L("Impostazioni")
            item.toolTip = L("Impostazioni (⌘,)")
            symbol("gearshape", L("Impostazioni"))
            item.action = #selector(openSettings(_:))
        default:
            return nil
        }
        item.target = self
        return item
    }

    /// L'icona compare solo con un aggiornamento in corso o pronto e la barra laterale chiusa.
    private func refreshUpdateItem(phase: UpdateProgress.Phase) {
        let show = phase != .idle && sidebarItem.isCollapsed
        for item in window.toolbar?.items ?? [] where item.itemIdentifier == Self.updateItem { item.isHidden = !show }
    }

    @objc func showUpdate(_ sender: Any?) {
        if sidebarItem.isCollapsed { split.toggleSidebar(nil) }
    }

    @objc func exportDebate(_ sender: Any?) {
        // Solo se c'è un verdetto da esportare.
        guard store.current?.verdict != nil, let e = store.exportMarkdown() else { NSSound.beep(); return }
        saveMarkdown(filename: e.filename, text: e.text)
    }

    @objc func printDebate(_ sender: Any?) {
        guard window.attachedSheet == nil, store.current?.verdict != nil, let d = store.current, let e = store.exportMarkdown() else { NSSound.beep(); return }
        DebatePrint.print(markdown: e.text, title: d.displayTitle, in: window)
    }

    @objc func exportPDF(_ sender: Any?) {
        guard window.attachedSheet == nil, store.current?.verdict != nil, let d = store.current, let e = store.exportMarkdown() else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = String(e.filename.dropLast(3)) + ".pdf"
        panel.allowedContentTypes = [.pdf]
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let self else { return }
            if !DebatePrint.exportPDF(markdown: e.text, title: d.displayTitle, to: url) {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L("Impossibile salvare il file")
                alert.beginSheetModal(for: self.window)
            }
        }
    }

    @objc func reload(_ sender: Any?) {
        Task { await store.reloadModels() }
        sidebar.reload()
        if let id = store.current?.id { Task { await store.open(id) } }
    }

    @objc func openSettings(_ sender: Any?) {
        settings.show()
    }

    /// Foglio del primo avvio, creato alla prima richiesta (legge le chiavi come le Impostazioni).
    private var onboarding: Onboarding?
    private var onboardingSheet: Onboarding {
        if let onboarding { return onboarding }
        let o = Onboarding(keys: SettingsModel())
        o.keys.onSaved = { [weak self] in self?.settingsSaved() }
        o.openKeySettings = { [weak self] in self?.settings.show(tab: .keys) }
        o.fillExample = { [weak self] text in
            guard let self else { return }
            if self.store.current != nil { self.newDebate(nil) }
            if self.store.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.store.question = text }
        }
        onboarding = o
        return o
    }

    @objc func showOnboarding(_ sender: Any?) {
        if !window.isVisible { showMainWindow(nil) }
        onboardingSheet.present(over: window)
    }

    /// Esci (⌘Q, menu della barra dei menu, Apple Event "quit" da Dock e logout): il foglio del primo avvio si chiude prima, altrimenti AppKit
    /// rifiuterebbe l'uscita; mai durante il salvataggio di una chiave (Portachiavi).
    @objc func handleQuitEvent(_ event: NSAppleEventDescriptor, withReplyEvent reply: NSAppleEventDescriptor) {
        quit(nil)
    }

    @objc func quit(_ sender: Any?) {
        if let o = onboarding, o.isShown {
            guard !o.keys.saving else { NSSound.beep(); return }
            o.close(done: false)
        }
        // Qualsiasi altro foglio aperto (avviso dell'aggiornamento, pannello di salvataggio, conferme) farebbe
        // rifiutare l'uscita ad AppKit: si annulla come con "Annulla"; le richieste di chiusura le rifà `terminate`.
        for w in NSApp.windows {
            while let s = w.attachedSheet { w.endSheet(s, returnCode: .cancel) }
        }
        NSApp.terminate(sender)
    }

    // MARK: Ponte: salvataggio e notifiche

    private func saveMarkdown(filename: String, text: String) {
        var name = filename
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty || name == ".md" { name = L("discussione") }
        if !name.lowercased().hasSuffix(".md") { name += ".md" }

        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try text.write(to: url, atomically: true, encoding: .utf8)
            } catch {
                guard let self else { return }
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = L("Impossibile salvare il file")
                alert.informativeText = error.localizedDescription
                alert.beginSheetModal(for: self.window)
            }
        }
    }

    private func verdictReady(title: String, body: String) {
        guard !NSApp.isActive else { return }
        unreadVerdicts += 1
        NSApp.dockTile.badgeLabel = String(unreadVerdicts)
        NSApp.requestUserAttention(.informationalRequest)
        postNotification(title: title, body: body)
    }

    /// Notifica di sistema "best effort": con la firma ad-hoc può non comparire; errori ignorati.
    private func postNotification(title: String, body: String) {
        // Senza bundle identifier UNUserNotificationCenter.current() solleva un'eccezione.
        guard Bundle.main.bundleIdentifier != nil else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let center = UNUserNotificationCenter.current()
            if self.notificationsAllowed == nil {
                let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
                self.notificationsAllowed = granted
            }
            guard self.notificationsAllowed == true else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    @objc func openDataFolder(_ sender: Any?) { NSWorkspace.shared.open(Paths.dataDir) }

    @objc func openLog(_ sender: Any?) { NSWorkspace.shared.open(Paths.logFile) }

    /// Aiuto essenziale in una finestra nativa (l'app non ha un Help Book).
    @objc func showHelp(_ sender: Any?) {
        if let w = helpWindow { w.makeKeyAndOrderFront(nil); return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 420),
                         styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.title = L("Aiuto di Krites")
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: HelpView())
        w.minSize = NSSize(width: 380, height: 300)
        w.backgroundColor = NSColor(Brand.canvas)
        w.center()
        helpWindow = w
        w.makeKeyAndOrderFront(nil)
    }

    /// Le nuove impostazioni valgono dal riavvio del motore, che però interrompe i dibattiti in corso.
    private func settingsSaved() {
        guard store.hasRunning else { restartServer(nil); return }
        let alert = NSAlert()
        alert.messageText = L("Una discussione è in corso")
        alert.informativeText = L("Le nuove impostazioni valgono dal riavvio del motore, che interrompe la discussione in corso.")
        alert.addButton(withTitle: L("Applica al termine"))
        alert.addButton(withTitle: L("Riavvia ora"))
        if alert.runModal() == .alertSecondButtonReturn { restartServer(nil) } else { restartPending = true }
    }

    private func restartIfPending() {
        UpdateCheck.Installer.installIfWaiting()
        guard restartPending, !store.hasRunning else { return }
        restartServer(nil)
    }

    @objc func restartServer(_ sender: Any?) {
        restartPending = false
        content.isHidden = true
        store.engineStopped()
        loading.isHidden = false
        engineStatus.state = .loading(L("Riavvio del motore…"))
        port = 0
        SystemIntegration.engineStopped()
        server.stop()
        server.start()
    }

    /// Motore pronto: si mostra il contenuto e si ricaricano modelli e cronologia.
    private func engineReady() {
        loading.isHidden = true
        content.isHidden = false
        store.engineStarted()
        sidebar.reload()
        settings.engineStarted()
        // La tastiera non deve finire nel campo di ricerca della barra laterale.
        window.makeFirstResponder(nil)
        if let id = store.current?.id { Task { await store.open(id) } }
        // Domande da Comandi Rapidi e aperture da Spotlight arrivate durante l'avvio.
        SystemIntegration.engineReady()
    }
}

// MARK: - Aiuto

struct HelpView: View {
    private let topics: [(String, String)] = [
        (L("Come funziona"), L("Più modelli rispondono alla stessa domanda, si criticano a vicenda per il numero di round scelto e rivedono la propria posizione. Alla fine il giudice scrive il verdetto.")),
        (L("Avviare una discussione"), L("Scrivi la domanda, scegli almeno due partecipanti, i round e il giudice, poi premi ↩ o Avvia.")),
        (L("Chiavi API"), L("Claude funziona se hai Claude Code con un abbonamento Claude. Per gli altri modelli aggiungi una chiave gratuita di Gemini, Groq o OpenRouter in Impostazioni (⌘,).")),
        (L("Cronologia"), L("Le discussioni restano nella barra laterale. Cerca con ⌘F, elimina con ⌫ o con il clic destro.")),
        (L("Se qualcosa non va"), L("Usa Krites ▸ Riavvia motore (⇧⌘R) oppure Aiuto ▸ Mostra registro del motore.")),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ForEach(topics, id: \.0) { t in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(t.0)
                            .font(Brand.Fonts.section)
                            .foregroundStyle(Brand.text)
                            .accessibilityAddTraits(.isHeader)
                        Text(t.1)
                            .font(Brand.Fonts.body)
                            .foregroundStyle(Brand.secondaryText)
                            .lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Brand.canvas)
    }
}

/// Stato della pagina di avvio: caricamento (con messaggio) o errore del motore (con azioni).
@MainActor
@Observable
final class EngineStatusModel {
    enum State: Equatable { case loading(String), failed(String) }
    var state: State = .loading(L("Avvio del consiglio…"))
    @ObservationIgnored var onRetry: (() -> Void)?
    @ObservationIgnored var onShowLog: (() -> Void)?
}

/// Pagina mostrata al posto del contenuto finché il motore non risponde: spinner nativo e testo
/// nella scala tipografica del marchio; se il motore non parte, spiega cosa è successo e offre le azioni.
struct EngineStatusView: View {
    var model: EngineStatusModel

    var body: some View {
        VStack(spacing: 14) {
            switch model.state {
            case .loading(let text):
                ProgressView().controlSize(.regular)
                Text(verbatim: text)
                    .font(Brand.Fonts.body)
                    .foregroundStyle(Brand.secondaryText)
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 28))
                    .foregroundStyle(Brand.warning)
                    .accessibilityHidden(true)
                Text("Krites non riesce a funzionare")
                    .font(Brand.Fonts.pageTitle)
                    .foregroundStyle(Brand.text)
                    .accessibilityAddTraits(.isHeader)
                // Spiegazione centrata; le righe del registro (dopo la riga vuota) come blocco di codice,
                // allineate a sinistra: centrate uno stack trace non si legge.
                let parts = message.components(separatedBy: "\n\n")
                Text(verbatim: parts[0])
                    .font(Brand.Fonts.body)
                    .foregroundStyle(Brand.secondaryText)
                    .lineSpacing(3)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .frame(maxWidth: 440)
                let log = parts.dropFirst().joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !log.isEmpty {
                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(verbatim: log)
                            .font(Brand.Fonts.small.monospaced())
                            .foregroundStyle(Brand.secondaryText)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                    .frame(maxWidth: 560, alignment: .leading)
                    .background(Brand.hover, in: RoundedRectangle(cornerRadius: Brand.Radius.control, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: Brand.Radius.control, style: .continuous).strokeBorder(Brand.hairline, lineWidth: 1).allowsHitTesting(false))
                }
                HStack(spacing: 10) {
                    Button("Mostra registro del motore…") { model.onShowLog?() }
                    Button("Riprova") { model.onRetry?() }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                }
                .controlSize(.large)
                .padding(.top, 6)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// Scrivere sullo stdin di un motore già uscito deve dare un errore, non chiudere l'app.
signal(SIGPIPE, SIG_IGN)
LegacyMigration.run()
Engine.purgeLegacyCache()
// macOS 26 aggiunge da solo icone alle voci di menu note (Informazioni, Servizi, Nascondi, Esci…) e rientra
// le altre voci della sezione; l'utente vuole i menu senza icone. Va registrato prima di creare i menu.
UserDefaults.standard.register(defaults: ["NSMenuEnableActionImages": false])

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
