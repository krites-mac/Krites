// Integrazione con macOS: domanda rapida da una scorciatoia globale (pannello stile Quick Entry),
// "Chiedi al consiglio" da Comandi Rapidi (AskCouncilIntent.swift) e apertura delle discussioni da Spotlight
// (SpotlightIndex.swift). Qui le preferenze della scorciatoia, la sua registrazione e i punti d'ingresso
// dell'AppDelegate. Lo store si usa solo con metodi e proprietà esistenti.

import AppKit
import Carbon.HIToolbox
import CoreSpotlight

// MARK: - Preferenze della scorciatoia

/// Scorciatoia globale della domanda rapida, in UserDefaults. Predefinita ⌥⇧Spazio, attiva.
enum QuickEntryHotKey {
    static let enabledKey = "QuickEntryHotKeyEnabled"
    static let keyCodeKey = "QuickEntryHotKeyCode"
    static let modifiersKey = "QuickEntryHotKeyModifiers"
    static let keyLabelKey = "QuickEntryHotKeyLabel"
    static let changed = Notification.Name("QuickEntryHotKeyChanged")

    struct Shortcut: Equatable {
        var keyCode: UInt32
        /// Solo ⌃ ⌥ ⇧ ⌘ (`NSEvent.ModifierFlags`).
        var modifiers: NSEvent.ModifierFlags
        /// Nome del tasto letto alla registrazione, per i tasti senza un nome fisso (lettere, cifre…).
        var keyLabel: String?

        // Non ⌃⌥Spazio: in macOS è "Seleziona la sorgente successiva nel menu Inserimento" (attiva di serie con due tastiere).
        static let `default` = Shortcut(keyCode: UInt32(kVK_Space), modifiers: [.option, .shift], keyLabel: nil)
        static let allowedModifiers: NSEvent.ModifierFlags = [.control, .option, .shift, .command]

        var carbonModifiers: UInt32 {
            var m: UInt32 = 0
            if modifiers.contains(.control) { m |= UInt32(controlKey) }
            if modifiers.contains(.option) { m |= UInt32(optionKey) }
            if modifiers.contains(.shift) { m |= UInt32(shiftKey) }
            if modifiers.contains(.command) { m |= UInt32(cmdKey) }
            return m
        }

        /// Come la scrivono i menu di macOS: ⌃⌥⇧⌘ e poi il tasto.
        var display: String {
            var s = ""
            if modifiers.contains(.control) { s += "⌃" }
            if modifiers.contains(.option) { s += "⌥" }
            if modifiers.contains(.shift) { s += "⇧" }
            if modifiers.contains(.command) { s += "⌘" }
            return s + Self.keyName(keyCode, fallback: keyLabel)
        }

        static func keyName(_ code: UInt32, fallback: String?) -> String {
            switch Int(code) {
            case kVK_Space: return L("Spazio")
            case kVK_Return: return "↩"
            case kVK_Tab: return "⇥"
            case kVK_Delete: return "⌫"
            case kVK_ForwardDelete: return "⌦"
            case kVK_Escape: return "⎋"
            case kVK_LeftArrow: return "←"
            case kVK_RightArrow: return "→"
            case kVK_UpArrow: return "↑"
            case kVK_DownArrow: return "↓"
            case kVK_Home: return "↖"
            case kVK_End: return "↘"
            case kVK_PageUp: return "⇞"
            case kVK_PageDown: return "⇟"
            default:
                if let f = functionKeys[Int(code)] { return "F\(f)" }
                return fallback ?? "?"
            }
        }

        static let functionKeys: [Int: Int] = [
            kVK_F1: 1, kVK_F2: 2, kVK_F3: 3, kVK_F4: 4, kVK_F5: 5, kVK_F6: 6, kVK_F7: 7, kVK_F8: 8,
            kVK_F9: 9, kVK_F10: 10, kVK_F11: 11, kVK_F12: 12, kVK_F13: 13, kVK_F14: 14, kVK_F15: 15,
            kVK_F16: 16, kVK_F17: 17, kVK_F18: 18, kVK_F19: 19, kVK_F20: 20,
        ]

        /// Una scorciatoia globale deve avere ⌃, ⌥ o ⌘ (⇧ da solo cambierebbe le lettere in ogni app),
        /// salvo i tasti funzione. Esc resta per annullare la registrazione.
        var isValid: Bool {
            if Int(keyCode) == kVK_Escape { return false }
            if Self.functionKeys[Int(keyCode)] != nil { return true }
            return !modifiers.intersection([.control, .option, .command]).isEmpty
        }
    }

    static var enabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static var shortcut: Shortcut {
        let d = UserDefaults.standard
        guard let code = d.object(forKey: keyCodeKey) as? Int, let mods = d.object(forKey: modifiersKey) as? Int else { return .default }
        let s = Shortcut(keyCode: UInt32(code), modifiers: NSEvent.ModifierFlags(rawValue: UInt(mods)).intersection(Shortcut.allowedModifiers),
                         keyLabel: d.string(forKey: keyLabelKey))
        return s.isValid ? s : .default
    }

    static func setEnabled(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: enabledKey)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func save(_ s: Shortcut) {
        let d = UserDefaults.standard
        d.set(Int(s.keyCode), forKey: keyCodeKey)
        d.set(Int(s.modifiers.rawValue), forKey: modifiersKey)
        if let l = s.keyLabel { d.set(l, forKey: keyLabelKey) } else { d.removeObject(forKey: keyLabelKey) }
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static func resetToDefault() {
        let d = UserDefaults.standard
        for k in [keyCodeKey, modifiersKey, keyLabelKey] { d.removeObject(forKey: k) }
        NotificationCenter.default.post(name: changed, object: nil)
    }
}

// MARK: - Scorciatoia globale (Carbon)

/// `RegisterEventHotKey`: funziona da qualsiasi app senza il permesso di Accessibilità (a differenza di un
/// monitor globale degli eventi). Una sola scorciatoia, quella della domanda rapida.
@MainActor
final class GlobalHotKey {
    static let shared = GlobalHotKey()
    var onPress: (() -> Void)?
    /// La registrazione non è riuscita (combinazione già presa): le Impostazioni lo dicono.
    private(set) var failed = false
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    nonisolated private static let signature: OSType = 0x4B52_5454 // "KRTT"

    private init() {}

    /// Registra la scorciatoia salvata (o nessuna se è disattivata).
    func apply() {
        unregister()
        failed = false
        guard QuickEntryHotKey.enabled else { return }
        installHandlerIfNeeded()
        let s = QuickEntryHotKey.shortcut
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(s.keyCode, s.carbonModifiers, EventHotKeyID(signature: Self.signature, id: 1),
                                         GetApplicationEventTarget(), 0, &newRef)
        if status == noErr { ref = newRef } else { failed = true }
    }

    /// Durante la registrazione di una scorciatoia nuova: quella attuale non deve scattare.
    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }

    private func installHandlerIfNeeded() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var h: EventHandlerRef?
        // Gestore C senza contesto: arriva sul thread principale (coda eventi dell'app).
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            let st = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                       nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard st == noErr, id.signature == GlobalHotKey.signature else { return OSStatus(eventNotHandledErr) }
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotKey.shared.onPress?() } }
            return noErr
        }, 1, &spec, nil, &h)
        handler = h
    }
}

// MARK: - Azioni in attesa del motore

/// Domande e aperture arrivate prima che il motore sia pronto (avvio da Comandi Rapidi o da Spotlight).
@MainActor
enum SystemIntegration {
    private static var ready = false
    private static var pending: [() -> Void] = []

    static func whenEngineReady(_ f: @escaping () -> Void) {
        if ready { f() } else { pending.append(f) }
    }

    static func engineReady() {
        ready = true
        let queued = pending
        pending = []
        queued.forEach { $0() }
    }

    static func engineStopped() { ready = false }
}

// MARK: - AppDelegate

extension AppDelegate {
    /// Da `applicationDidFinishLaunching`, dopo la costruzione della finestra.
    func setUpSystemIntegration() {
        QuickEntryPanel.shared.onSubmit = { [weak self] q in self?.askCouncil(q) }
        GlobalHotKey.shared.onPress = { QuickEntryPanel.shared.toggle() }
        GlobalHotKey.shared.apply()
        NotificationCenter.default.addObserver(forName: QuickEntryHotKey.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { GlobalHotKey.shared.apply() }
        }
        AskCouncilInbox.handler = { [weak self] q in self?.askCouncil(q) }
    }

    /// Menu Archivio e menu della barra dei menu.
    @objc func showQuickEntry(_ sender: Any?) { QuickEntryPanel.shared.show() }

    /// Domanda dal pannello rapido o da Comandi Rapidi: finestra principale in primo piano e discussione
    /// avviata con la selezione attuale (partecipanti, round, giudice).
    func askCouncil(_ question: String) {
        showMainWindow(nil)
        SystemIntegration.whenEngineReady { [weak self] in self?.startQuickDebate(question) }
    }

    private func startQuickDebate(_ q: String) {
        if store.current != nil { newDebate(nil) }
        // Bozza della nuova discussione (ripristinata da `newDiscussion`).
        let draft = store.question
        // Allegati nella bozza: partirebbero con la domanda rapida. La domanda va nel composer e decide l'utente.
        guard store.attachments.isEmpty else {
            store.question = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? q : draft + "\n\n" + q
            return
        }
        store.question = q
        Task { @MainActor [weak self] in
            guard let self else { return }
            // Avvio a freddo: i modelli arrivano poco dopo il motore. Al massimo 10 s, poi la domanda resta nel
            // composer (per esempio con meno di due partecipanti), con il motivo già scritto lì.
            for _ in 0..<40 where !self.store.canStart {
                try? await Task.sleep(for: .milliseconds(250))
            }
            // Non avviata: la bozza non va persa, resta con la domanda in fondo (come con gli allegati).
            let keepBoth = { if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { self.store.question = draft + "\n\n" + q } }
            guard self.store.question == q else { return }
            guard self.store.canStart else { keepBoth(); return }
            await self.store.start()
            if self.store.startError == nil {
                // Avviata: torna la bozza che c'era prima.
                if self.store.question.isEmpty { self.store.question = draft }
            } else if self.store.question == q {
                keepBoth()
            }
        }
    }

    /// Discussione scelta in Spotlight.
    func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == CSSearchableItemActionType,
              let id = SpotlightIndex.debateId(from: userActivity) else { return false }
        showMainWindow(nil)
        SystemIntegration.whenEngineReady { [weak self] in
            guard let self else { return }
            self.sidebar.selected = id
            Task { await self.store.open(id) }
        }
        return true
    }
}
