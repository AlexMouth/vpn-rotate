import AppKit
import ServiceManagement

/// Ouverture de l'application à la connexion au Mac. Rien n'est enregistré ici :
/// l'état affiché est toujours celui de macOS, modifiable aussi dans ses réglages.
@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var status = SMAppService.Status.notRegistered
    @Published private(set) var error: String?

    /// Demandée, même si macOS attend encore l'accord de l'utilisateur
    var requested: Bool { status == .enabled || status == .requiresApproval }

    /// macOS retient l'emplacement de l'application : une copie dans Téléchargements
    /// ou lancée depuis un dossier temporaire ne s'ouvrirait plus une fois déplacée
    let inApplications: Bool = {
        let folder = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent().path
        return FileManager.default.urls(for: .applicationDirectory, in: [.localDomainMask, .userDomainMask])
            .contains { $0.resolvingSymlinksInPath().path == folder }
    }()

    func refresh() {
        let new = SMAppService.mainApp.status
        guard new != status else { return }
        status = new
        error = nil
    }

    func set(_ on: Bool) {
        var failure: String?
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            failure = error.localizedDescription
        }
        refresh()
        // Accord en attente : le message qui renvoie aux réglages suffit
        error = requested == on ? nil : failure
    }

    /// Vrai si macOS vient d'ouvrir l'application à la connexion, et non l'utilisateur.
    /// À lire pendant applicationDidFinishLaunching.
    static var launchedAtLogin: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}
