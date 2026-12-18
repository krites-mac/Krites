// Riga di Impostazioni ▸ Generale per la scorciatoia della domanda rapida: interruttore e registratore della
// combinazione. Va inserita nella sezione "Avvio e barra dei menu" di Settings.swift (vedi la PR).

import AppKit
import Combine
import SwiftUI

struct QuickEntryShortcutRow: View {
    @State private var enabled = QuickEntryHotKey.enabled
    @State private var shortcut = QuickEntryHotKey.shortcut
    @State private var recording = false
    @State private var failed = GlobalHotKey.shared.failed
    @State private var monitor: Any?

    private var detail: String {
        var s = L("Da qualsiasi app apre un campo per chiedere al consiglio: ↩ avvia la discussione con i partecipanti scelti, Esc chiude.")
        if enabled && failed { s += " " + L("Questa combinazione è già usata: scegline un'altra.") }
        return s
    }

    var body: some View {
        SettingsRow(L("Domanda rapida da tastiera"), detail: detail) {
            HStack(spacing: 10) {
                Button(recording ? L("Premi la combinazione…") : shortcut.display) {
                    recording ? stopRecording() : startRecording()
                }
                .disabled(!enabled)
                .help(recording ? L("Esc annulla") : L("Fai clic e premi la nuova combinazione"))
                .accessibilityLabel(L("Scorciatoia della domanda rapida"))
                .accessibilityValue(shortcut.display)
                if shortcut != .default {
                    Button(L("Ripristina")) {
                        QuickEntryHotKey.resetToDefault()
                        shortcut = QuickEntryHotKey.shortcut
                    }
                    .disabled(!enabled)
                }
                Toggle(L("Domanda rapida da tastiera"), isOn: $enabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            .fixedSize()
        }
        .onChange(of: enabled) { _, on in
            if !on { stopRecording() }
            QuickEntryHotKey.setEnabled(on)
        }
        .onReceive(NotificationCenter.default.publisher(for: QuickEntryHotKey.changed)) { _ in
            // Dopo `GlobalHotKey.apply()`, che osserva la stessa notifica.
            DispatchQueue.main.async { failed = GlobalHotKey.shared.failed }
        }
        .onDisappear { stopRecording() }
    }

    private func startRecording() {
        recording = true
        // La scorciatoia attuale non deve scattare mentre se ne registra una nuova.
        GlobalHotKey.shared.unregister()
        // Durante la registrazione nessun tasto arriva ad altri controlli (il monitor ritorna nil).
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let code = UInt32(event.keyCode)
            let mods = event.modifierFlags.intersection(QuickEntryHotKey.Shortcut.allowedModifiers)
            let label = event.charactersIgnoringModifiers?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
            MainActor.assumeIsolated { capture(code: code, modifiers: mods, label: label) }
            return nil
        }
    }

    private func capture(code: UInt32, modifiers mods: NSEvent.ModifierFlags, label: String?) {
        if Int(code) == 53, mods.isEmpty { stopRecording(); return } // Esc
        let s = QuickEntryHotKey.Shortcut(keyCode: code, modifiers: mods, keyLabel: label?.isEmpty == false ? label : nil)
        guard s.isValid else { NSSound.beep(); return }
        QuickEntryHotKey.save(s)
        shortcut = s
        stopRecording(reapply: false)
    }

    private func stopRecording(reapply: Bool = true) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard recording else { return }
        recording = false
        if reapply { GlobalHotKey.shared.apply() }
    }
}
