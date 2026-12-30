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
    /// Partagée avec la fenêtre : « Tous les serveurs » l'ouvre sur la bonne page
    let navigation = Navigation()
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

/// Panneau de la barre des menus : état, action principale, favoris, et toutes les autres actions dans « … »
struct MenuBarPanel: View {
    @ObservedObject var model: Model
    @ObservedObject var updater: Updater
    @ObservedObject var navigation: Navigation
    @Environment(\.openWindow) private var openWindow

    private var look: StateLook { model.look }

    var body: some View {
        VStack(spacing: 0) {
            if let release = updater.available {
                Button { Task { await updater.install(release) } } label: {
                    Label("Installer la mise à jour \(release.version) et relancer", systemImage: "arrow.down.circle.fill")
                }
                .buttonStyle(SoftStyle(prominent: true, wide: true))
                .padding(12)
            }
            head
            favorites
            Divider()
            footer
        }
        .frame(width: 340)
        .foregroundStyle(Theme.text)
        .background(Theme.surface)
    }

    // MARK: État

    private var head: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ShieldMark(look: look, height: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(look.title).font(.system(size: 26, weight: .bold)).tracking(-0.6)
                        .lineLimit(1).minimumScaleFactor(0.6)
                    Text(model.shortPlace).font(.system(size: 14))
                }
            }
            .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(facts, id: \.self) { Text(verbatim: $0) }
            }
            .font(.system(size: 13))
            .fixedSize(horizontal: false, vertical: true)
            actions
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(look.ink)
        .background(look.fill)
        .animation(.easeOut(duration: 0.25), value: look)
    }

    /// Serveur, adresse et prochain changement : seulement ce qui est connu
    private var facts: [String] {
        var lines: [String] = []
        if !look.working {
            let name = model.state == .connected ? model.currentName : model.state == .waiting ? model.tunnelName : nil
            let ip = model.located ? model.ip?.ip : nil
            let line = [name, ip].compactMap { $0 }.joined(separator: " · ")
            if !line.isEmpty { lines.append(line + (ip != nil && model.sameIP ? String(localized: " · inchangée") : "")) }
            if model.state == .paused {
                if let text = model.resumeText { lines.append(text) }
            } else if let reason = model.holdReason {
                lines.append(String(localized: "Changement reporté : \(reason.text)"))
            } else if model.currentID != nil, !model.singleRunning, model.interval > 0, let next = model.nextChange {
                lines.append(String(localized: "Prochain serveur vers \(next.formatted(date: .omitted, time: .shortened))"))
            } else if model.exposed, let since = model.stoppedSince, Calendar.current.isDateInToday(since) {
                lines.append(String(localized: "Depuis \(since.formatted(date: .omitted, time: .shortened))"))
            }
        }
        if DataCap.on { lines.append(String(localized: "Données ce mois : \(dataSize(model.monthUsage)) sur \(dataSize(DataCap.limit))")) }
        return lines
    }

    @ViewBuilder private var actions: some View {
        let main = PillStyle(fill: look.ink, ink: look.inverse, height: 40, size: 14, padding: 12)
        let second = PillStyle(ink: look.ink, border: look.rule, height: 40, size: 14, wide: false, padding: 14)
        HStack(spacing: 8) {
            if look.working {
                Button {} label: { Text(look.title) }.buttonStyle(main).disabled(true)
            } else if model.installed {
                Button { model.changeNow() } label: {
                    Text(model.paused != nil ? "Reprendre" : model.singleRunning ? "Reconnecter" : "Changer de serveur")
                }
                .buttonStyle(main).disabled(model.busy)
                Button("Arrêter") { model.stop() }.buttonStyle(second).disabled(model.busy).help("Couper le VPN").fixedSize()
            } else if model.canStart {
                Button("Connecter le VPN") { model.apply() }.buttonStyle(main).disabled(!model.canApply)
            } else {
                Button("Choisir les serveurs") { showWindow(.servers) }.buttonStyle(main).help(model.startHint)
            }
        }
    }

    // MARK: Favoris

    /// Les favoris, sinon les premiers serveurs de la liste
    @ViewBuilder private var favorites: some View {
        let starred = model.library.servers.filter(\.favorite)
        let shown = Array((starred.isEmpty ? model.library.servers : starred).prefix(5))
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(starred.isEmpty ? "Serveurs" : "Favoris")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
                    .padding(.horizontal, 10).padding(.bottom, 4)
                ForEach(shown) { MenuBarServer(server: $0, model: model) }
            }
            .padding(.horizontal, 8).padding(.vertical, 12)
        }
    }

    // MARK: Bas du panneau

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Tous les serveurs") { showWindow(.servers) }.buttonStyle(SoftStyle(wide: true))
            Button("Ouvrir l'app") { showWindow() }.buttonStyle(SoftStyle(wide: true))
            Menu { more } label: {
                Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Autres actions")
            .accessibilityLabel("Autres actions")
        }
        .padding(12)
    }

    @ViewBuilder private var more: some View {
        if let uplink = model.uplink { Text("Connexion : \(uplink.title)") }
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
        }

        Divider()

        Button("Quitter VPN Rotate") { NSApp.terminate(nil) }.keyboardShortcut("q")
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

    /// Sans page précisée, la fenêtre reste où elle était
    private func showWindow(_ page: Page? = nil) {
        if let page { navigation.page = page }
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Un serveur du panneau : un clic s'y connecte
private struct MenuBarServer: View {
    let server: Server
    @ObservedObject var model: Model
    @StateObject private var hovering = Box(false)

    var body: some View {
        let code = countryCode(in: server.name)
        let connected = model.connectedServer == server.id
        Button { model.go(to: server) } label: {
            HStack(spacing: 10) {
                CountryIcon(code: code, size: 22)
                VStack(alignment: .leading, spacing: 0) {
                    Text(code.map(countryName) ?? server.name).font(.system(size: 14, weight: .semibold))
                    if code != nil { Text(verbatim: server.name).font(.system(size: 11)).foregroundStyle(Theme.dim) }
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                if connected {
                    Label("Connecté", systemImage: "checkmark").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.connectedLine)
                } else if case .time(let time)? = model.latencies[server.id] {
                    Text(verbatim: "\(Int(time.rounded())) ms").font(.system(size: 13)).monospacedDigit().foregroundStyle(Theme.dim)
                }
            }
            .padding(.horizontal, 10).frame(height: 42)
            .background(hovering.value && !connected ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering.value = $0 }
        .allowsHitTesting(!connected)
        .disabled(model.busy || !model.hasWireGuard)
        .help(connected ? String(localized: "Connecté") : model.goHint(server))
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
