import SwiftUI

/// Réglage "Afficher dans la barre des menus", activé par défaut
enum MenuBarSetting {
    static let key = "menuBar"
    static var enabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
}

/// Icône de la barre des menus : l'état du VPN d'un coup d'œil.
/// En couleur quand l'adresse est exposée (tunnel tombé, VPN arrêté, pause) ;
/// avec l'option « Icône en couleur », aussi quand tout va bien.
struct MenuBarLabel: View {
    static let colorKey = "menuBarColor"
    static let countdownKey = "menuBarCountdown"
    @ObservedObject var state: Box<VPNState>
    @ObservedObject var countdown: Box<String?>
    @AppStorage(MenuBarLabel.colorKey) private var allColored = false
    @AppStorage(MenuBarLabel.countdownKey) private var showCountdown = false

    var body: some View {
        let icon = Image(nsImage: Self.image(state.value, colored: allColored || state.value.exposed))
        if showCountdown, let text = countdown.value {
            HStack(spacing: 4) {
                icon
                Text(text).monospacedDigit()
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("VPN Rotate : \(state.value.title), prochain changement dans \(text)")
        } else {
            icon.accessibilityLabel("VPN Rotate : \(state.value.title)")
        }
    }

    /// Temps restant avant le prochain changement, arrondi à la minute supérieure :
    /// « 12 min », « 1 h 05 », « < 1 min ». Rien si l'heure est déjà passée
    /// depuis plus d'une minute (Mac en veille, changement en cours)
    static func countdownText(until next: Date, now: Date = Date()) -> String? {
        let seconds = next.timeIntervalSince(now)
        guard seconds > -60 else { return nil }
        if seconds <= 60 { return String(localized: "< 1 min") }
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 60 { return String(localized: "\(minutes) min") }
        return String(localized: "\(minutes / 60) h \(String(format: "%02d", minutes % 60))")
    }

    /// Image modèle (monochrome) : macOS l'adapte au fond de la barre.
    /// En couleur, l'image n'est plus un modèle, sinon macOS retirerait la couleur.
    static func image(_ state: VPNState, colored: Bool) -> NSImage {
        let base = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil) ?? NSImage()
        guard colored else {
            base.isTemplate = true
            return base
        }
        let config = NSImage.SymbolConfiguration(paletteColors: [.white, NSColor(state.color)])
        let image = base.withSymbolConfiguration(config) ?? base
        image.isTemplate = false
        return image
    }
}

/// Garde le modèle sans suivre ses changements : chaque vue observe ce qu'elle affiche.
/// L'icône de la barre des menus ne se redessine ainsi que si l'état change.
@MainActor
final class Models: ObservableObject {
    let model = Model()
    let menuState: Box<VPNState>
    /// Texte du compte à rebours de la barre des menus, nil s'il n'y a rien à compter
    let countdown = Box<String?>(nil)
    private var watch: Any?
    private var tick: Timer?

    init() {
        menuState = Box(model.state)
        updateCountdown()
        // Le texte change à la minute : un relevé toutes les 10 s suffit
        let tick = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateCountdown() }
        }
        tick.tolerance = 2
        RunLoop.main.add(tick, forMode: .common)
        self.tick = tick
        Hotkey.shared.action = { [weak model] in model?.hotkeyPressed() }
        Hotkey.shared.update()
        watch = model.objectWillChange.sink { [weak self] _ in
            // Après coup : objectWillChange part avant la modification
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.updateCountdown()
                    guard self.menuState.value != self.model.state else { return }
                    self.menuState.value = self.model.state
                }
            }
        }
    }

    /// Mêmes conditions que « Prochain serveur » dans la fenêtre. Calculé même
    /// réglage éteint (c'est léger) pour s'afficher dès qu'on l'allume. Ne publie que
    /// si le texte change, pour ne pas redessiner la barre des menus pour rien.
    private func updateCountdown() {
        var text: String?
        if model.currentID != nil,
           model.state != .paused, model.holdReason == nil, !model.library.single,
           model.interval > 0, let next = model.nextChange {
            text = MenuBarLabel.countdownText(until: next)
        }
        if countdown.value != text { countdown.value = text }
    }
}

/// Menu natif : état, changement de serveur, arrêt et ouverture de la fenêtre
struct MenuBarMenu: View {
    @ObservedObject var model: Model
    @ObservedObject var updater: Updater
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let release = updater.available {
            Button("Installer la mise à jour \(release.version) et relancer") {
                Task { await updater.install(release) }
            }
            Divider()
        }

        Text(headline)
        if let ip = model.ip {
            Text("IP \(ip.ip)" + ([ip.city, ip.country].compactMap { $0 }.isEmpty ? ""
                : " · " + [ip.city, ip.country].compactMap { $0 }.joined(separator: ", "))
                + (model.sameIP ? String(localized: " · inchangée") : ""))
        }
        if let uplink = model.uplink { Text("Connexion : \(uplink.title)") }
        if DataCap.on { Text("Données ce mois : \(dataSize(model.monthUsage)) sur \(dataSize(DataCap.limit))") }
        if model.state == .paused, let text = model.resumeText { Text(text) }
        if let reason = model.holdReason {
            Text("Changement reporté : \(reason.text)")
        } else if model.currentID != nil, model.interval > 0, let next = model.nextChange {
            Text("Prochain changement vers \(next.formatted(date: .omitted, time: .shortened))")
        }

        Divider()

        Button(model.state == .paused ? "Reprendre maintenant"
               : model.singleRunning ? "Reconnecter" : "Changer de serveur maintenant") { model.changeNow() }
            .disabled(!model.installed || model.busy)
        if !model.library.single {
            Menu("Aller sur") {
                FavoritesFirst(items: servers, id: \.id, favorite: { model.isFavorite(installed: $0.id) }) { server in
                    Toggle(server.name, isOn: Binding(get: { model.currentID == server.id },
                                                      set: { _ in model.changeNow(server.id) }))
                }
            }
            .disabled(!model.installed || model.busy || servers.isEmpty)
            Menu("Garder ce serveur") { KeepChoices(model: model) }
                .disabled(!model.canKeep && model.keepUntil == nil)
        }
        Menu("Aller dans un pays") {
            let inRotation = Set(servers.compactMap { countryCode(in: $0.name) })
            let all = Set(model.library.servers.compactMap { countryCode(in: $0.name) })
            let sortedCodes: (Set<String>) -> [String] = { $0.sorted { countryName($0) < countryName($1) } }
            if !inRotation.isEmpty {
                Section("Dans la rotation") {
                    ForEach(sortedCodes(inRotation), id: \.self) { code in countryButton(code) }
                }
            }
            let others = all.subtracting(inRotation)
            if !others.isEmpty {
                Section("Hors rotation (serveur unique)") {
                    ForEach(sortedCodes(others), id: \.self) { code in countryButton(code) }
                }
            }
        }
        .disabled(model.busy || !model.hasWireGuard || model.library.servers.allSatisfy { countryCode(in: $0.name) == nil })
        // Tous les serveurs de la liste, même hors rotation
        Menu(model.library.single ? "Se connecter à" : "Rester sur un serveur") {
            FavoritesFirst(items: model.library.servers, id: \.id, favorite: \.favorite) { server in
                Toggle(server.name, isOn: Binding(
                    get: { model.singleRunning && model.connectedServer == server.id },
                    set: { if $0 { model.connectOnly(server) } }))
            }
        }
        .disabled(model.busy || !model.hasWireGuard || model.library.servers.isEmpty)

        Divider()

        if !model.profiles.isEmpty {
            Menu(model.currentProfile.map { String(localized: "Profil : \($0.name)") } ?? String(localized: "Profil")) {
                ProfileChoices(model: model)
            }
            .disabled(model.busy)
        }

        if !model.library.single, model.serverLists.contains(where: { $0.members(model.library).count >= 2 }) {
            Menu(model.serverLists.first { $0.matches(model.library) }.map { String(localized: "Liste : \($0.name)") }
                 ?? String(localized: "Liste")) {
                ServerListChoices(model: model)
            }
            .disabled(model.busy)
        }

        if model.installed {
            Menu("Mettre en pause") { PauseChoices(model: model) }.disabled(!model.canPause)
            Button("Arrêter le VPN") { model.stop() }.disabled(model.busy)
        } else {
            Button(model.library.single ? "Démarrer le VPN" : "Démarrer la rotation") { model.apply() }.disabled(!model.canApply)
        }

        Divider()

        Button("Ouvrir VPN Rotate") { showWindow() }
        Button("Quitter VPN Rotate") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }

    private var headline: String {
        if model.busy { return String(localized: "Opération en cours…") }
        if model.state == .connected, let name = model.currentName { return String(localized: "Connecté : \(name)") }
        if model.state == .waiting, let name = model.tunnelName { return String(localized: "En attente de connexion : \(name)") }
        return model.state.title
    }

    /// Un pays : passe sur un de ses serveurs, dans la rotation si possible
    private func countryButton(_ code: String) -> some View {
        Toggle("\(flag(code)) \(countryName(code))", isOn: Binding(
            get: { model.state == .connected && model.currentName.flatMap(countryCode(in:)) == code },
            set: { _ in _ = model.connect(country: code) }))
    }

    /// Serveurs de la rotation installée, dans l'ordre de la liste
    private var servers: [(id: String, name: String)] {
        model.activeNames.sorted { $0.key < $1.key }.map { (id: $0.key, name: $0.value) }
    }

    private func showWindow() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Fenêtre fermée : l'application reste dans la barre des menus, sans icône dans le Dock
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Ouverte par macOS à la connexion : seulement l'icône, si elle est affichée
    func applicationDidFinishLaunching(_ notification: Notification) {
        guard LoginItem.launchedAtLogin, MenuBarSetting.enabled else { return }
        // Après coup : la fenêtre peut ne pas être encore créée
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeMain { window.close() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !MenuBarSetting.enabled
    }

    /// Clic sur l'icône du Dock ou nouvelle ouverture depuis le Finder sans fenêtre visible
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        true
    }
}
