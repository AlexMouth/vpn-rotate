import SwiftUI

// Page Carte : le panneau d'état, en pleine couleur, posé sur la carte du monde.

enum PanelWidth {
    static let state: CGFloat = 372
    static let margin: CGFloat = 14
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

struct HomePage: View {
    @ObservedObject var navigation: Navigation
    @ObservedObject var preview: MapPreview

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                DashboardView(leading: PanelWidth.state + PanelWidth.margin, top: HeaderSize.height,
                              narrow: proxy.size.width < 1000,
                              navigation: navigation, preview: preview)
                StatePanel(navigation: navigation, compact: proxy.size.height < 700)
                    .frame(width: PanelWidth.state)
                    .padding(.top, HeaderSize.height)
                    .padding([.leading, .bottom], PanelWidth.margin)
            }
        }
        .ignoresSafeArea()
    }
}

// MARK: - Panneau d'état

struct StatePanel: View {
    @EnvironmentObject var model: Model
    @ObservedObject var navigation: Navigation
    /// Fenêtre basse : tout se resserre pour rester visible sans défiler
    var compact = false

    private var look: StateLook { model.look }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    top
                    Text(look.title)
                        .font(.system(size: compact ? 38 : 46, weight: .bold)).tracking(-1.4)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .padding(.top, compact ? 8 : 18)
                        .accessibilityAddTraits(.isHeader)
                    sentences.padding(.top, compact ? 2 : 6)
                    address.padding(.top, compact ? 6 : 10)
                    Spacer(minLength: compact ? 8 : 16)
                    VStack(alignment: .leading, spacing: compact ? 9 : 14) {
                        next
                        rule
                        target
                        mode
                        actions
                    }
                }
                .padding(compact ? 20 : 26)
                .frame(minHeight: proxy.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never)
        }
        .foregroundStyle(look.ink)
        .background(look.fill)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.22), radius: 18, y: 8)
        .animation(.easeOut(duration: 0.25), value: look)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("État du VPN")
    }

    private var rule: some View { Rectangle().fill(look.rule).frame(height: 1) }

    // MARK: État

    private var top: some View {
        HStack(alignment: .top) {
            ShieldMark(look: look, height: compact ? 50 : 64)
            Spacer()
            BigSwitch(isOn: model.installed && model.paused == nil, look: look) {
                if !model.installed { connect() } else if model.paused != nil { model.changeNow() } else { model.stop() }
            }
            .disabled(model.busy || (!model.installed && !model.canApply))
            .help(!model.installed ? (model.canStart ? String(localized: "Démarrer le VPN") : model.startHint)
                  : model.paused != nil ? String(localized: "Terminer la pause et relancer le VPN (⌘R)")
                  : String(localized: "Couper le VPN"))
        }
    }

    @ViewBuilder private var sentences: some View {
        VStack(alignment: .leading, spacing: 2) {
            if look == .waiting {
                Text("Aucun serveur ne répond pour l'instant.")
                Text("La connexion reprendra toute seule.")
            } else if look.working {
                Text(look == .connecting ? "Le VPN se met en place." : "Encore un instant.")
            } else if let ip = model.ip, model.located {
                Text(ip.country == nil && ip.city == nil ? String(localized: "Votre position n'est pas connue.")
                     : String(localized: "Les sites vous voient \(sitesPlace(ip))."))
                if look != .connected {
                    Text("C'est votre vraie position.")
                } else if ip.ip == UserDefaults.standard.string(forKey: "homeIP") {
                    Text("Attention : c'est encore votre vraie adresse.").fontWeight(.semibold)
                } else {
                    Text("Votre vraie position est cachée.")
                }
            } else {
                Text(model.ipError ? "Position inconnue pour l'instant." : "Localisation…")
            }
            if look == .paused {
                Text(verbatim: pauseWarning).font(.system(size: 13, weight: .medium)).padding(.top, 4)
            }
        }
        .font(.system(size: compact ? 16 : 18))
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Le pays avec le VPN, la ville sans lui : c'est la vôtre, vous la reconnaissez
    private func sitesPlace(_ ip: IPInfo) -> String {
        if look != .connected, let city = ip.city, !city.isEmpty { return String(localized: "lieu.ville", defaultValue: "à \(city)") }
        return ip.country.map(placePhrase) ?? String(localized: "lieu.ville", defaultValue: "à \(ip.city ?? "")")
    }

    private var pauseWarning: String {
        let warning = model.applied?.killSwitch ?? true
            ? String(localized: "Votre vraie adresse est visible, et le blocage hors VPN est levé.")
            : String(localized: "Votre vraie adresse est visible.")
        return [warning, model.resumeText.map { $0 + "." }].compactMap { $0 }.joined(separator: " ")
    }

    private var address: some View {
        HStack(spacing: 8) {
            if let ip = model.ip, model.located {
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(ip.ip, forType: .string)
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: ip.ip).monospacedDigit()
                        Image(systemName: "doc.on.doc").font(.system(size: 11))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .fixedSize()
                .help("Copier l'adresse IP")
                .accessibilityLabel("Copier l'adresse IP")
                if model.sameIP {
                    Label("Inchangée", systemImage: "equal.circle.fill").fontWeight(.semibold)
                        .help("Ce serveur sort avec la même adresse IP que le précédent : le changement n'a pas changé l'adresse")
                } else if let org = ip.org.map(operatorName), !org.isEmpty {
                    Text(verbatim: org).lineLimit(1).truncationMode(.tail).help(ip.org ?? "")
                }
            } else {
                Text(model.ipError ? "Adresse IP indisponible" : "Recherche de l'adresse IP…")
            }
            if let uplink = model.uplink {
                Spacer(minLength: 0)
                Image(systemName: uplink.symbol)
                    .help("Connexion utilisée par le VPN : \(uplink.title)")
                    .accessibilityLabel("Connexion utilisée par le VPN : \(uplink.title)")
            }
        }
        .font(.system(size: 14))
    }

    /// « AS64500 Exemple Hosting » : le numéro n'aide personne
    private func operatorName(_ org: String) -> String {
        org.replacingOccurrences(of: #"^AS\d+\s+"#, with: "", options: .regularExpression)
    }

    // MARK: Prochain serveur

    @ViewBuilder private var next: some View {
        if look.working {
            EmptyView()
        } else if look == .paused, let pause = model.paused, pause.end > Date() {
            rule
            Countdown(live: model.live, end: pause.end, title: "Reprise dans",
                      event: "Reprise du VPN", help: "Temps avant la reprise du VPN")
        } else if model.installed, !model.singleRunning, model.paused == nil {
            rule
            HStack(spacing: 10) {
                if let reason = model.holdReason {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Prochain serveur").font(.system(size: 14))
                        Text("reporté : \(reason.text)").font(.system(size: 14, weight: .semibold)).lineLimit(2)
                    }
                    Spacer(minLength: 4)
                } else if let last = model.lastChange {
                    Countdown(live: model.live, end: model.nextChange ?? last.addingTimeInterval(model.interval))
                } else {
                    Spacer(minLength: 0)
                }
                Menu { KeepChoices(model: model) } label: {
                    Image(systemName: model.keepUntil == nil ? "pin" : "pin.fill")
                        .pillLabel(ink: look.ink, border: look.rule)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .disabled(!model.canKeep && model.keepUntil == nil)
                .help("Rester sur ce serveur un moment ; la rotation reprend toute seule")
                .accessibilityLabel("Garder ce serveur")
            }
        }
    }

    // MARK: Serveur

    private var chosen: Server? { model.library.single ? model.library.selected.first : nil }

    private var target: some View {
        let name = model.tunnelName ?? chosen?.name
        let code = name.flatMap(countryCode)
        let count = model.library.selected.count
        return HStack(spacing: 12) {
            CountryIcon(code: code ?? model.library.selected.first.flatMap { countryCode(in: $0.name) },
                        size: 36, color: look.ink)
            VStack(alignment: .leading, spacing: 1) {
                Text(name == nil ? (count == 0 ? String(localized: "Aucun serveur choisi")
                                    : String(localized: "\(count) serveurs"))
                     : code.map(countryName) ?? name ?? "")
                    .font(.system(size: 17, weight: .bold))
                if let detail = targetDetail(name) { Text(verbatim: detail).font(.system(size: 13)) }
            }
            .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            choose
        }
    }

    private func targetDetail(_ name: String?) -> String? {
        guard let name else {
            let countries = model.library.selected.compactMap { countryCode(in: $0.name).map(countryName) }
            var seen = Set<String>()
            let list = countries.filter { seen.insert($0).inserted }
            return list.isEmpty ? nil : list.count < 3 ? list.joined(separator: ", ") : String(localized: "dans \(list.count) pays")
        }
        let server = model.connectedServer ?? chosen?.id
        guard let server, case .time(let time)? = model.latencies[server] else { return name }
        return "\(Int(time.rounded())) ms · \(name)"
    }

    /// Serveur unique : le changer. Rotation en marche : aller sur l'un des siens. Sinon : la liste
    @ViewBuilder private var choose: some View {
        if model.library.single, !model.library.servers.isEmpty {
            Menu { singleChoices } label: { chooseLabel }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .disabled(model.busy)
                .help("Choisir le serveur")
        } else if model.installed, !model.pending, !model.activeNames.isEmpty {
            Menu { jumpChoices } label: { chooseLabel }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .disabled(model.busy)
                .help("Choisir le prochain serveur")
        } else {
            Button { navigation.page = .servers } label: { chooseLabel }
                .buttonStyle(.plain).fixedSize()
                .help("Choisir les serveurs de la rotation")
        }
    }

    private var chooseLabel: some View { Text("Choisir").pillLabel(ink: look.ink, border: look.rule) }

    private var singleChoices: some View {
        FavoritesFirst(items: model.library.servers, id: \.id, favorite: \.favorite) { server in
            Button {
                if model.installed { model.connectOnly(server) } else { model.library.singleServer = server.id }
            } label: {
                Text(verbatim: [countryCode(in: server.name).map(flag), server.name].compactMap { $0 }.joined(separator: " "))
            }
            .disabled(model.installed ? !model.hasWireGuard || (model.singleRunning && server.id == model.connectedServer)
                      : server.id == chosen?.id)
        }
    }

    private var jumpChoices: some View {
        FavoritesFirst(items: model.activeNames.keys.sorted(), id: \.self,
                       favorite: { model.isFavorite(installed: $0) }) { id in
            Button { model.changeNow(id) } label: {
                let name = model.activeNames[id] ?? id
                Text(verbatim: [countryCode(in: name).map(flag), name].compactMap { $0 }.joined(separator: " "))
            }
            .disabled(id == model.currentID)
        }
    }

    // MARK: Rester ou tourner

    private var mode: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                modeButton("Rester ici", single: true)
                modeButton("Tourner", single: false)
            }
            .overlay(Capsule().strokeBorder(look.rule, lineWidth: 1.5))
            .disabled(model.busy)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Mode")
            Text(model.library.single ? String(localized: "Le même serveur jusqu'à ce que vous changiez.")
                 : model.enabledCount == 0 ? String(localized: "Un autre serveur toutes les \(model.library.minutes) min.")
                 : String(localized: "Un autre serveur toutes les \(model.library.minutes) min, parmi \(model.enabledCount)."))
                .font(.system(size: 12.5))
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modeButton(_ title: LocalizedStringKey, single: Bool) -> some View {
        let active = model.library.single == single
        return Button { if !active { model.setSingle(single) } } label: {
            Text(title).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(active ? look.inverse : look.ink)
                .frame(maxWidth: .infinity).frame(height: 36)
                .background(active ? look.ink : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: Actions

    private func connect() {
        if model.canApply { model.apply() }
    }

    @ViewBuilder private var actions: some View {
        let main = PillStyle(fill: look.ink, ink: look.inverse, height: compact ? 48 : 56, size: 17)
        let second = PillStyle(ink: look.ink, border: look.rule, height: compact ? 38 : 44)
        if look.working {
            Button {} label: {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small).environment(\.colorScheme, .light)
                    Text(look.title)
                }
            }
            .buttonStyle(main).disabled(true)
        } else if model.installed {
            Button { model.changeNow() } label: {
                Text(model.paused != nil ? "Reprendre" : model.singleRunning ? "Reconnecter" : "Changer de serveur")
            }
            .buttonStyle(main)
            .keyboardShortcut("r")
            .disabled(model.busy)
            .help(model.paused != nil ? "Terminer la pause et relancer le VPN (⌘R)"
                  : model.singleRunning ? "Couper puis relancer la connexion à ce serveur (⌘R)"
                  : "Changer de serveur maintenant (⌘R)")
            HStack(spacing: 10) {
                if model.paused == nil {
                    Menu { PauseChoices(model: model) } label: {
                        Text("Pause").pillLabel(ink: look.ink, border: look.rule, height: second.height, size: 15, wide: true)
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .disabled(!model.canPause)
                    .help(model.canPause ? "Couper le VPN un moment ; il reprend tout seul"
                          : "Appliquez d'abord la mise à jour pour pouvoir mettre le VPN en pause")
                }
                Button("Arrêter le VPN") { model.stop() }
                    .buttonStyle(second).disabled(model.busy).help("Couper le VPN")
            }
        } else if model.canStart || (model.library.single && !model.library.servers.isEmpty) {
            Button("Connecter le VPN", action: connect)
                .buttonStyle(main)
                .disabled(!model.canApply)
                .help(model.canStart ? String(localized: "Démarrer le VPN") : model.startHint)
            Text("Quittez d'abord toute autre application VPN.").font(.system(size: 12.5))
        } else {
            Button("Ajouter des serveurs") { navigation.page = .servers }.buttonStyle(main)
            Text(model.library.single ? "Ajoutez un serveur pour démarrer le VPN."
                 : "Cochez au moins 2 serveurs pour démarrer la rotation.")
                .font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Redessiné par le même signal que les débits : une seule mise en page par seconde
struct Countdown: View {
    @ObservedObject var live: Live
    let end: Date
    var title: LocalizedStringKey = "Prochain serveur dans"
    var event: LocalizedStringKey = "Prochain changement"
    var help: LocalizedStringKey = "Temps avant le prochain changement de serveur"

    var body: some View {
        let seconds = Int(max(0, end.timeIntervalSinceNow))
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 14))
            Spacer(minLength: 4)
            Text(verbatim: seconds >= 3600
                 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                 : String(format: "%d:%02d", seconds / 60, seconds % 60))
                .font(.system(size: 26, weight: .bold)).monospacedDigit()
        }
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(event) + Text(" dans \(seconds / 60) minutes et \(seconds % 60) secondes"))
        .help(help)
    }
}
