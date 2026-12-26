import SwiftUI

// La fenêtre est une carte du monde en plein cadre. Par-dessus flottent :
// le panneau de contrôle à gauche (état, actions, pages), le panneau des serveurs
// qui le remplace, et une feuille au centre pour les statistiques, les réglages et le journal.

/// Largeurs des panneaux de gauche, marge comprise : la carte se centre dans la place restante
enum PanelWidth {
    static let control: CGFloat = 288
    static let servers: CGFloat = 540
    static let margin: CGFloat = 10
}

/// Pays survolé dans la liste des serveurs, montré sur la carte
final class MapPreview: ObservableObject {
    @Published var country: String?
}

/// Bande transparente qui permet de déplacer la fenêtre, la barre de titre étant masquée
struct WindowDragArea: View {
    var body: some View {
        if #available(macOS 15.0, *) {
            Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture())
        } else {
            Color.clear
        }
    }
}

// MARK: - Panneau de contrôle

struct ControlPanel: View {
    @EnvironmentObject var model: Model
    @Binding var page: Page

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Place des boutons de la fenêtre (fermer, réduire, agrandir)
            WindowDragArea().frame(height: 46)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    stateRow
                    identity
                    addressLine
                    if model.state == .paused, let text = model.resumeText { pauseWarning(text) }
                    modeRow
                    actions
                    if model.installed {
                        SessionFacts(live: model.live)
                    } else if !model.library.single, !model.library.selected.isEmpty {
                        rotationPreview
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 14)
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider().padding(.horizontal, 12)
            navigation.padding(10)
        }
        .frame(width: PanelWidth.control - PanelWidth.margin)
        .frame(maxHeight: .infinity)
        // Le haut du panneau prend la couleur de l'état : on le voit d'un coup d'œil
        .background {
            LinearGradient(stops: [.init(color: model.state.color.opacity(0.28), location: 0),
                                   .init(color: model.state.color.opacity(0), location: 0.35)],
                           startPoint: .top, endPoint: .bottom)
                .panelClip()
                .animation(.easeInOut(duration: 0.4), value: model.state)
                .allowsHitTesting(false)
        }
        .panelGlass()
    }

    // MARK: État

    private var stateRow: some View {
        HStack(spacing: 8) {
            if model.busy {
                ProgressView().controlSize(.small)
                Text("EN COURS…").font(.caption.weight(.semibold)).tracking(0.6).foregroundStyle(.secondary)
            } else {
                Label {
                    Text(model.state.title.uppercased()).tracking(0.6)
                } icon: {
                    Image(systemName: model.state.symbol)
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(model.state.color.opacity(0.18), in: Capsule())
                .overlay(Capsule().strokeBorder(model.state.color.opacity(0.5)))
            }
            Spacer(minLength: 4)
            if let uplink = model.uplink {
                Image(systemName: uplink.symbol)
                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    .help("Connexion utilisée par le VPN : \(uplink.title)")
                    .accessibilityLabel("Connexion utilisée par le VPN : \(uplink.title)")
            }
        }
    }

    private var identity: some View {
        HStack(alignment: .center, spacing: 12) {
            FlagBadge(name: model.tunnelName ?? model.ip?.country, size: 44)
            Text(model.tunnelName ?? place ?? String(localized: "Position inconnue"))
                .font(.title2.weight(.bold)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            countdown
        }
    }

    @ViewBuilder private var countdown: some View {
        if model.state == .paused, let pause = model.paused, pause.end > Date() {
            Countdown(live: model.live, since: pause.start, interval: pause.end.timeIntervalSince(pause.start),
                      event: "Reprise du VPN", help: "Temps avant la reprise du VPN")
                .scaleEffect(0.8).frame(width: 64, height: 64)
        } else if model.installed, model.interval > 0, model.holdReason == nil, let last = model.lastChange {
            Countdown(live: model.live, since: last,
                      interval: (model.nextChange ?? last.addingTimeInterval(model.interval)).timeIntervalSince(last))
                .scaleEffect(0.8).frame(width: 64, height: 64)
        }
    }

    private var place: String? {
        guard let ip = model.ip else { return nil }
        let parts = [ip.city, ip.country.map(countryName)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    @ViewBuilder private var addressLine: some View {
        if let ip = model.ip {
            let details = [model.tunnelName == nil ? nil : place, ip.org].compactMap { $0 }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(ip.ip).monospacedDigit().textSelection(.enabled)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(ip.ip, forType: .string)
                    } label: { Image(systemName: "doc.on.doc") }
                        .buttonStyle(.borderless).help("Copier l'adresse IP")
                        .accessibilityLabel("Copier l'adresse IP")
                    if model.sameIP {
                        Label("Inchangée", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .help("Ce serveur sort avec la même adresse IP que le précédent : le changement n'a pas changé l'adresse")
                    }
                }
                if !details.isEmpty { Text(details.joined(separator: " · ")).lineLimit(2) }
            }
            .font(.callout).foregroundStyle(.secondary)
        } else {
            Text(model.ipError ? "Adresse IP indisponible" : "Recherche de l'adresse IP…")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func pauseWarning(_ resume: String) -> some View {
        Label {
            Text((model.applied?.killSwitch ?? true
                  ? String(localized: "Votre vraie adresse est visible, et le blocage hors VPN est levé.")
                  : String(localized: "Votre vraie adresse est visible.")) + " " + resume + ".")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "eye.fill").foregroundStyle(VPNState.paused.color)
        }
        .font(.callout)
    }

    private var modeRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Mode de connexion", selection: Binding(get: { model.library.single },
                                                           set: { model.setSingle($0) })) {
                Text("Rotation").tag(false)
                Text("Serveur unique").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(model.busy)
            Text(model.library.single ? "Reste sur le même serveur"
                 : "\(model.enabledCount) serveurs · toutes les \(model.library.minutes) min")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    // MARK: Actions

    @ViewBuilder private var actions: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.installed {
                runningActions
            } else if model.canStart || (model.library.single && !model.library.servers.isEmpty) {
                Button { model.apply() } label: {
                    Label(model.library.single ? "Se connecter" : "Démarrer la rotation", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .glassProminentButton()
                .disabled(!model.canApply)
                .help(!model.canStart ? model.startHint
                      : model.library.single ? String(localized: "Se connecter au serveur choisi") : String(localized: "Démarrer la rotation"))
                if model.library.single { singleMenu }
                Text("Quittez d'abord toute autre application VPN.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Button { page = .servers } label: {
                    Label("Ajouter des serveurs", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .glassProminentButton()
                Text(model.library.single ? "Ajoutez un serveur pour démarrer le VPN."
                     : "Cochez au moins 2 serveurs pour démarrer la rotation.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .controlSize(.large)
        .disabled(model.busy)
    }

    @ViewBuilder private var runningActions: some View {
        let paused = model.state == .paused
        Button { model.changeNow() } label: {
            Group {
                paused ? Label("Reprendre", systemImage: "play.fill")
                    : model.singleRunning ? Label("Reconnecter", systemImage: "arrow.clockwise")
                    : Label("Serveur suivant", systemImage: "forward.fill")
            }
            .frame(maxWidth: .infinity)
        }
        .glassProminentButton()
        .keyboardShortcut("r")
        .help(paused ? "Terminer la pause et relancer le VPN (⌘R)"
              : model.singleRunning ? "Couper puis relancer la connexion à ce serveur (⌘R)"
              : "Changer de serveur maintenant (⌘R)")
        // Trois menus côte à côte : sans leur flèche quand la place manque, plutôt que coupés
        ViewThatFits(in: .horizontal) {
            runningMenus
            runningMenus.menuIndicator(.hidden)
        }
        .labelStyle(.titleOnly)
        .controlSize(.regular)
        Button(role: .destructive) { model.stop() } label: {
            Label("Arrêter", systemImage: "stop.fill").frame(maxWidth: .infinity)
        }
        .glassButton()
        .help("Couper le VPN")
    }

    private var runningMenus: some View {
        HStack(spacing: 8) {
            if model.library.single {
                singleMenu
            } else if !model.pending && !model.activeNames.isEmpty {
                Menu {
                    FavoritesFirst(items: model.activeNames.keys.sorted(), id: \.self,
                                   favorite: { model.isFavorite(installed: $0) }) { id in
                        Button { model.changeNow(id) } label: {
                            let name = model.activeNames[id] ?? id
                            Text([countryCode(in: name).map(flag), name].compactMap { $0 }.joined(separator: " "))
                        }
                        .disabled(id == model.currentID)
                    }
                } label: { Label("Aller sur", systemImage: "list.bullet") }
                    .help("Choisir le prochain serveur")
                Menu { KeepChoices(model: model) } label: { Label("Garder", systemImage: "pin.fill") }
                    .disabled(!model.canKeep && model.keepUntil == nil)
                    .help("Rester sur ce serveur un moment ; la rotation reprend toute seule")
            }
            Menu { PauseChoices(model: model) } label: { Label("Pause", systemImage: "pause.fill") }
                .disabled(!model.canPause)
                .help(model.canPause || model.busy ? "Couper le VPN un moment ; il reprend tout seul"
                      : "Appliquez d'abord la mise à jour pour pouvoir mettre le VPN en pause")
        }
    }

    /// Serveur unique : s'y connecte tout de suite si le VPN tourne, sinon le choisit seulement
    private var singleMenu: some View {
        let chosen = model.library.selected.first
        return Menu {
            FavoritesFirst(items: model.library.servers, id: \.id, favorite: \.favorite) { server in
                Button {
                    if model.installed { model.connectOnly(server) } else { model.library.singleServer = server.id }
                } label: {
                    Text([countryCode(in: server.name).map(flag), server.name].compactMap { $0 }.joined(separator: " "))
                }
                .disabled(model.installed
                          ? !model.hasWireGuard || (model.singleRunning && server.id == model.connectedServer)
                          : server.id == chosen?.id)
            }
        } label: {
            Label(model.installed ? String(localized: "Serveurs") : chosen?.name ?? String(localized: "Choisir un serveur"),
                  systemImage: "list.bullet").lineLimit(1)
        }
    }

    /// VPN arrêté : les serveurs qui tourneront au démarrage
    private var rotationPreview: some View {
        let servers = model.library.selected
        return VStack(alignment: .leading, spacing: 8) {
            Text("Dans la rotation").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(servers.prefix(6)) { server in
                HStack(spacing: 8) {
                    Text(countryCode(in: server.name).map(flag) ?? "🌐")
                    Text(server.name).lineLimit(1)
                    Spacer(minLength: 0)
                    if server.favorite {
                        Image(systemName: "star.fill").font(.caption2).foregroundStyle(.yellow)
                    }
                }
            }
            if servers.count > 6 {
                Button(servers.count == 7 ? "et 1 autre…" : "et \(servers.count - 6) autres…") { page = .servers }
                    .buttonStyle(.link).font(.caption)
            }
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, 4)
    }

    // MARK: Pages

    private var navigation: some View {
        VStack(spacing: 2) {
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, item in
                Button { page = item } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).frame(width: 20)
                        Text(item.label)
                        Spacer()
                        if item == .servers {
                            Text("\(model.library.servers.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(page == item ? Color.primary.opacity(0.1) : .clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(item.label) (⌘\(index + 1))")
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
        }
    }
}

// MARK: - Feuille centrale

/// Statistiques, réglages et journal : une feuille opaque au-dessus de la carte assombrie
struct FloatingSheet<Content: View>: View {
    let title: String
    let close: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        ZStack {
            Color.black.opacity(0.35)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: close)
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                ZStack {
                    WindowDragArea()
                    HStack {
                        Text(title).font(.title2.weight(.bold))
                        Spacer()
                        Button(action: close) {
                            Image(systemName: "xmark").font(.system(size: 13, weight: .semibold))
                                .frame(width: 28, height: 28)
                                .background(.quaternary, in: Circle())
                        }
                        .buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                        .help("Revenir à la carte (Échap)")
                        .accessibilityLabel("Fermer \(title)")
                    }
                    .padding(.horizontal, 20)
                }
                .frame(height: 56)
                Divider()
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.primary.opacity(0.1)))
            .shadow(color: .black.opacity(0.3), radius: 24, y: 10)
            .frame(maxWidth: 860)
            .padding(.horizontal, 40).padding(.top, 36).padding(.bottom, 28)
        }
    }
}

/// Repères de la session en cours, sous les boutons : prochain changement, durée, données
private struct SessionFacts: View {
    @EnvironmentObject var model: Model
    @ObservedObject var live: Live

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let reason = model.holdReason {
                fact("hand.raised.fill", "Prochain serveur") {
                    Text("reporté : \(reason.text)")
                }
            } else if model.state != .paused, !model.library.single, model.interval > 0, let next = model.nextChange {
                fact("forward.fill", "Prochain serveur") {
                    Text(next, style: .time)
                }
            }
            if let connection = live.connection {
                fact("clock", "Connecté depuis") { Text(duration(max(0, Date().timeIntervalSince(connection.start)))) }
                let total = Int64(clamping: connection.received) &+ Int64(clamping: connection.sent)
                fact("arrow.up.arrow.down", "Données échangées") {
                    Text(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))
                }
            }
        }
        .font(.callout)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.top, 4)
    }

    private func fact<V: View>(_ symbol: String, _ title: LocalizedStringKey, @ViewBuilder value: () -> V) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 6)
            value().monospacedDigit().fontWeight(.medium)
        }
        .lineLimit(1).minimumScaleFactor(0.8)
    }
}
