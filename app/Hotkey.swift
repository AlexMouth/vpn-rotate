import AppKit
import Carbon.HIToolbox

/// Raccourci clavier global ⌃⌥⌘N : change de serveur depuis n'importe quelle app.
/// Passe par l'API Carbon des raccourcis, qui ne demande aucune autorisation d'accessibilité.
@MainActor
final class Hotkey: ObservableObject {
    static let key = "hotkey"
    static let label = "⌃⌥⌘N"
    static let shared = Hotkey()

    /// Vrai si macOS a refusé le raccourci (déjà pris par une autre app)
    @Published private(set) var failed = false
    /// Appelé à chaque appui
    var action: () -> Void = {}
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    /// Active ou retire le raccourci selon le réglage
    func update() {
        let on = UserDefaults.standard.bool(forKey: Self.key)
        if on, ref == nil {
            register()
        } else if !on {
            if let ref { UnregisterEventHotKey(ref) }
            ref = nil
            failed = false
        }
    }

    private func register() {
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { Hotkey.shared.action() } }
                return noErr
            }, 1, &spec, nil, &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x5650_4E52), id: 1) // « VPNR »
        let status = RegisterEventHotKey(UInt32(kVK_ANSI_N), UInt32(cmdKey | optionKey | controlKey),
                                         id, GetApplicationEventTarget(), 0, &ref)
        failed = status != noErr
        if failed { ref = nil }
        if ProcessInfo.processInfo.environment["VPNROTATE_TEST_ROOT"] != nil {
            FileHandle.standardError.write(Data("HOTKEY \(failed ? "refusé (\(status))" : "enregistré")\n".utf8))
        }
    }
}
