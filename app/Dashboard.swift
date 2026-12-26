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
    /// Panneau des serveurs ouvert : la carte montre leurs pays
    var serversOpen = false
    @ObservedObject var preview: MapPreview

    private var coordinate: CLLocationCoordinate2D? { CLLocationCoordinate2D(model.ip?.loc) }

    /// Faux le temps que l'adresse du nouveau serveur soit relevée
    private var located: Bool { model.ipChange == model.session }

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
            : link.map { [MapLine(id: "home", points: $0, color: VPNState.connected.color, width: 3, dash: [2, 8])] } ?? []
        let canRecenter = serversOpen || showCircuit || coordinate != nil
        return WorldMap(controller: map, highlight: connectedCountry, preview: preview.country, lines: lines,
                        heat: serversOpen || showCircuit ? [:] : heat,
                        heatTime: serversOpen || showCircuit ? [:] : model.countryWeek.filter { $0.value > 0 },
                        recenter: canRecenter ? recenter : nil) { project in
            if serversOpen {
                ForEach(serverCountries, id: \.self) { code in
                    if let point = countryCoordinate(code) {
                        ServerDot(hovered: preview.country == code).mapMarker(at: point, project)
                    }
                }
            }
            if showCircuit && !serversOpen {
                circuitMap.markers(project)
            } else {
                if let home { HomeDot().mapMarker(at: home, project) }
                if let coordinate {
                    MapPin(state: model.state, locating: !located, title: pinTitle, detail: pinDetail)
                        .mapMarker(at: coordinate, project, bottom: true)
                }
            }
        }
        // Carte sombre et sobre, où le pays surligné ressort ; les cartes posées
        // dessus gardent l'apparence du système
        .environment(\.colorScheme, .dark)
        // Les cartes réservent leur place : le repère reste centré dans la zone libre
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !serversOpen { bottomBar }
        }
        .safeAreaInset(edge: .leading, spacing: 0) { Color.clear.frame(width: leading) }
        .onChange(of: cameraKey, initial: true) {
            // Pas de mouvement tant que la nouvelle position n'est pas connue
            if showCircuit || located || serversOpen { recenter() }
        }
        // Une nouvelle rotation renumérote les passages
        .onChange(of: model.circuit.first?.start) { selection.value = nil }
    }

    private var bottomBar: some View {
            VStack(alignment: .trailing, spacing: 8) {
                HStack {
                    Picker("Vue de la carte", selection: $showCircuit) {
                        Label("Position", systemImage: "mappin.and.ellipse").tag(false)
                        Label("Circuit", systemImage: "point.topleft.down.to.point.bottomright.curvepath").tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .padding(4)
                    .glassPanel(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Spacer()
                    if !showCircuit { heatLegend }
                    LeakBadge()
                }
                if showCircuit {
                    CircuitCard(circuit: circuit, running: model.installed, current: model.currentName,
                                selection: $selection.value)
                } else {
                    TrafficCard(live: model.live, compact: model.state != .connected)
                }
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
            .glassPanel(RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        let code = model.ip?.country ?? ""
        let city = model.ip?.city ?? String(localized: "Position")
        return code.count == 2 ? "\(flag(code)) \(city)" : city
    }

    private var pinDetail: String {
        if !located { return String(localized: "Localisation…") }
        return switch model.state {
        case .connected: String(localized: "Serveur VPN")
        // Un tunnel partiel laisse passer une partie du trafic : on ne sait pas par où
        case .waiting: String(localized: "VPN en attente")
        case .paused: String(localized: "Vous · VPN en pause")
        case .noTunnel, .off: String(localized: "Vous · sans VPN")
        }
    }

    /// Change quand la vue doit être recadrée
    private var cameraKey: String {
        if serversOpen { return "servers|" + serverCountries.joined(separator: ",") }
        if showCircuit {
            let places = circuit.stops.map { "\($0.name)@\($0.coordinate.latitude),\($0.coordinate.longitude)" }
            return "circuit|\(selection.value ?? 0)|\(model.homeLocation ?? "")|" + places.joined(separator: "|")
        }
        guard located, let loc = model.ip?.loc else { return "" }
        return loc + (home == nil ? "" : "|" + (model.homeLocation ?? ""))
    }

    private func recenter() {
        let chosen = selection.value.flatMap { id in model.circuit.first { $0.id == id }?.name }
        let target = serversOpen ? serversRegion
            : showCircuit ? circuit.region(highlighting: chosen)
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

/// Redessiné par le même signal que les débits : une seule mise en page par seconde
struct Countdown: View {
    @ObservedObject var live: Live
    let since: Date
    let interval: TimeInterval
    var event: LocalizedStringKey = "Prochain changement"
    var help: LocalizedStringKey = "Temps avant le prochain changement de serveur"

    var body: some View {
        let left = max(0, since.addingTimeInterval(interval).timeIntervalSinceNow)
        let seconds = Int(left)
        return ZStack {
            Circle().stroke(.primary.opacity(0.1), lineWidth: 6)
            Circle().trim(from: 0, to: min(1, left / max(1, interval)))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(seconds >= 3600
                     ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                     : String(format: "%d:%02d", seconds / 60, seconds % 60))
                    .font(.system(size: seconds >= 3600 ? 14 : 18, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                Text("restant").font(.caption2).foregroundStyle(.secondary)
            }
        }
        .frame(width: 80, height: 80)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(event) + Text(" dans \(seconds / 60) minutes et \(seconds % 60) secondes"))
        .help(help)
    }
}
