import AppKit
import Carbon.HIToolbox

/// Raccourci clavier global (⌃⌥⌘N par défaut, modifiable) : change de serveur depuis n'importe quelle app.
/// Passe par l'API Carbon des raccourcis, qui ne demande aucune autorisation d'accessibilité.
@MainActor
final class Hotkey: ObservableObject {
    static let key = "hotkey"
    static let codeKey = "hotkeyCode"
    static let modifiersKey = "hotkeyModifiers"
    static let shared = Hotkey()

    private static let defaultCode = kVK_ANSI_N
    private static let defaultModifiers = cmdKey | optionKey | controlKey

    /// Vrai si macOS a refusé le raccourci (déjà pris par une autre app)
    @Published private(set) var failed = false
    /// Texte du raccourci, par exemple ⌃⌥⌘N
    @Published private(set) var label = Hotkey.text(code: Hotkey.code, modifiers: Hotkey.modifiers)
    /// En attente de la nouvelle combinaison de touches
    @Published private(set) var recording = false
    /// Appelé à chaque appui
    var action: () -> Void = {}
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var monitor: Any?

    static var code: Int {
        let value = UserDefaults.standard.object(forKey: codeKey) as? Int ?? defaultCode
        return (0..<128).contains(value) ? value : defaultCode
    }

    static var modifiers: Int {
        let value = UserDefaults.standard.object(forKey: modifiersKey) as? Int ?? defaultModifiers
        return validModifiers(value) ? value : defaultModifiers
    }

    /// Au moins ⌘, ⌥ ou ⌃ (⇧ seul taperait une majuscule), et rien d'autre que ces quatre touches
    static func validModifiers(_ value: Int) -> Bool {
        let all = cmdKey | optionKey | controlKey | shiftKey
        return value & ~all == 0 && value & (cmdKey | optionKey | controlKey) != 0
    }

    /// Active ou retire le raccourci selon le réglage
    func update() {
        let on = UserDefaults.standard.bool(forKey: Self.key)
        if on, ref == nil {
            register()
        } else if !on {
            unregister()
        }
    }

    /// Après un changement de combinaison (ou une restauration)
    func reload() {
        label = Self.text(code: Self.code, modifiers: Self.modifiers)
        unregister()
        update()
    }

    private func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        failed = false
    }

    private func register() {
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // Pendant le choix d'une nouvelle combinaison, l'ancienne ne fait rien
                        if !Hotkey.shared.recording { Hotkey.shared.action() }
                    }
                }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x5650_4E52), id: 1) // « VPNR »
        let status = RegisterEventHotKey(UInt32(Self.code), UInt32(Self.modifiers),
                                         id, GetApplicationEventTarget(), 0, &ref)
        failed = status != noErr
        if failed { ref = nil }
        if ProcessInfo.processInfo.environment["VPNROTATE_TEST_ROOT"] != nil {
            FileHandle.standardError.write(Data("HOTKEY \(label) \(failed ? "refusé (\(status))" : "enregistré")\n".utf8))
        }
    }

    // MARK: Choix de la combinaison

    /// La prochaine touche tapée avec ⌘, ⌥ ou ⌃ devient le raccourci. Échap annule.
    func startRecording() {
        guard !recording else { return }
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let code = event.keyCode, flags = event.modifierFlags
            let handled = MainActor.assumeIsolated { self?.handle(code, flags) ?? false }
            return handled ? nil : event
        }
    }

    /// Vrai si la touche est prise par l'enregistrement (elle n'atteint pas le reste de la fenêtre)
    private func handle(_ code: UInt16, _ flags: NSEvent.ModifierFlags) -> Bool {
        if code == UInt16(kVK_Escape) {
            stopRecording()
            return true
        }
        let modifiers = Self.carbon(flags)
        // Sans touche de commande : on attend une vraie combinaison
        guard Self.validModifiers(modifiers) else {
            NSSound.beep()
            return true
        }
        UserDefaults.standard.set(Int(code), forKey: Self.codeKey)
        UserDefaults.standard.set(modifiers, forKey: Self.modifiersKey)
        stopRecording()
        reload()
        return true
    }

    func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
    }

    func reset() {
        UserDefaults.standard.removeObject(forKey: Self.codeKey)
        UserDefaults.standard.removeObject(forKey: Self.modifiersKey)
        reload()
    }

    var isDefault: Bool { Self.code == Self.defaultCode && Self.modifiers == Self.defaultModifiers }

    private static func carbon(_ flags: NSEvent.ModifierFlags) -> Int {
        var value = 0
        if flags.contains(.command) { value |= cmdKey }
        if flags.contains(.option) { value |= optionKey }
        if flags.contains(.control) { value |= controlKey }
        if flags.contains(.shift) { value |= shiftKey }
        return value
    }

    // MARK: Texte affiché

    static func text(code: Int, modifiers: Int) -> String {
        var text = ""
        if modifiers & controlKey != 0 { text += "⌃" }
        if modifiers & optionKey != 0 { text += "⌥" }
        if modifiers & shiftKey != 0 { text += "⇧" }
        if modifiers & cmdKey != 0 { text += "⌘" }
        return text + keyName(code)
    }

    private static let special: [Int: String] = [
        kVK_Space: String(localized: "Espace"), kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20",
    ]

    /// Caractère de la touche selon la disposition du clavier (A sur un clavier AZERTY, Q sur QWERTY…)
    private static func keyName(_ code: Int) -> String {
        if let name = special[code] { return name }
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "#\(code)" }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return "#\(code)" }
        return String(utf16CodeUnits: chars, count: length).uppercased()
    }
}
