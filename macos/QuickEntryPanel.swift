// Pannello della domanda rapida (stile Quick Entry di Things): compare sopra qualsiasi app con la scorciatoia
// globale, senza attivare Krites finché non si invia. ↩ avvia la discussione e porta in primo piano la finestra
// principale, Esc (o un clic fuori) chiude.

import AppKit

@MainActor
final class QuickEntryPanel: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    static let shared = QuickEntryPanel()
    var onSubmit: ((String) -> Void)?

    private var panel: Panel?
    private var field: NSTextField!

    /// Pannello che riceve la tastiera senza attivare l'app (`.nonactivatingPanel`).
    private final class Panel: NSPanel {
        var onCancel: (() -> Void)?
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { false }
        override func cancelOperation(_ sender: Any?) { onCancel?() }
    }

    var isShown: Bool { panel?.isVisible == true }

    func toggle() { isShown ? close() : show() }

    func show() {
        let p = panel ?? makePanel()
        panel = p
        field.stringValue = ""
        position(p)
        p.makeKeyAndOrderFront(nil)
        p.makeFirstResponder(field)
    }

    func close() {
        panel?.orderOut(nil)
    }

    private func makePanel() -> Panel {
        let p = Panel(contentRect: NSRect(x: 0, y: 0, width: 640, height: 96),
                      styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
                      backing: .buffered, defer: true)
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { p.standardWindowButton(b)?.isHidden = true }
        p.isMovableByWindowBackground = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        // Anche sopra un'app a schermo intero e in ogni Spazio, come Spotlight.
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        p.title = L("Domanda rapida")
        p.delegate = self
        p.onCancel = { [weak self] in self?.close() }

        let glass = NSGlassEffectView()
        glass.cornerRadius = 18

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)

        let f = NSTextField()
        f.placeholderString = L("Chiedi al consiglio…")
        f.font = .systemFont(ofSize: 22)
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.lineBreakMode = .byTruncatingHead
        f.cell?.usesSingleLineMode = true
        f.delegate = self
        f.setAccessibilityLabel(L("Domanda per il consiglio"))
        field = f

        // Etichetta sempre visibile: cosa fanno ↩ ed Esc (niente da indovinare).
        let hint = NSTextField(labelWithString: L("↩ avvia la discussione con i partecipanti scelti · Esc chiude"))
        hint.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        hint.textColor = .secondaryLabelColor

        let stack = NSStackView(views: [f, hint])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4

        let content = NSView()
        for v in [icon, stack] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            icon.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 40),
            icon.heightAnchor.constraint(equalToConstant: 40),
            stack.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            f.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
        glass.contentView = content
        p.contentView = glass
        return p
    }

    /// Nello schermo del puntatore, a un terzo dall'alto (dove guarda chi usa Spotlight).
    private func position(_ p: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main else {
            p.center(); return
        }
        let v = screen.visibleFrame
        let size = p.frame.size
        p.setFrameOrigin(NSPoint(x: v.midX - size.width / 2, y: v.maxY - v.height / 3 - size.height / 2))
    }

    // MARK: Tastiera

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            submit()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        default:
            return false
        }
    }

    private func submit() {
        let q = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { NSSound.beep(); return }
        close()
        onSubmit?(q)
    }

    /// Clic in un'altra finestra o app: il pannello sparisce, come Spotlight.
    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}
