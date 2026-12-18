// Menu dell'app: barra dei menu principale, icona nella barra dei menu di sistema e validazione delle voci.

import AppKit

extension AppDelegate {
    // MARK: Barra dei menu

    func updateStatusItem() {
        guard MenuBarPreference.enabled else {
            if let s = statusItem { NSStatusBar.system.removeStatusItem(s) }
            statusItem = nil
            return
        }
        guard statusItem == nil else { return }
        let s = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        s.button?.image = Self.menuBarImage
        s.button?.setAccessibilityLabel("Krites")
        s.button?.toolTip = "Krites"
        let menu = NSMenu()
        menu.delegate = self
        s.menu = menu
        statusItem = s
    }

    /// Logo del consiglio in versione monocroma (template): segue chiaro/scuro della barra.
    static let menuBarImage: NSImage = {
        let img = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { r in
            let u = r.width / 1024
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let lines = NSBezierPath()
            lines.lineWidth = 60 * u
            lines.lineCapStyle = .round
            lines.move(to: NSPoint(x: 512 * u, y: 390 * u)); lines.line(to: NSPoint(x: 350 * u, y: 610 * u))
            lines.move(to: NSPoint(x: 512 * u, y: 390 * u)); lines.line(to: NSPoint(x: 674 * u, y: 610 * u))
            lines.move(to: NSPoint(x: 380 * u, y: 660 * u)); lines.line(to: NSPoint(x: 644 * u, y: 660 * u))
            lines.stroke()
            for (x, y) in [(512.0, 300.0), (290, 690), (734, 690)] {
                let rad = 150 * u
                NSBezierPath(ovalIn: NSRect(x: x * u - rad, y: y * u - rad, width: rad * 2, height: rad * 2)).fill()
            }
            return true
        }
        img.isTemplate = true
        return img
    }()

    /// Il menu dell'icona si ricostruisce a ogni apertura: le discussioni recenti sono sempre aggiornate.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        menu.removeAllItems()
        menu.addItem(item(L("Nuova discussione"), #selector(newDebateFromMenuBar(_:)), ""))
        menu.addItem(item(L("Domanda rapida…"), #selector(showQuickEntry(_:)), ""))
        menu.addItem(item(L("Mostra Krites"), #selector(showMainWindow(_:)), ""))
        // Con una ricerca attiva la lista della barra laterale è filtrata: niente recenti parziali.
        let recent = sidebar.query.trimmingCharacters(in: .whitespaces).isEmpty ? sidebar.items.prefix(5) : []
        if !recent.isEmpty {
            menu.addItem(.separator())
            // Intestazione di sezione nativa: più chiara di una voce grigia disabilitata.
            menu.addItem(NSMenuItem.sectionHeader(title: L("Recenti")))
            for d in recent {
                let i = item(Self.short(d.displayTitle, 48), #selector(openRecent(_:)), "")
                i.tag = d.id
                i.toolTip = d.question
                menu.addItem(i)
            }
        }
        menu.addItem(.separator())
        menu.addItem(item(L("Impostazioni…"), #selector(openSettings(_:)), ""))
        menu.addItem(item(L("Esci da Krites"), #selector(quit(_:)), ""))
    }

    @objc func showMainWindow(_ sender: Any?) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func newDebateFromMenuBar(_ sender: Any?) {
        showMainWindow(nil)
        newDebate(nil)
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        showMainWindow(nil)
        sidebar.selected = sender.tag
        Task { await store.open(sender.tag) }
    }

    static func short(_ s: String, _ n: Int) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\n", with: " ")
        return t.count > n ? String(t.prefix(n)).trimmingCharacters(in: .whitespaces) + "…" : t
    }

    // MARK: Menu

    func buildMenu() {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: L("Informazioni su Krites"), action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(item(L("Controlla aggiornamenti…"), #selector(checkForUpdates(_:)), ""))
        app.addItem(.separator())
        app.addItem(item(L("Impostazioni…"), #selector(openSettings(_:)), ","))
        app.addItem(item(L("Apri cartella dati"), #selector(openDataFolder(_:)), ""))
        app.addItem(item(L("Riavvia motore"), #selector(restartServer(_:)), "r", [.command, .shift]))
        app.addItem(.separator())
        // Niente menu Servizi (scelta dell'utente).
        app.addItem(withTitle: L("Nascondi Krites"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: L("Nascondi altre"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
            .keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: L("Mostra tutte"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(item(L("Esci da Krites"), #selector(quit(_:)), "q"))

        // Nomi e posizioni delle voci come in Note e Mail (letti dai loro MainMenu.nib).
        let file = NSMenu(title: L("File"))
        file.addItem(item(L("Nuova discussione"), #selector(newDebate(_:)), "n"))
        file.addItem(item(L("Domanda rapida…"), #selector(showQuickEntry(_:)), ""))
        file.addItem(.separator())
        file.addItem(withTitle: L("Chiudi"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(.separator())
        file.addItem(item(L("Rinomina…"), #selector(renameDiscussion(_:)), ""))
        file.addItem(.separator())
        file.addItem(item(L("Esporta come Markdown…"), #selector(exportDebate(_:)), "e", [.command, .shift]))
        file.addItem(item(L("Esporta come PDF…"), #selector(exportPDF(_:)), ""))
        file.addItem(item(L("Condividi il verdetto…"), #selector(shareVerdict(_:)), ""))
        file.addItem(.separator())
        file.addItem(item(L("Stampa…"), #selector(printDebate(_:)), "p"))

        let edit = NSMenu(title: L("Modifica"))
        // "Annulla" è anche il pulsante Cancel: chiave distinta per l'inglese "Undo".
        edit.addItem(withTitle: NSLocalizedString("menu.undo", value: "Annulla", comment: ""), action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: L("Ripristina"), action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: L("Taglia"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("Copia"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("Incolla"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        // ⌫ senza modificatori: la voce si disattiva quando si scrive in un campo di testo,
        // così il tasto torna al campo (vedi validateMenuItem).
        edit.addItem(item(L("Elimina"), #selector(deleteDiscussion(_:)), "\u{8}", []))
        edit.addItem(withTitle: L("Seleziona tutto"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let find = NSMenu(title: L("Trova"))
        find.addItem(item(L("Cerca nelle discussioni"), #selector(findDiscussions(_:)), "f"))
        let findItem = NSMenuItem(title: L("Trova"), action: nil, keyEquivalent: "")
        findItem.submenu = find
        edit.addItem(findItem)

        let view = NSMenu(title: L("Vista"))
        // L'etichetta diventa "Mostra…" o "Nascondi…" in validateMenuItem.
        view.addItem(item(L("Nascondi barra laterale"), #selector(toggleSidebar(_:)), "s", [.command, .control]))
        // AppKit cambia da solo l'etichetta in "Mostra…" quando la barra è nascosta.
        view.addItem(withTitle: L("Nascondi barra strumenti"), action: #selector(NSWindow.toggleToolbarShown(_:)), keyEquivalent: "t")
            .keyEquivalentModifierMask = [.command, .option]
        view.addItem(withTitle: L("Personalizza la barra strumenti…"), action: #selector(NSWindow.runToolbarCustomizationPalette(_:)), keyEquivalent: "")
        view.addItem(.separator())
        // Testo di risposte e verdetto.
        view.addItem(item(L("Ingrandisci"), #selector(zoomTextIn(_:)), "+"))
        view.addItem(item(L("Riduci"), #selector(zoomTextOut(_:)), "-"))
        view.addItem(item(L("Dimensioni reali"), #selector(zoomTextReset(_:)), "0"))
        view.addItem(.separator())
        view.addItem(item(L("Ricarica"), #selector(reload(_:)), "r"))
        view.addItem(.separator())
        view.addItem(withTitle: L("Attiva modalità a tutto schermo"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]

        // Menu dell'app: comandi della discussione (disattivati quando non applicabili).
        let debate = NSMenu(title: L("Discussione"))
        debate.addItem(item(L("Avvia"), #selector(startDebate(_:)), "\r"))
        debate.addItem(item(L("Interrompi"), #selector(stopDebate(_:)), "."))
        debate.addItem(.separator())
        debate.addItem(item(L("Copia verdetto"), #selector(copyVerdict(_:)), "c", [.command, .shift]))

        let win = NSMenu(title: L("Finestra"))
        win.addItem(withTitle: L("Contrai"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: L("Ridimensiona"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        win.addItem(.separator())
        win.addItem(withTitle: L("Porta tutto in primo piano"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = win

        let help = NSMenu(title: L("Aiuto"))
        help.addItem(item(L("Aiuto di Krites"), #selector(showHelp(_:)), "?"))
        help.addItem(item(L("Guida al primo avvio…"), #selector(showOnboarding(_:)), ""))
        help.addItem(.separator())
        help.addItem(item(L("Mostra registro del motore"), #selector(openLog(_:)), ""))
        NSApp.helpMenu = help

        for (title, menu) in [("Krites", app), (L("File"), file), (L("Modifica"), edit), (L("Vista"), view),
                              (L("Discussione"), debate), (L("Finestra"), win), (L("Aiuto"), help)] {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = menu
            main.addItem(top)
        }
        NSApp.mainMenu = main
    }

    func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = self
        return i
    }

    /// true se il fuoco è nella barra laterale (⌫ elimina solo da lì, mai dal testo del dibattito).
    var focusInSidebar: Bool {
        guard let v = window.firstResponder as? NSView, !(v is NSText) else { return false }
        return v.isDescendant(of: sidebarItem.viewController.view)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        let d = store.current
        switch menuItem.action {
        case #selector(toggleSidebar(_:)):
            menuItem.title = sidebarItem.isCollapsed ? L("Mostra barra laterale") : L("Nascondi barra laterale")
            return true
        case #selector(deleteDiscussion(_:)):
            return NSApp.keyWindow === window && focusInSidebar && sidebar.selected != nil
        case #selector(renameDiscussion(_:)):
            return NSApp.keyWindow === window && store.engineReady && (store.current != nil || sidebar.selected != nil)
        case #selector(findDiscussions(_:)):
            return NSApp.keyWindow === window && store.engineReady
        case #selector(startDebate(_:)):
            return NSApp.keyWindow === window && (d == nil ? store.canStart : store.canSendFollowup)
        case #selector(stopDebate(_:)):
            return NSApp.keyWindow === window && d?.busy == true
        case #selector(copyVerdict(_:)), #selector(shareVerdict(_:)), #selector(exportDebate(_:)), #selector(exportPDF(_:)), #selector(printDebate(_:)):
            return d?.verdict != nil
        case #selector(zoomTextIn(_:)):
            return TextZoom.canGrow
        case #selector(zoomTextOut(_:)):
            return TextZoom.canShrink
        case #selector(zoomTextReset(_:)):
            return !TextZoom.isDefault
        default:
            return true
        }
    }
}
