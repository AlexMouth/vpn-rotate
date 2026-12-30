import SwiftUI
import CoreLocation

struct DashboardView: View {
    @EnvironmentObject var model: Model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var map = WorldMapController()
    @StateObject private var selection = Box<Int?>(nil)
    @AppStorage("showCircuit") private var showCircuit = false
    /// Largeur occupée à gauche par les panneaux : la carte se centre à droite
    var leading: CGFloat = 0
    /// Hauteur du bandeau, posé sur la carte
    var top: CGFloat = 0
    /// Fenêtre étroite : les favoris se resserrent
    var narrow = false
    @ObservedObject var navigation: Navigation
    @ObservedObject var preview: MapPreview

    private var coordinate: CLLocationCoordinate2D? { CLLocationCoordinate2D(model.ip?.loc) }

    /// Faux le temps que l'adresse du nouveau serveur soit relevée
    private var located: Bool { model.located }

    /// Position hors VPN, montrée seulement quand le serveur est ailleurs
    private var home: CLLocationCoordinate2D? {
        guard model.state == .connected, located, let coordinate,
              let home = CLLocationCoordinate2D(model.homeLocation),
              CLLocation(latitude: home.latitude, longitude: home.longitude)
                .distance(from: CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)) > 50_000
        else { return nil }
        return home
    }

    private var circuit: Circuit { model.circuitMap }

    /// Serveur du passage choisi, sinon celui qui est connecté
    private var highlighted: String? {
        selection.value.flatMap { id in model.circuit.first { $0.id == id }?.name } ?? model.currentName
    }

    /// Pays de sortie du serveur connecté : celui de l'adresse relevée, sinon celui du nom
    private var connectedCountry: String? {
        guard model.state == .connected else { return nil }
        let named = model.currentName.flatMap(countryCode)
        return (located ? model.ip?.country?.uppercased() : nil) ?? named
    }

    var body: some View {
        let circuit = circuit
        let circuitMap = CircuitMap(circuit: circuit, highlighted: highlighted, current: model.currentName) { place in
            // Plusieurs clics sur un même repère font défiler ses passages
            let numbers = place.numbers
            let next = selection.value.flatMap { numbers.firstIndex(of: $0) }.map { $0 - 1 }
            selection.value = numbers[next.map { $0 < 0 ? numbers.count - 1 : $0 } ?? numbers.count - 1]
        }
        let home = home, coordinate = coordinate
        let link = home.flatMap { home in coordinate.map { [home, $0] } }
        let lines = showCircuit ? circuitMap.lines
            : link.map { [MapLine(id: "home", points: $0, color: Theme.connectedLine, width: 3, dash: [2, 8])] } ?? []
        let canRecenter = showCircuit || coordinate != nil
        return WorldMap(controller: map, highlight: connectedCountry, preview: preview.country, lines: lines,
                        heat: showCircuit ? [:] : heat,
                        heatTime: showCircuit ? [:] : model.countryWeek.filter { $0.value > 0 },
                        recenter: canRecenter ? recenter : nil) { project in
            if showCircuit {
                circuitMap.markers(project)
            } else {
                if let home { HomeDot().mapMarker(at: home, project) }
                if let coordinate {
                    MapPin(look: model.look, locating: !located, title: pinTitle, detail: pinDetail)
                        .mapMarker(at: coordinate, project)
                }
            }
        }
        // Les cartes réservent leur place : le repère reste centré dans la zone libre
        .safeAreaInset(edge: .bottom, spacing: 0) {
            bottomBar
        }
        .safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: top) }
        .safeAreaInset(edge: .leading, spacing: 0) { Color.clear.frame(width: leading) }
        .onChange(of: cameraKey, initial: true) {
            // Pas de mouvement tant que la nouvelle position n'est pas connue
            if showCircuit || located { recenter() }
        }
        // Une nouvelle rotation renumérote les passages
        .onChange(of: model.circuit.first?.start) { selection.value = nil }
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Picker("Vue de la carte", selection: $showCircuit) {
                    Label("Position", systemImage: "mappin.and.ellipse").tag(false)
                    Label("Circuit", systemImage: "point.topleft.down.to.point.bottomright.curvepath").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .padding(4)
                .surfaceCard(10)
                Spacer(minLength: 0)
                if !showCircuit { heatLegend }
            }
            if showCircuit {
                CircuitCard(circuit: circuit, running: model.installed, current: model.currentName,
                            selection: $selection.value)
            } else {
                FavoritesRow(navigation: navigation, narrow: narrow)
            }
            ChecksLine(live: model.live)
        }
        .padding(14)
    }

    /// Teinte de chaque pays, de 0 à 1 : la racine adoucit l'écart avec le pays le plus utilisé
    private var heat: [String: Double] {
        let week = model.countryWeek
        guard let top = week.values.max(), top > 0 else { return [:] }
        return week.mapValues { ($0 / top).squareRoot() }
    }

    /// Les pays où le VPN est le plus passé cette semaine
    @ViewBuilder private var heatLegend: some View {
        let top = model.countryWeek.filter { $0.value >= 60 }.sorted { $0.value > $1.value }.prefix(3)
        if !top.isEmpty {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3).fill(heatColor.opacity(heatOpacity(0.5)))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(heatColor, lineWidth: 1))
                    .frame(width: 12, height: 12)
                ForEach(Array(top), id: \.key) { code, seconds in
                    Text(verbatim: "\(flag(code)) \(hoursText(seconds))")
                        .help(countryName(code))
                }
            }
            .font(.caption.monospacedDigit())
            .padding(.horizontal, 10).padding(.vertical, 7)
            .surfaceCard(10)
            .help(Text("Temps passé dans chaque pays ces 7 derniers jours"))
        }
    }

    private func hoursText(_ seconds: Double) -> String { timeSpentText(seconds) }

    /// Pays des serveurs de la liste, chacun une fois
    private var serverCountries: [String] {
        var seen = Set<String>()
        return model.library.servers.compactMap { countryCode(in: $0.name) }.filter { seen.insert($0).inserted }
    }

    /// Cadre tous les pays des serveurs
    private var serversRegion: MapRegion? {
        let points = serverCountries.compactMap(countryCoordinate)
        guard let south = points.map(\.latitude).min(), let north = points.map(\.latitude).max()
        else { return nil }
        // Le monde fait le tour : on coupe là où l'écart entre deux pays est le plus grand
        // (souvent le Pacifique), pour garder la zone la plus étroite
        let longitudes = points.map(\.longitude).sorted()
        var west = longitudes[0], span = longitudes[longitudes.count - 1] - longitudes[0]
        for i in 1..<max(1, longitudes.count) where 360 - (longitudes[i] - longitudes[i - 1]) < span {
            span = 360 - (longitudes[i] - longitudes[i - 1])
            west = longitudes[i]
        }
        var center = west + span / 2
        if center > 180 { center -= 360 }
        return MapRegion(
            center: CLLocationCoordinate2D(latitude: max(-65, min(65, (south + north) / 2)),
                                           longitude: center),
            // Marge fixe en plus : les pays du bord ne collent pas au panneau
            latitudeDelta: min(130, max(24, (north - south) * 1.5 + 16)),
            longitudeDelta: min(340, max(36, span * 1.3 + 24)))
    }

    // MARK: Carte

    private var pinTitle: String {
        let city = model.ip?.city ?? String(localized: "Position")
        guard located else { return String(localized: "Position") }
        if model.state == .connected { return model.ip?.country.map(countryName) ?? city }
        return String(localized: "Vous, à \(city)")
    }

    private var pinDetail: String {
        if !located { return String(localized: "Localisation…") }
        return switch model.state {
        case .connected: model.ip?.city ?? String(localized: "Serveur VPN")
        // Un tunnel partiel laisse passer une partie du trafic : on ne sait pas par où
        case .waiting: String(localized: "VPN en attente")
        case .paused: String(localized: "VPN en pause")
        case .noTunnel, .off: String(localized: "Sans VPN")
        }
    }

    /// Change quand la vue doit être recadrée
    private var cameraKey: String {
        if showCircuit {
            let places = circuit.stops.map { "\($0.name)@\($0.coordinate.latitude),\($0.coordinate.longitude)" }
            return "circuit|\(selection.value ?? 0)|\(model.homeLocation ?? "")|" + places.joined(separator: "|")
        }
        guard located, let loc = model.ip?.loc else { return "" }
        return loc + (home == nil ? "" : "|" + (model.homeLocation ?? ""))
    }

    private func recenter() {
        let chosen = selection.value.flatMap { id in model.circuit.first { $0.id == id }?.name }
        let target = showCircuit ? circuit.region(highlighting: chosen)
            : coordinate.map { MapRegion(showing: $0, and: home) }
        guard let target else { return }
        map.show(target, animated: !reduceMotion)
    }

}

/// Pays où se trouve au moins un serveur de la liste
struct ServerDot: View {
    let hovered: Bool

    var body: some View {
        Circle()
            .fill(hovered ? Color.accentColor : .white)
            .frame(width: hovered ? 14 : 9, height: hovered ? 14 : 9)
            .overlay(Circle().strokeBorder(.black.opacity(0.35), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.4), radius: 3)
            .animation(.snappy(duration: 0.2), value: hovered)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

// MARK: - Favoris

/// Quatre serveurs en un clic
struct FavoritesRow: View {
    @EnvironmentObject var model: Model
    @ObservedObject var navigation: Navigation
    var narrow = false

    var body: some View {
        let servers = model.library.servers.filter(\.favorite).prefix(4)
        if servers.isEmpty {
            Button { navigation.page = .servers } label: {
                HStack(spacing: 10) {
                    Image(systemName: "star").foregroundStyle(Theme.accent)
                    Text("Vos serveurs favoris apparaîtront ici.")
                    Spacer(minLength: 4)
                    Text("Voir les serveurs").fontWeight(.semibold).foregroundStyle(Theme.accent)
                }
                .font(.system(size: 13)).lineLimit(1)
                .padding(.horizontal, 16).frame(height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .surfaceCard(16)
        } else {
            HStack(spacing: narrow ? 8 : 10) {
                ForEach(Array(servers)) { card($0) }
            }
        }
    }

    private func card(_ server: Server) -> some View {
        let code = countryCode(in: server.name)
        let connected = model.connectedServer == server.id
        return Button { model.go(to: server) } label: {
            HStack(spacing: narrow ? 6 : 9) {
                CountryIcon(code: code, size: narrow ? 18 : 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(code.map(countryName) ?? server.name).font(.system(size: narrow ? 13 : 14, weight: .bold))
                        .minimumScaleFactor(0.7)
                    Text(verbatim: detail(server)).font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, narrow ? 8 : 11)
            .frame(maxWidth: .infinity).frame(height: 60)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .surfaceCard(16)
        .overlay { if connected { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.connectedMap, lineWidth: 2) } }
        .allowsHitTesting(!connected)
        .disabled(model.busy || !model.hasWireGuard)
        .help(connected ? String(localized: "Connecté") : model.goHint(server))
    }

    private func detail(_ server: Server) -> String {
        if case .time(let time)? = model.latencies[server.id] { return "\(Int(time.rounded())) ms" }
        return server.name
    }
}

extension Model {
    /// Rang installé du serveur, seulement si la rotation en marche est celle de la liste
    func rotationID(_ server: Server) -> String? {
        guard installed, !pending, !library.single,
              let index = library.selected.firstIndex(where: { $0.id == server.id }) else { return nil }
        return String(format: "vpn%02d", index + 1)
    }

    /// Un clic sur un serveur : la rotation y passe s'il en fait partie, sinon on y reste
    func go(to server: Server) {
        if let id = rotationID(server) { changeNow(id) } else { connectOnly(server) }
    }

    func goHint(_ server: Server) -> String {
        rotationID(server) != nil ? String(localized: "Aller sur ce serveur jusqu'au prochain changement")
            : String(localized: "Se connecter et rester sur ce serveur")
    }
}

// MARK: - Vérifications

/// Ce qui a vraiment été vérifié, à quelle heure, et les débits. Jamais un ancien résultat
struct ChecksLine: View {
    @EnvironmentObject var model: Model
    @ObservedObject var live: Live
    @StateObject private var speeds = Box(false)

    private var report: LeakReport? { model.freshLeakReport }

    var body: some View {
        // Fenêtre étroite : le bouton des vérifications et les débits suffisent
        ViewThatFits(in: .horizontal) {
            line(full: true, names: true)
            line(full: true, names: false)
            line(full: false, names: true)
            line(full: false, names: false)
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, minHeight: 48)
        .surfaceCard(16)
        // Hors du choix de largeur, qui garde plusieurs copies de la ligne
        .popover(isPresented: $speeds.value, arrowEdge: .top) {
            TrafficCard(live: live).environmentObject(model).frame(width: 520).padding(6)
        }
    }

    private func line(full: Bool, names: Bool) -> some View {
        HStack(spacing: 14) {
            if model.look == .connected {
                if full, let report { ForEach(checks(report), id: \.text) { check($0) } }
                LeakBadge(alone: !full)
            } else {
                exposure(full: names)
            }
            Spacer(minLength: 0)
            rates(names: names)
        }
    }

    private func check(_ item: (text: String, ok: Bool?)) -> some View {
        HStack(spacing: 5) {
            Image(systemName: item.ok == true ? "checkmark" : item.ok == false ? "exclamationmark.triangle.fill" : "minus")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(item.ok == true ? Theme.connectedLine : item.ok == false ? Theme.warm : Theme.dim)
            Text(verbatim: item.text)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private func checks(_ report: LeakReport) -> [(text: String, ok: Bool?)] {
        let named = [(String(localized: "Adresse publique"), String(localized: "Adresse cachée")),
                     (String(localized: "Serveurs DNS"), String(localized: "DNS dans le tunnel")),
                     (String(localized: "Blocage hors VPN"), String(localized: "Blocage actif"))]
        return named.compactMap { title, good in
            report.items.first { $0.title == title }.map { ($0.ok == true ? good : title, $0.ok) }
        }
    }

    @ViewBuilder private func exposure(full: Bool) -> some View {
        if full, let since = model.stoppedSince {
            Text("Depuis \(since.formatted(date: Calendar.current.isDateInToday(since) ? .omitted : .abbreviated, time: .shortened))")
                .foregroundStyle(Theme.dim).fixedSize()
        }
        if model.exposed {
            Label("Votre adresse est visible", systemImage: "eye.fill")
                .fontWeight(.semibold).foregroundStyle(Theme.warm).fixedSize()
        } else {
            Text(verbatim: model.look.title).foregroundStyle(Theme.dim)
        }
    }

    private func rates(names: Bool) -> some View {
        Button { speeds.value.toggle() } label: {
            HStack(spacing: 14) {
                rate("Reçu", names ? nil : "arrow.down", live.samples.last?.down ?? 0)
                rate("Envoyé", names ? nil : "arrow.up", live.samples.last?.up ?? 0)
                Image(systemName: "chart.xyaxis.line").foregroundStyle(Theme.accent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("Voir le débit de la dernière minute et les données échangées")
    }

    private func rate(_ title: LocalizedStringKey, _ symbol: String?, _ value: Double) -> some View {
        let parts = speedParts(value)
        return HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).foregroundStyle(Theme.dim).accessibilityLabel(Text(title)) }
            else { Text(title).foregroundStyle(Theme.dim) }
            Text(verbatim: "\(parts.value) \(parts.unit)").fontWeight(.semibold).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

extension Model {
    /// Le dernier résultat ne vaut que pour la connexion actuelle
    var freshLeakReport: LeakReport? {
        guard let report = leakReport else { return nil }
        if let session, report.date < session { return nil }
        return report
    }

    /// Début de la pause ou de l'arrêt, seulement s'il est connu
    var stoppedSince: Date? {
        if let paused { return paused.start }
        guard !installed else { return nil }
        // La dernière ligne du journal dit l'heure, si c'est bien celle d'un arrêt
        guard let last = events.last, ["VPN arrêté", "ÉCHEC : aucun serveur joignable, VPN coupé"].contains(last.entry.message)
        else { return nil }
        return last.entry.moment
    }
}
