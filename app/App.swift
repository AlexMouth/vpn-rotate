import SwiftUI
import CoreLocation
import Charts
import Combine
import ServiceManagement
import UniformTypeIdentifiers

/// Remplace @State, dont la macro n'est pas fournie sans Xcode complet
final class Box<Value>: ObservableObject {
    @Published var value: Value
    init(_ value: Value) { self.value = value }
}

// MARK: - Outils d'affichage

/// Créée une seule fois : l'affichage la demande chaque seconde
/// Langue de l'app (français, ou celle du système si l'app est en anglais) pour les dates et les nombres
let french = Bundle.main.preferredLocalizations.first == "fr" ? Locale(identifier: "fr_FR") : Locale.current

func speedParts(_ bytesPerSecond: Double) -> (value: String, unit: String) {
    let bits = bytesPerSecond * 8
    if bits >= 1_000_000 { return (String(format: "%.1f", locale: french, bits / 1_000_000), "Mbit/s") }
    return (String(format: "%.0f", locale: french, bits / 1_000), "kbit/s")
}

/// Pays de sortie d'un serveur d'après son nom ("wg-FR-12", "US-FL#10"…)
func countryCode(in name: String) -> String? { route(in: name).exit }

func flag(_ code: String) -> String {
    String(String.UnicodeScalarView(code.uppercased().unicodeScalars.compactMap { UnicodeScalar(127397 + $0.value) }))
}

func countryName(_ code: String) -> String {
    french.localizedString(forRegionCode: code) ?? code
}

struct FlagBadge: View {
    let name: String?
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            Circle().fill(.quaternary)
            if let code = name.flatMap(countryCode) {
                Text(flag(code)).font(.system(size: size * 0.55))
            } else {
                Image(systemName: "globe").font(.system(size: size * 0.45)).foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Carte flottante posée sur la carte du monde
    func floatingCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(RoundedRectangle(cornerRadius: 16, style: .continuous), shadow: 14)
    }
}

// MARK: - État du VPN

/// Une couleur et un symbole par état, les mêmes partout dans l'application
enum VPNState {
    case connected, waiting, paused, noTunnel, off

    var color: Color {
        switch self {
        case .connected: .green
        case .waiting: .blue
        case .paused: .purple
        case .noTunnel: .red
        case .off: .orange
        }
    }

    var symbol: String {
        switch self {
        case .connected: "checkmark.shield.fill"
        case .waiting: "shield.lefthalf.filled"
        case .paused: "pause.circle.fill"
        case .noTunnel: "exclamationmark.shield.fill"
        case .off: "shield.slash.fill"
        }
    }

    /// Vraie adresse visible ou VPN en panne : l'icône de la barre des menus passe en couleur
    var exposed: Bool { self == .paused || self == .noTunnel || self == .off }

    var title: String {
        switch self {
        case .connected: String(localized: "Connecté")
        case .waiting: String(localized: "En attente de connexion")
        case .paused: String(localized: "VPN en pause")
        case .noTunnel: String(localized: "Aucun tunnel actif")
        case .off: String(localized: "VPN arrêté")
        }
    }
}

/// Pastille ronde : symbole blanc sur la couleur de l'état
struct StatusIcon: View {
    let state: VPNState
    var size: CGFloat = 28

    var body: some View {
        Image(systemName: state.symbol)
            .font(.system(size: size * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: size, height: size)
            .background(state.color.gradient, in: Circle())
            .accessibilityHidden(true)
    }
}

/// État résumé du VPN, partagé par la barre latérale et l'accueil
extension Model {
    var state: VPNState {
        currentID != nil ? .connected : waiting != nil ? .waiting
            : !installed ? .off : paused != nil ? .paused : .noTunnel
    }
    var canApply: Bool { !busy && hasWireGuard && canStart && (!installed || pending) }

    /// La reprise dépend du relevé chaque minute : il doit être installé et à jour
    var canPause: Bool { installed && !busy && statsEnabled && !scriptsOutdated }

    /// Heure de la reprise automatique (nil si le VPN n'est pas en pause)
    var resumeText: String? {
        guard let paused else { return nil }
        return paused.end > Date()
            ? String(localized: "Reprise vers \(paused.end.formatted(date: .omitted, time: .shortened))") : String(localized: "Reprise imminente")
    }
}

/// Durées proposées par les menus de pause
struct PauseChoices: View {
    @ObservedObject var model: Model

    var body: some View {
        Section(model.state == .paused ? "Nouvelle durée, à partir de maintenant"
                : "Votre vraie adresse sera visible") {
            Button("5 minutes") { model.pause(minutes: 5) }
            Button("15 minutes") { model.pause(minutes: 15) }
            Button("1 heure") { model.pause(minutes: 60) }
        }
    }
}

// MARK: - Carte

extension CLLocationCoordinate2D {
    /// "latitude,longitude", comme le renvoie le service d'adresse IP
    init?(_ text: String?) {
        let parts = text?.split(separator: ",").compactMap { Double($0) } ?? []
        guard parts.count == 2 else { return nil }
        self.init(latitude: parts[0], longitude: parts[1])
        guard CLLocationCoordinate2DIsValid(self) else { return nil }
    }
}

/// Repère de la position actuelle, avec une onde quand le VPN protège
struct MapPin: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let state: VPNState
    let locating: Bool
    let title: String
    let detail: String

    private var color: Color { locating ? .gray : state.color }

    var body: some View {
        VStack(spacing: 6) {
            VStack(spacing: 1) {
                Text(title).font(.callout.weight(.semibold))
                Text(detail).font(.caption2).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 5, y: 2)
            VStack(spacing: -3) {
                Image(systemName: locating ? "ellipsis" : state.symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 42, height: 42)
                    .background(color.gradient, in: Circle())
                    .overlay(Circle().strokeBorder(.white, lineWidth: 3))
                    .background { halo }
                    .zIndex(1)
                PinTip().fill(.white).frame(width: 14, height: 10)
            }
            .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail), \(state.title)")
    }

    @ViewBuilder private var halo: some View {
        Circle().fill(color.opacity(0.25)).scaleEffect(1.5)
        if state == .connected && !locating && !reduceMotion {
            // Rejouée à chaque nouveau serveur
            Pulse(color: color).id(title)
        }
    }
}

/// Trois ondes puis plus rien : une animation sans fin redessinerait la carte en permanence
private struct Pulse: View {
    let color: Color
    @StateObject private var expanded = Box(false)

    var body: some View {
        Circle().fill(color)
            .scaleEffect(expanded.value ? 2.2 : 1)
            .opacity(expanded.value ? 0 : 0.45)
            .onAppear {
                withAnimation(.easeOut(duration: 2.2).repeatCount(3, autoreverses: false)) { expanded.value = true }
            }
    }
}

struct PinTip: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Point de départ de la liaison avec le serveur
struct HomeDot: View {
    var body: some View {
        Image(systemName: "house.fill")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 24, height: 24)
            .background(Color.gray.gradient, in: Circle())
            .overlay(Circle().strokeBorder(.white, lineWidth: 2))
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
            .help("Votre position, relevée la dernière fois que le VPN était arrêté")
            .accessibilityLabel("Votre position")
    }
}

// MARK: - Accueil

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

// MARK: - Débits

/// Seule partie qui se redessine chaque seconde : la carte du monde n'est pas touchée
struct TrafficCard: View {
    @EnvironmentObject var model: Model
    @ObservedObject var live: Live
    /// VPN coupé : une seule ligne, sans graphique, pour laisser la place à la carte
    var compact = false

    var body: some View {
        if compact {
            HStack(spacing: 24) {
                rates(live.samples.last)
                Spacer()
                tunnelLabel
            }
            .floatingCard()
        } else {
            full
        }
    }

    private var full: some View {
        let last = live.samples.last
        let end = last?.id ?? 60
        return VStack(alignment: .leading, spacing: 10) {
            // Fenêtre étroite : les données de la connexion passent sous le débit
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 24) {
                    rates(last)
                    if let connection = live.connection {
                        Divider().frame(height: 44)
                        connectionTotals(connection)
                    }
                    Spacer()
                    tunnelLabel
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 24) {
                        rates(last)
                        Spacer()
                        tunnelLabel
                    }
                    if let connection = live.connection { connectionTotals(connection) }
                }
            }
            Chart {
                ForEach(live.samples) { sample in
                    AreaMark(x: .value("t", sample.id), y: .value("Mbit/s", sample.down * 8 / 1_000_000))
                        .foregroundStyle(.linearGradient(colors: [.blue.opacity(0.35), .blue.opacity(0.02)],
                                                         startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                }
                ForEach(live.samples) { sample in
                    LineMark(x: .value("t", sample.id), y: .value("Mbit/s", sample.down * 8 / 1_000_000),
                             series: .value("Sens", "Réception"))
                        .foregroundStyle(.blue)
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("t", sample.id), y: .value("Mbit/s", sample.up * 8 / 1_000_000),
                             series: .value("Sens", "Envoi"))
                        .foregroundStyle(.orange)
                        .interpolationMethod(.monotone)
                }
            }
            .chartXScale(domain: (end - 59) ... end)
            .chartXAxis(.hidden)
            .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) }
            .frame(height: 80)
            .accessibilityLabel("Débit des 60 dernières secondes, en mégabits par seconde")
            Text("60 dernières secondes · Mbit/s").font(.caption2).foregroundStyle(.secondary)
        }
        .floatingCard()
    }

    private func rates(_ last: Sample?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 24) {
            rate("Réception", "arrow.down", .blue, last?.down ?? 0)
            rate("Envoi", "arrow.up", .orange, last?.up ?? 0)
        }
    }

    private var tunnelLabel: some View {
        Label {
            Text(model.tunnelInterface.map { model.waiting == nil ? String(localized: "Tunnel \($0)") : String(localized: "Tunnel \($0) · en attente") }
                 ?? String(localized: "Hors tunnel")).foregroundStyle(.secondary)
        } icon: {
            Image(systemName: model.tunnelInterface == nil ? "lock.open.fill" : "lock.fill")
                .foregroundStyle((model.tunnelInterface == nil ? VPNState.off
                                  : model.waiting == nil ? .connected : .waiting).color)
        }
            .font(.caption).lineLimit(1)
            .help(model.tunnelInterface == nil ? "Débit du réseau local"
                  : "Débit mesuré sur la carte réseau, chiffrement du VPN compris")
    }

    /// Remis à zéro à chaque connexion à un serveur
    private func connectionTotals(_ connection: Connection) -> some View {
        let received = Int64(clamping: connection.received)
        let sent = Int64(clamping: connection.sent)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Depuis la connexion · \(duration(max(0, Date().timeIntervalSince(connection.start))))")
                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                amount("Réception", "arrow.down", .blue, received)
                amount("Envoi", "arrow.up", .orange, sent)
                amount("Total", "sum", .secondary, received + sent)
            }
        }
        .lineLimit(1)
        .help("Données utilisées depuis la connexion à \(model.currentName ?? "ce serveur")")
    }

    private func amount(_ title: LocalizedStringKey, _ symbol: String, _ color: Color, _ bytes: Int64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: symbol).font(.caption.weight(.semibold)).foregroundStyle(color)
            Text(dataSize(bytes)).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title) + Text(verbatim: " " + dataSize(bytes)))
    }

    private func rate(_ title: LocalizedStringKey, _ symbol: String, _ color: Color, _ value: Double) -> some View {
        let parts = speedParts(value)
        return VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(color)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(parts.value).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(parts.unit).font(.callout).foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 120, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Serveurs

struct ServersView: View {
    @EnvironmentObject var model: Model
    @StateObject private var dropping = Box(false)
    @StateObject private var removal = Box<Server?>(nil)
    @StateObject private var filter = Box(ServerGroup.all)
    /// Pays gardés pendant qu'un nom est modifié : la ligne ne doit pas changer de place
    @StateObject private var frozen = Box<[UUID: String]>([:])
    @FocusState private var editing: UUID?
    /// Noms gardés pendant qu'un nom est modifié, pour le tri par nom
    @StateObject private var frozenNames = Box<[UUID: String]>([:])
    /// Serveur dont on écrit le fournisseur
    @StateObject private var naming = Box<Server?>(nil)
    @StateObject private var providerText = Box("")
    /// Texte cherché dans la liste
    @StateObject private var search = Box("")
    @StateObject private var confirmTwins = Box(false)
    /// Serveurs de la liste en cours de création, et son nom
    @StateObject private var newList = Box<[UUID]?>(nil)
    @StateObject private var listName = Box("")
    @StateObject private var managingLists = Box(false)
    /// Ancien réglage, gardé tant que le regroupement n'a pas été choisi
    @AppStorage("groupByCountry") private var byCountry = false
    @AppStorage(ServerSort.key) private var sortValue = ServerSort.rotation.rawValue
    @AppStorage(ServerGrouping.key) private var groupingValue = -1
    /// Pays survolé, montré sur la carte
    @ObservedObject var preview: MapPreview
    let add: () -> Void
    let close: () -> Void

    var body: some View {
        Group {
            if model.library.servers.isEmpty {
                ContentUnavailableView {
                    Label("Aucun serveur", systemImage: "square.and.arrow.down")
                } description: {
                    Text("Glissez ici les fichiers WireGuard .conf de votre fournisseur VPN (ou une archive .zip), ou choisissez-les.")
                } actions: {
                    Button("Ajouter des fichiers .conf", action: add).buttonStyle(.borderedProminent)
                }
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            if dropping.value {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .overlay {
                        Label("Déposez pour ajouter", systemImage: "plus.circle.fill")
                            .font(.title2.weight(.semibold))
                            .padding(16).background(.regularMaterial, in: Capsule())
                    }
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.addFiles(urls.filter(\.isFileURL))
            return true
        } isTargeted: { dropping.value = $0 }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                // Place des boutons de la fenêtre, au-dessus de l'en-tête
                WindowDragArea().frame(height: 26)
                header.frame(height: 56)
                if model.library.servers.count > 1 { searchField }
                Divider()
            }
        }
        .modifier(ProviderPrompt(server: naming, text: providerText) { server, name in
            binding(server).wrappedValue.provider = name
        })
        .modifier(NewListPrompt(servers: newList, text: listName) { servers, name in
            if model.saveList(named: name, servers: servers),
               let list = model.serverLists.first(where: { $0.name.caseInsensitiveCompare(ServerList.clean(name)) == .orderedSame }) {
                filter.value = .list(list.id, list.name)
            }
        })
        .sheet(isPresented: $managingLists.value) { ServerListsSheet() }
        .confirmationDialog("Retirer « \(removal.value?.name ?? "") » ?",
                            isPresented: Binding(get: { removal.value != nil },
                                                 set: { if !$0 { removal.value = nil } }),
                            presenting: removal.value) { server in
            Button("Retirer", role: .destructive) { model.remove([server]) }
        } message: { _ in
            Text("La copie du fichier .conf gardée par l'application sera supprimée. Vous pourrez annuler pendant 5 minutes. Votre fichier d'origine n'est pas touché.")
        }
        .confirmationDialog("Retirer les serveurs en double ?", isPresented: $confirmTwins.value) {
            Button("Retirer \(model.duplicates.count) doublons", role: .destructive) { model.removeDuplicates() }
        } message: {
            Text("Un exemplaire de chaque serveur est gardé (le favori, sinon celui qui est dans la rotation). Vous pourrez annuler pendant 5 minutes. Vos fichiers d'origine ne sont pas touchés.")
        }
    }

    /// Recherche par nom, pays, type ou fournisseur
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Chercher : pays, type, fournisseur…", text: $search.value)
                .textFieldStyle(.plain)
                .onExitCommand { search.value = "" }
            if !search.value.isEmpty {
                Button { search.value = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).help("Effacer la recherche")
                .accessibilityLabel("Effacer la recherche")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 16).padding(.bottom, 10)
    }

    /// Chaque mot cherché doit se retrouver dans le nom, le pays, le type ou le fournisseur
    private func matches(_ server: Server, _ words: [String]) -> Bool {
        guard !words.isEmpty else { return true }
        let codes = [route(in: server.name).entry, route(in: server.name).exit].compactMap { $0 }
        let english = Locale(identifier: "en")
        var fields = [server.name, server.provider ?? ""] + codes
        fields += codes.map(countryName) + codes.compactMap { english.localizedString(forRegionCode: $0) }
        fields += server.kindList.flatMap { [$0.title, $0.rawValue] }
        if model.duplicates[server.id] != nil { fields.append(String(localized: "Doublon")) }
        return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
    }

    /// Retour à la carte, titre et outils : la fenêtre n'a plus de barre de titre
    private var header: some View {
        ZStack {
            WindowDragArea()
            HStack(spacing: 4) {
                Button(action: close) {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        .frame(width: 28, height: 28)
                        .background(.quaternary, in: Circle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Revenir à la carte (Échap)")
                .accessibilityLabel("Revenir à la carte")
                Text("Serveurs").font(.title2.weight(.bold)).padding(.leading, 6)
                Text("\(model.library.servers.count)").font(.title3).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Group {
                    Menu { displayChoices } label: {
                        Image(systemName: groups.existing(filter.value) == .all
                              ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .disabled(model.library.servers.isEmpty)
                    .help("Filtrer, trier ou regrouper les serveurs")
                    .accessibilityLabel("Affichage")
                    Menu { rotationChoices } label: { Image(systemName: "checklist") }
                        .disabled(model.library.single || model.library.servers.isEmpty)
                        .help("Choisir les serveurs de la rotation : favoris, continent, pays, fournisseur ou type")
                        .accessibilityLabel("Choisir la rotation")
                    if model.measuring {
                        ProgressView().controlSize(.small).frame(width: 30)
                            .help("Mesure des temps de réponse…")
                            .accessibilityLabel("Mesure des temps de réponse en cours")
                    } else {
                        Button { model.measureLatencies() } label: {
                            Image(systemName: "gauge.with.dots.needle.67percent")
                        }
                        .disabled(model.busy || model.library.servers.isEmpty)
                        .help("Mesurer les temps de réponse (VPN arrêté)")
                        .accessibilityLabel("Mesurer les temps de réponse")
                    }
                    Button(action: add) { Image(systemName: "plus") }
                        .help("Ajouter des fichiers .conf (⌘O)")
                        .accessibilityLabel("Ajouter des serveurs")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .buttonStyle(.borderless)
                .font(.system(size: 15))
                .frame(width: 30, height: 28)
            }
            .padding(.horizontal, 14)
        }
    }

    private var list: some View {
        let fastest = model.fastest
        let best = Set(fastest.map(\.id))
        let groups = groups
        let filter = groups.existing(filter.value)
        let words = search.value.split(whereSeparator: \.isWhitespace).map(String.init)
        let shown = groups.members(filter).filter { matches($0, words) }
        let twins = model.duplicates
        let sort = sort
        let grouping = grouping
        let names = frozenNames.value
        // Les positions affichées sont celles de la liste complète : on peut la réordonner
        let movable = filter == .all && grouping == .none && sort == .rotation && words.isEmpty
        return List {
            if !twins.isEmpty {
                Section { twinsBanner(twins.count) }
            }
            let dead = model.deadInRotation
            if !dead.isEmpty, !model.library.single {
                Section { deadBanner(dead.count) }
            }
            if let date = model.latencyDate {
                Section { summary(fastest, date) }
            }
            if !words.isEmpty, shown.isEmpty {
                Section {
                    Label("Aucun serveur ne correspond à « \(search.value) »", systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                }
            }
            if filter != .all {
                Section {
                    HStack {
                        Image(systemName: "line.3.horizontal.decrease.circle.fill")
                            .foregroundStyle(Color.accentColor).accessibilityHidden(true)
                        groupHeader(filter.title, shown)
                        Button("Tout afficher") { self.filter.value = .all }
                    }
                }
            }
            if grouping != .none {
                let visible = ServerGroups(shown, frozen: groups.places)
                let sections = visible.sections(grouping)
                ForEach(sections, id: \.self) { section in
                    let members = visible.sorted(visible.members(section), by: sort,
                                                 latencies: model.latencies, names: names, scores: scores)
                    Section {
                        ForEach(members) { row($0, fastest: best.contains($0.id), movable: false) }
                    } header: {
                        groupHeader(section.title, members)
                    } footer: {
                        if section == sections.last { footer(movable: false) }
                    }
                }
            } else {
                Section {
                    ForEach(groups.sorted(shown, by: sort, latencies: model.latencies, names: names, scores: scores)) {
                        row($0, fastest: best.contains($0.id), movable: movable)
                    }
                        .onMove(perform: movable ? { model.library.servers.move(fromOffsets: $0, toOffset: $1) } : nil)
                } header: {
                    if filter == .all {
                        Text(model.library.single ? "Serveur unique, sans rotation"
                             : "\(model.enabledCount) sur \(model.library.servers.count) dans la rotation")
                    }
                } footer: {
                    footer(movable: movable)
                }
            }
        }
        .listStyle(.inset)
        // Fond transparent : le verre du panneau se voit à travers la liste
        .scrollContentBackground(.hidden)
        // Une liste neuve pour chaque présentation : macOS gère mal le passage de l'une à l'autre.
        // Renommer un serveur ne la change pas : le champ en cours de modification reste en place.
        .id([AnyHashable(grouping), AnyHashable(sort), AnyHashable(filter)])
        .onChange(of: editing) { _, server in
            frozen.value = server == nil ? [:] : ServerGroups(model.library.servers).places
            frozenNames.value = server == nil ? [:]
                : Dictionary(model.library.servers.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        }
    }

    private var groups: ServerGroups {
        var groups = ServerGroups(model.library.servers, frozen: frozen.value)
        groups.lists = model.serverLists
        return groups
    }

    /// Demande un nom, puis crée une liste avec ces serveurs
    private func askNewList(_ servers: [Server]) {
        listName.value = ""
        newList.value = servers.map(\.id)
    }

    private var sort: ServerSort { ServerSort(rawValue: sortValue) ?? .rotation }
    private var scores: [UUID: Double] { model.scores }
    private var grouping: ServerGrouping { ServerGrouping(rawValue: groupingValue) ?? (byCountry ? .country : .none) }

    private func footer(movable: Bool) -> some View {
        Text(model.library.single
             ? "Le VPN reste sur le serveur où vous vous connectez. Cliquez sur un nom pour le renommer."
             : model.pending
             ? "Appliquez les changements pour pouvoir choisir un serveur."
             : movable
             ? "Glissez les lignes pour changer l'ordre. Cliquez sur un nom pour le renommer."
             : "\(model.enabledCount) sur \(model.library.servers.count) au total dans la rotation. Pour changer l'ordre, affichez tous les serveurs dans l'ordre de la rotation, sans les regrouper.")
            .font(.callout).foregroundStyle(.secondary)
    }

    /// Nom du groupe affiché, avec le choix de ses serveurs pour la rotation
    private func groupHeader(_ title: String, _ members: [Server]) -> some View {
        let enabled = members.filter(\.enabled).count
        return HStack {
            Text(title)
            Spacer()
            if model.library.single {
                Text("\(members.count)").monospacedDigit()
                    .accessibilityLabel("\(members.count) serveur\(members.count > 1 ? "s" : "")")
            } else {
                Menu("\(enabled) sur \(members.count) dans la rotation") {
                    Button("Tout ajouter à la rotation") { model.library.setRotation(members, .add) }
                        .disabled(enabled == members.count)
                    Button("Tout retirer de la rotation") { model.library.setRotation(members, .remove) }
                        .disabled(enabled == 0)
                    Divider()
                    Button("Utiliser seulement ces serveurs") { model.library.setRotation(members, .only) }
                        .disabled(members.count < 2)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityLabel("\(title) : \(enabled) sur \(members.count) dans la rotation")
            }
        }
    }

    /// Ne change que l'affichage, jamais la rotation
    @ViewBuilder private var displayChoices: some View {
        let groups = groups
        Picker("Afficher", selection: Binding(get: { groups.existing(filter.value) },
                                              set: { filter.value = $0 })) {
            Text(ServerGroup.all.title).tag(ServerGroup.all)
            if groups.hasFavorites { Text(ServerGroup.favorites.title).tag(ServerGroup.favorites) }
            if !groups.listGroups.isEmpty {
                Section("Mes listes") { ForEach(groups.listGroups, id: \.self) { Text($0.title).tag($0) } }
            }
            if !groups.continents.isEmpty {
                Section("Continents") { ForEach(groups.continents, id: \.self) { Text($0.title).tag($0) } }
            }
            Section("Pays") { ForEach(groups.countries, id: \.self) { Text($0.title).tag($0) } }
            if groups.providers.count > 1 {
                Section("Fournisseurs") { ForEach(groups.providers, id: \.self) { Text($0.title).tag($0) } }
            }
            if !groups.kinds.isEmpty {
                Section("Types") { ForEach(groups.kinds, id: \.self) { Text($0.title).tag($0) } }
            }
        }
        .pickerStyle(.inline).labelsHidden()
        Divider()
        Picker("Trier par", selection: Binding(get: { sort }, set: { sortValue = $0.rawValue })) {
            ForEach(ServerSort.allCases) { Text($0.title).tag($0) }
        }
        Picker("Regrouper par", selection: Binding(get: { grouping }, set: { groupingValue = $0.rawValue })) {
            ForEach(ServerGrouping.allCases) { Text($0.title).tag($0) }
        }
    }

    /// Serveurs de la rotation. Comme les autres réglages, rien ne change avant de les appliquer.
    @ViewBuilder private var rotationChoices: some View {
        // Pays à jour, même si un nom est en cours de modification
        var groups = ServerGroups(model.library.servers)
        let _ = groups.lists = model.serverLists
        Button("Tout cocher") { model.library.setRotation(groups.servers, .only) }
        Button("Tout décocher") { model.library.setRotation([], .only) }
        Section("Mes listes") {
            ForEach(groups.listGroups, id: \.self) { onlyButton($0, groups) }
            Button("Enregistrer les serveurs cochés comme liste…") {
                askNewList(model.library.servers.filter(\.enabled))
            }
            .disabled(model.enabledCount == 0)
            Button("Gérer les listes…") { managingLists.value = true }
        }
        Section("Utiliser seulement") {
            onlyButton(.favorites, groups)
            ForEach(groups.continents, id: \.self) { onlyButton($0, groups) }
            Menu("Un pays") { ForEach(groups.countries, id: \.self) { onlyButton($0, groups) } }
            if groups.providers.count > 1 {
                Menu("Un fournisseur") { ForEach(groups.providers, id: \.self) { onlyButton($0, groups) } }
            }
            if !groups.kinds.isEmpty {
                Menu("Un type") {
                    ForEach(groups.kinds, id: \.self) { onlyButton($0, groups) }
                    if !groups.members(.kinds([])).isEmpty { onlyButton(.kinds([]), groups) }
                }
            }
        }
    }

    /// Une rotation demande au moins 2 serveurs
    private func onlyButton(_ group: ServerGroup, _ groups: ServerGroups) -> some View {
        let members = groups.members(group)
        return Button("\(group.title) (\(members.count))") { model.library.setRotation(members, .only) }
            .disabled(members.count < 2)
    }

    /// Retrouvé par son identifiant : la ligne affichée n'a pas toujours la même position dans la liste
    private func binding(_ server: Server) -> Binding<Server> {
        Binding(get: { model.library.servers.first { $0.id == server.id } ?? server },
                set: { new in
                    guard let index = model.library.servers.firstIndex(where: { $0.id == server.id }) else { return }
                    model.library.servers[index] = new
                })
    }

    /// Résultat de la dernière mesure. Rien n'est changé sans un clic.
    private func summary(_ fastest: [Server], _ date: Date) -> some View {
        let time = fastest.first.flatMap { model.latencies[$0.id]?.milliseconds }
        let measured = model.latencies.values.filter { $0.milliseconds != nil }.count
        let title: String
        if let first = fastest.first, let time {
            title = fastest.count == 1 ? String(localized: "Le plus rapide à répondre : \(first.name) (\(time) ms)")
                : String(localized: "\(fastest.count) serveurs à égalité (\(time) ms)")
        } else {
            title = measured == 0 ? String(localized: "Aucun serveur ne répond au ping") : String(localized: "Un seul serveur mesuré")
        }
        let detail = fastest.isEmpty
            ? String(localized: "Impossible de comparer. Un serveur sans réponse au ping peut quand même fonctionner.")
            : String(localized: "Temps de réponse seulement, pas le débit. Un serveur sans réponse au ping peut quand même fonctionner.")
        // En rotation, se connecter à un seul serveur arrête la rotation : le bouton le dit
        let action = model.library.single ? String(localized: "Se connecter") : String(localized: "Rester sur ce serveur")
        return HStack(spacing: 12) {
            Image(systemName: "gauge.with.dots.needle.67percent")
                .font(.title2).foregroundStyle(fastest.isEmpty ? Color.secondary : Color.accentColor)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                Text("\(detail) Mesuré à \(date.formatted(date: .omitted, time: .shortened)).")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if fastest.count == 1, let server = fastest.first {
                if !(model.singleRunning && model.connectedServer == server.id) {
                    Button(action) { model.connectOnly(server) }.disabled(!canConnect)
                }
            } else if !fastest.isEmpty {
                Menu(model.library.single ? "Se connecter à" : "Rester sur") {
                    ForEach(fastest) { server in
                        Button(server.name) { model.connectOnly(server) }
                    }
                }
                .fixedSize().disabled(!canConnect)
            }
        }
        .padding(.vertical, 6)
    }

    @ViewBuilder
    private func latencyLabel(_ latency: Latency, fastest: Bool) -> some View {
        switch latency {
        case .time:
            HStack(spacing: 4) {
                if fastest { Image(systemName: "gauge.with.dots.needle.67percent").accessibilityHidden(true) }
                Text("\(latency.milliseconds ?? 0) ms").monospacedDigit()
            }
            .font(.callout.weight(fastest ? .semibold : .regular))
            .foregroundStyle(fastest ? Color.accentColor : Color.secondary)
            .help(fastest ? "Temps de réponse le plus court" : "Temps de réponse")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(fastest ? "Temps de réponse : \(latency.milliseconds ?? 0) millisecondes, le plus court"
                                : "Temps de réponse : \(latency.milliseconds ?? 0) millisecondes")
        case .silent:
            Text("Pas de réponse").font(.callout).foregroundStyle(.tertiary)
                .help("Ce serveur n'a pas assez répondu au ping pour être comparé. Il peut quand même fonctionner.")
        case .unreachable:
            Text("Non mesuré").font(.callout).foregroundStyle(.tertiary)
                .help("Adresse introuvable, ou impossible à joindre avec cette connexion")
        }
    }

    private func row(_ server: Server, fastest: Bool, movable: Bool) -> some View {
        let binding = binding(server)
        let id = activeID(server)
        let single = model.library.single
        let connected = model.connectedServer == server.id
        let dimmed = !single && !server.enabled
        return HStack(spacing: 12) {
            if movable {
                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            FlagBadge(name: server.name).opacity(dimmed ? 0.4 : 1)
            VStack(alignment: .leading, spacing: 2) {
                TextField("Nom", text: binding.name)
                    .textFieldStyle(.plain).font(.body.weight(.medium))
                    .focused($editing, equals: server.id)
                    .onSubmit { editing = nil }
                    .foregroundStyle(dimmed ? .secondary : .primary)
                let detail = subtitle(server)
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
                if let kept = model.duplicates[server.id] {
                    Label("Doublon de « \(kept.name) »", systemImage: "square.on.square")
                        .font(.caption).foregroundStyle(.orange)
                        .help("Même serveur qu'un autre de la liste : vous pouvez retirer celui-ci")
                }
                if let failures = model.failures[server.id], failures.dead {
                    Label("Ne répond plus depuis le \(failures.since.formatted(date: .abbreviated, time: .omitted))",
                          systemImage: "bolt.horizontal.circle")
                        .font(.caption).foregroundStyle(.red)
                        .help("\(failures.count) échecs d'affilée, sans aucune connexion réussie entre deux. Le fichier est peut-être périmé : téléchargez-en un nouveau chez votre fournisseur.")
                }
                if let id, let until = model.benched[id], until > .now {
                    Label("Mis de côté jusqu'\(benchedTime(until))", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                        .help("Plusieurs pannes en 24 h : ce serveur est essayé en dernier jusque-là")
                }
            }
            Spacer()
            if let score = scores[server.id] { ScoreLabel(score: score) }
            if let latency = model.latencies[server.id] { latencyLabel(latency, fastest: fastest) }
            if connected {
                Label("Connecté", systemImage: VPNState.connected.symbol)
                    .font(.callout.weight(.semibold)).foregroundStyle(.green)
            } else if single {
                Button("Se connecter") { model.connectOnly(server) }.disabled(!canConnect)
            } else if let id {
                Button("Se connecter") { model.changeNow(id) }.disabled(model.busy)
                    .help("Jusqu'au prochain changement")
            }
            if !single {
                Toggle("Dans la rotation", isOn: binding.enabled)
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .help(server.enabled ? "Retirer de la rotation" : "Ajouter à la rotation")
            }
            Button { binding.wrappedValue.favorite.toggle() } label: {
                Image(systemName: server.favorite ? "star.fill" : "star")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(server.favorite ? Color.yellow : Color.secondary)
            .help(server.favorite ? "Retirer des favoris" : "Ajouter aux favoris")
            .accessibilityLabel(server.favorite ? "Retirer \(server.name) des favoris"
                                : "Ajouter \(server.name) aux favoris")
            Button { removal.value = server } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless).foregroundStyle(.secondary)
                .help("Retirer de l'application")
                .accessibilityLabel("Retirer \(server.name)")
        }
        .padding(.vertical, 6)
        .onHover { inside in
            let code = countryCode(in: server.name)
            if inside { preview.country = code } else if preview.country == code { preview.country = nil }
        }
        .contextMenu {
            if single {
                if !connected { Button("Se connecter") { model.connectOnly(server) }.disabled(!canConnect) }
            } else {
                if let id, !connected { Button("Se connecter") { model.changeNow(id) }.disabled(model.busy) }
                Button("Rester sur ce serveur") { model.connectOnly(server) }.disabled(!canConnect)
                Button(server.enabled ? "Retirer de la rotation" : "Ajouter à la rotation") {
                    binding.wrappedValue.enabled.toggle()
                }
            }
            Button(server.favorite ? "Retirer des favoris" : "Ajouter aux favoris") {
                binding.wrappedValue.favorite.toggle()
            }
            Menu("Listes") {
                ForEach(model.serverLists) { list in
                    Toggle(list.name, isOn: Binding(get: { list.servers.contains(server.id) },
                                                    set: { _ in model.toggle(server, in: list) }))
                }
                if !model.serverLists.isEmpty { Divider() }
                Button("Nouvelle liste avec ce serveur…") { askNewList([server]) }
                    .disabled(model.serverLists.count >= ServerList.limit)
                Button("Gérer les listes…") { managingLists.value = true }
            }
            Divider()
            providerMenu(server, binding)
            Menu("Type") {
                ForEach(ServerKind.allCases) { kind in
                    Toggle(kind.title, isOn: Binding(
                        get: { server.kindList.contains(kind) },
                        set: { on in
                            var chosen = Set(server.kindList)
                            if on { chosen.insert(kind) } else { chosen.remove(kind) }
                            binding.wrappedValue.kinds = ServerKind.allCases.filter(chosen.contains)
                        }))
                }
            }
            Button("Deviner fournisseur et type") { model.redescribe(server.id) }
            if model.failures[server.id] != nil {
                Button("Oublier les échecs") { model.forgetFailures(server) }
            }
            Divider()
            Button("Retirer de l'application…", role: .destructive) { removal.value = server }
        }
    }

    private var canConnect: Bool { !model.busy && model.hasWireGuard }

    /// Fournisseur choisi à la main : les connus, ceux déjà présents, ou un autre nom
    private func providerMenu(_ server: Server, _ binding: Binding<Server>) -> some View {
        let present = groups.providers.compactMap { group -> String? in
            if case .provider(let name) = group, !name.isEmpty { return name }
            return nil
        }
        let names = present + ServerTraits.knownNames.filter { !present.contains($0) }
        return Menu("Fournisseur") {
            Picker("Fournisseur", selection: Binding(get: { server.provider ?? "" },
                                                     set: { binding.wrappedValue.provider = $0 })) {
                ForEach(names, id: \.self) { Text($0).tag($0) }
                Text("Inconnu").tag("")
            }
            .pickerStyle(.inline).labelsHidden()
            Divider()
            Button("Autre…") {
                providerText.value = server.provider ?? ""
                naming.value = server
            }
        }
    }

    /// « à 14:05 », ou « à demain 14:05 »
    private func benchedTime(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(date) ? String(localized: "à \(time)") : String(localized: "à demain \(time)")
    }

    private func deadBanner(_ count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.horizontal.circle").font(.title3).foregroundStyle(.red)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(count == 1 ? "1 serveur ne répond plus" : "\(count) serveurs ne répondent plus")
                    .font(.body.weight(.semibold))
                Text("Aucune connexion réussie depuis au moins deux jours, alors que les autres serveurs répondaient. Leur fichier est peut-être périmé.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Sortir de la rotation") { model.benchDeadServers() }
                .help("Ils restent dans la liste : vous pourrez les remettre dans la rotation à tout moment")
        }
    }

    private func twinsBanner(_ count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "square.on.square").font(.title3).foregroundStyle(.orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(count) serveurs en double").font(.body.weight(.semibold))
                Text("Même clé et même adresse qu'un autre serveur de la liste : ils mènent au même endroit.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Retirer les doublons…") { confirmTwins.value = true }
        }
    }

    private func subtitle(_ server: Server) -> String {
        let country = countryCode(in: server.name).map(countryName)
        let kinds = server.kindList.isEmpty ? nil : server.kindList.map(\.title).joined(separator: ", ")
        // Le fournisseur n'est utile que s'il y en a plusieurs
        let provider = groups.providers.count > 1 ? server.provider.flatMap { $0.isEmpty ? nil : $0 } : nil
        let place: [String?] = [country, kinds, provider]
        if model.library.single {
            let chosen = server.id == model.library.singleServer ? String(localized: "Serveur choisi") : nil
            return (place + [chosen, speed(server)]).compactMap { $0 }.joined(separator: " · ")
        }
        let position = model.library.servers.filter(\.enabled).firstIndex { $0.id == server.id }
        let state: String
        if let position { state = model.library.random ? String(localized: "Dans la rotation") : String(localized: "N° \(position + 1) dans la rotation") }
        else { state = String(localized: "Hors rotation") }
        return (place + [state, speed(server)]).compactMap { $0 }.joined(separator: " · ")
    }

    private func speed(_ server: Server) -> String? { model.speeds[server.id].map { SpeedResult.text($0.mbps) } }

    /// Identifiant installé du serveur, seulement si la rotation correspond à la liste affichée
    private func activeID(_ server: Server) -> String? {
        guard model.installed, !model.pending, !model.library.single,
              let index = model.library.servers.filter(\.enabled).firstIndex(where: { $0.id == server.id })
        else { return nil }
        return String(format: "vpn%02d", index + 1)
    }
}

/// Nom de fournisseur écrit à la main
private struct ProviderPrompt: ViewModifier {
    @ObservedObject var server: Box<Server?>
    @ObservedObject var text: Box<String>
    let save: (Server, String) -> Void

    func body(content: Content) -> some View {
        content.alert("Fournisseur de « \(server.value?.name ?? "") »",
                      isPresented: Binding(get: { server.value != nil }, set: { if !$0 { server.value = nil } })) {
            TextField("Nom du fournisseur", text: $text.value)
            Button("OK") {
                if let chosen = server.value { save(chosen, text.value.trimmingCharacters(in: .whitespaces)) }
            }
            Button("Annuler", role: .cancel) {}
        }
    }
}

// MARK: - Réglages

/// Léger enfoncement dès l'appui
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Pastille d'icône colorée, comme dans les Réglages de macOS
struct IconBadge: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct SettingsCard<Content: View>: View {
    let symbol: String
    let color: Color
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                IconBadge(symbol: symbol, color: color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            content
        }
        .padding(18)
        .background(Color(nsColor: .controlBackgroundColor),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.08)))
    }
}

/// Case à choisir : bordure et fond colorés quand elle est active
struct ChoiceTile<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: action) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.08),
                                  lineWidth: selected ? 2 : 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct SettingsPage: View {
    @EnvironmentObject var model: Model
    @StateObject private var confirmUninstall = Box(false)
    @StateObject private var restoreFile = Box<URL?>(nil)
    @StateObject private var backupNote = Box<String?>(nil)
    @AppStorage(Notifier.alertsKey) private var notifyAlerts = true
    @AppStorage(Notifier.changesKey) private var notifyChanges = false
    @AppStorage(Notifier.upcomingKey) private var notifyUpcoming = false
    @AppStorage(OffReminder.key) private var offReminder = true
    @AppStorage(OffReminder.minutesKey) private var offMinutes = OffReminder.defaultMinutes
    @AppStorage(WeeklySummary.key) private var weeklySummary = true
    @AppStorage(MonthlyReport.key) private var monthlyReport = true
    @AppStorage(MenuBarSetting.key) private var menuBar = true
    @AppStorage(MenuBarLabel.colorKey) private var menuBarColor = false
    @AppStorage(MenuBarLabel.countdownKey) private var menuBarCountdown = false
    @AppStorage(Hotkey.key) private var hotkeyOn = false
    @AppStorage(SmartRotation.countryKey) private var differentCountry = true
    @ObservedObject private var hotkey = Hotkey.shared
    @StateObject private var loginItem = LoginItem()
    @EnvironmentObject var updater: Updater
    @AppStorage(Updater.autoKey) private var autoUpdate = true
    @AppStorage("settingsTab") private var tab: SettingsTab = .rotation
    @StateObject private var query = Box("")
    private var searching: Bool { !query.value.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Réglages qui ont un sens dans la situation actuelle
    private func available(_ item: SettingsItem) -> Bool {
        switch item {
        case .frequency, .order, .schedule: !model.library.single
        case .battery: !model.library.single && BatteryMode.hasBattery
        default: true
        }
    }

    @ViewBuilder private func card(_ item: SettingsItem) -> some View {
        switch item {
        case .mode: mode
        case .profiles: ProfilesCard()
        case .frequency: frequency
        case .order: order
        case .schedule: ScheduleCard()
        case .battery: BatteryCard()
        case .wifi: WiFiCard()
        case .quiet: QuietCard()
        case .apps: AppsCard()
        case .killSwitch: killSwitch
        case .leaks: LeakCard()
        case .speed: SpeedCard()
        case .dataCap: DataCapCard()
        case .notifications: notifications
        case .menuBar: menuBarCard
        case .hotkey: hotkeyCard
        case .shortcuts: ShortcutsCard()
        case .login: loginCard
        case .diagnostic: DiagnosticCard()
        case .updates: updates
        case .backup: backupCard
        case .wireGuard: wireGuard
        case .uninstall: uninstall
        }
    }
    private let presets = [5, 10, 15, 30, 60, 120]

    private var minutes: Binding<Int> {
        Binding(get: { model.library.minutes },
                set: { model.library.minutes = min(1440, max(1, $0)) })
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    Picker("Rubrique", selection: $tab) {
                        ForEach(SettingsTab.allCases) { t in
                            Text(t.label).tag(t)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .disabled(searching)
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Rechercher un réglage", text: $query.value)
                            .textFieldStyle(.plain)
                            .onExitCommand { query.value = "" }
                        if searching {
                            Button { query.value = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Effacer la recherche")
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .frame(width: 210)
                }
                .padding(.bottom, 4)
                if searching {
                    let found = SettingsItem.allCases.filter { available($0) && $0.matches(query.value) }
                    if found.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "magnifyingglass").font(.largeTitle).foregroundStyle(.tertiary)
                            Text("Aucun réglage ne correspond à « \(query.value) ».").foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity).padding(.vertical, 40)
                    }
                    ForEach(found) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Onglet \(item.tab.label)").font(.caption).foregroundStyle(.secondary)
                                .padding(.leading, 4)
                            card(item)
                        }
                    }
                } else {
                    ForEach(SettingsItem.allCases.filter { $0.tab == tab && available($0) }) { item in
                        card(item)
                    }
                }
            }
            .frame(maxWidth: 680)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog("Désinstaller le service VPN ?", isPresented: $confirmUninstall.value) {
            Button("Désinstaller", role: .destructive) { model.uninstall() }
        } message: {
            Text("Le VPN sera coupé.")
        }
        .confirmationDialog("Remplacer la liste de serveurs et les réglages actuels ?",
                            isPresented: Binding(get: { restoreFile.value != nil }, set: { if !$0 { restoreFile.value = nil } })) {
            Button("Restaurer", role: .destructive) {
                if let url = restoreFile.value { backupNote.value = model.restoreBackup(from: url) }
                restoreFile.value = nil
            }
        } message: {
            Text("Les serveurs absents de la sauvegarde seront retirés. Le VPN en cours n'est pas touché tant que vous n'appliquez pas.")
        }
        .onAppear { loginItem.refresh() }
        // Au retour des Réglages Système, où ce choix peut aussi être changé
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
    }

    private var mode: some View {
        SettingsCard(symbol: "point.3.connected.trianglepath.dotted", color: .green, title: "Mode de connexion",
                     subtitle: "Changer régulièrement de serveur, ou rester sur le même.") {
            HStack(spacing: 10) {
                tile(!model.library.single, "arrow.triangle.2.circlepath", "Rotation",
                     "Passe d'un serveur à l'autre, à intervalle régulier.") { model.setSingle(false) }
                tile(model.library.single, "pin.fill", "Serveur unique",
                     "Reste sur le serveur choisi. S'il est coupé, seul ce serveur est réessayé.") { model.setSingle(true) }
            }
            .fixedSize(horizontal: false, vertical: true)
            if model.library.single, !model.library.servers.isEmpty {
                Divider()
                Picker("Serveur", selection: $model.library.singleServer) {
                    if model.library.selected.isEmpty {
                        Text("Choisir…").tag(model.library.singleServer)
                    }
                    FavoritesFirst(items: model.library.servers, id: \.id, favorite: \.favorite) {
                        Text($0.name).tag(UUID?.some($0.id))
                    }
                }
            }
        }
    }

    private var frequency: some View {
        let perDay = max(1, 1440 / model.library.minutes)
        return SettingsCard(symbol: "timer", color: .blue, title: "Fréquence de rotation",
                            subtitle: perDay > 1 ? "Environ \(perDay) changements par jour, avec une brève coupure à chaque fois."
                                : "Environ 1 changement par jour, avec une brève coupure à chaque fois.") {
            HStack(spacing: 8) {
                ForEach(presets, id: \.self) { value in
                    ChoiceTile(selected: model.library.minutes == value) {
                        minutes.wrappedValue = value
                    } content: {
                        VStack(spacing: 0) {
                            Text("\(value < 60 ? value : value / 60)")
                                .font(.system(size: 22, weight: .semibold, design: .rounded))
                            Text(value < 60 ? "min" : value == 60 ? "heure" : "heures")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 10)
                    }
                    .accessibilityLabel(value < 60 ? "\(value) minutes" : "\(value / 60) heures")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack(spacing: 8) {
                Text("Durée personnalisée")
                Spacer()
                TextField("Minutes", value: minutes, format: .number)
                    .textFieldStyle(.roundedBorder).labelsHidden()
                    .multilineTextAlignment(.trailing).frame(width: 70)
                Text("min").foregroundStyle(.secondary)
                Stepper("Minutes", value: minutes, in: 1...1440).labelsHidden()
            }
        }
    }

    private var order: some View {
        SettingsCard(symbol: "arrow.triangle.swap", color: .purple, title: "Ordre des serveurs",
                     subtitle: "Comment le serveur suivant est choisi.") {
            HStack(spacing: 10) {
                tile(!model.library.random, "list.number", "Dans l'ordre",
                     "Suit votre liste de serveurs, de haut en bas.") { model.library.random = false }
                tile(model.library.random, "shuffle", "Aléatoire",
                     "Un autre serveur, tiré au hasard à chaque fois.") { model.library.random = true }
            }
            .fixedSize(horizontal: false, vertical: true)
            if model.library.random {
                Toggle(isOn: $differentCountry) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Jamais deux fois le même pays de suite")
                        Text("Le serveur suivant est pris dans un autre pays, s'il y en a un. Tant que l'app est ouverte.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
            }
        }
    }

    private func tile(_ selected: Bool, _ symbol: String, _ title: LocalizedStringKey, _ detail: LocalizedStringKey,
                      action: @escaping () -> Void) -> some View {
        ChoiceTile(selected: selected, action: action) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: symbol).font(.title2)
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                    Spacer()
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Color.accentColor : .secondary.opacity(0.5))
                }
                Text(title).font(.body.weight(.semibold))
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(14)
        }
    }

    private var killSwitch: some View {
        let on = model.library.killSwitch
        return SettingsCard(symbol: on ? "lock.shield.fill" : "lock.open.fill", color: on ? .green : .orange,
                            title: "Blocage hors VPN",
                            subtitle: "Coupe Internet quand le tunnel tombe ou pendant un changement de serveur : votre vraie adresse ne sort jamais. Le réseau local reste accessible.") {
            Toggle(isOn: Binding(get: { model.library.killSwitch },
                                 set: { model.library.killSwitch = $0 })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bloquer le trafic hors du tunnel")
                    Text(on ? "Si aucun serveur ne répond, Internet reste coupé jusqu'à « Arrêter »."
                            : "Désactivé : votre vraie adresse peut apparaître quelques secondes à chaque connexion, ou si le tunnel tombe.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
        }
    }

    private func notifyToggle(_ isOn: Binding<Bool>, _ title: LocalizedStringKey, _ detail: LocalizedStringKey) -> some View {
        Toggle(isOn: Binding(get: { isOn.wrappedValue },
                             set: { isOn.wrappedValue = $0; if $0 { model.enableNotifications() } })) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }

    private var notifications: some View {
        SettingsCard(symbol: "bell.badge.fill", color: .red, title: "Notifications",
                     subtitle: "Envoyées tant que VPN Rotate est ouverte, même en arrière-plan.") {
            notifyToggle($notifyAlerts, "Alertes",
                         "Serveur injoignable, aucun serveur qui répond, tunnel tombé, VPN rétabli.")
            Divider()
            notifyToggle($notifyChanges, "Changements de serveur",
                         "À chaque rotation, quand la fenêtre n'est pas au premier plan.")
            Divider()
            notifyToggle($notifyUpcoming, "Juste avant un changement",
                         "Deux minutes avant, avec un bouton pour le reporter de 30 minutes.")
            Divider()
            notifyToggle($offReminder, "VPN resté arrêté",
                         "Un rappel avec un bouton « Démarrer », une fois par jour au plus. Jamais sur vos réseaux Wi-Fi de confiance.")
            if offReminder {
                Picker("Après", selection: $offMinutes) {
                    ForEach(OffReminder.choices, id: \.self) { Text(OffReminder.label($0)).tag($0) }
                }
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Divider()
            notifyToggle($weeklySummary, "Résumé de la semaine",
                         "Le dimanche soir : données passées par le VPN, serveur le plus rapide, actions automatiques.")
            Divider()
            notifyToggle($monthlyReport, "Bilan du mois",
                         "Au début du mois : données, temps connecté, pays les plus utilisés, meilleur serveur selon la note.")
            if model.notificationsDenied && (notifyAlerts || notifyChanges || notifyUpcoming || offReminder || weeklySummary || monthlyReport) {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("macOS bloque les notifications de VPN Rotate.").font(.callout)
                    Spacer()
                    Button("Ouvrir les réglages") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    private var menuBarCard: some View {
        SettingsCard(symbol: "menubar.rectangle", color: .indigo, title: "Barre des menus",
                     subtitle: "État du VPN et changement de serveur sans ouvrir la fenêtre.") {
            Toggle(isOn: $menuBar) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Afficher dans la barre des menus")
                    Text(menuBar
                         ? "Fermer la fenêtre garde VPN Rotate ouverte, et ses notifications. Quittez-la depuis ce menu."
                         : "Fermer la fenêtre quitte VPN Rotate. Le VPN, lui, continue.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            if menuBar {
                Divider()
                Toggle(isOn: $menuBarColor) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Icône en couleur")
                        Text(menuBarColor
                             ? "Verte quand le VPN est connecté, rouge s'il est coupé, orange s'il est arrêté, violette en pause."
                             : "En couleur seulement quand votre vraie adresse est visible : rouge si le VPN est coupé, orange s'il est arrêté, violette en pause.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
                Divider()
                Toggle(isOn: $menuBarCountdown) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Compte à rebours")
                        Text("Affiche à côté de l'icône le temps avant le prochain changement de serveur, par exemple « 12 min ».")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.switch)
            }
        }
    }

    private var hotkeyCard: some View {
        SettingsCard(symbol: "keyboard.fill", color: .gray, title: "Raccourci clavier",
                     subtitle: "Depuis n'importe quelle app, tant que VPN Rotate est ouverte, même fenêtre fermée.") {
            Toggle(isOn: $hotkeyOn) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changer de serveur avec \(hotkey.label)")
                    Text(model.library.single ? "En mode serveur unique, reconnecte le même serveur. Un bip signale que ce n'est pas possible."
                         : "Passe au serveur suivant, ou reprend après une pause. Un bip signale que ce n'est pas possible.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            .onChange(of: hotkeyOn) { hotkey.update() }
            HStack(spacing: 8) {
                if hotkey.recording {
                    Label("Appuyez sur la combinaison…", systemImage: "keyboard")
                        .font(.callout).foregroundStyle(.secondary)
                    Button("Annuler") { hotkey.stopRecording() }.controlSize(.small)
                } else {
                    Text(hotkey.label)
                        .font(.callout.monospaced().weight(.medium))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Raccourci actuel : \(hotkey.label)")
                    Button("Modifier…") { hotkey.startRecording() }.controlSize(.small)
                    if !hotkey.isDefault {
                        Button("Par défaut") { hotkey.reset() }.controlSize(.small)
                    }
                }
                Spacer()
            }
            if hotkey.recording {
                Text("Avec au moins ⌘, ⌥ ou ⌃. Échap pour annuler.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if hotkey.failed {
                Label("Ce raccourci est déjà utilisé par une autre app.", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
            }
        }
    }

    private var backupCard: some View {
        SettingsCard(symbol: "externaldrive.fill", color: .brown, title: "Sauvegarde",
                     subtitle: "Serveurs, favoris et réglages dans un seul fichier, pour un autre Mac ou après une réinstallation.") {
            HStack(spacing: 10) {
                Button("Sauvegarder…") { saveBackup() }
                Button("Restaurer…") { chooseBackup() }
                if !model.automaticBackups.isEmpty {
                    Menu("Revenir à une date") {
                        ForEach(model.automaticBackups, id: \.self) { url in
                            if let day = LibraryStore.day(of: url) {
                                Button(day.formatted(date: .complete, time: .omitted)) {
                                    backupNote.value = nil
                                    restoreFile.value = url
                                }
                            }
                        }
                    }
                    .fixedSize()
                }
                Spacer()
            }
            Text("Une sauvegarde automatique est faite chaque jour sur ce Mac ; les 7 dernières sont gardées.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label("Le fichier contient les clés de vos serveurs VPN : gardez-le en lieu sûr.", systemImage: "key.fill")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let note = backupNote.value {
                Label(note, systemImage: "checkmark.circle.fill")
                    .font(.callout).foregroundStyle(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func saveBackup() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = String(localized: "Sauvegarde VPN Rotate.json")
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                if model.exportBackup(to: url) { backupNote.value = String(localized: "Sauvegarde enregistrée : \(url.lastPathComponent)") }
            }
        }
    }

    private func chooseBackup() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.begin { response in
            MainActor.assumeIsolated {
                guard response == .OK, let url = panel.url else { return }
                backupNote.value = nil
                restoreFile.value = url
            }
        }
    }

    private var loginCard: some View {
        SettingsCard(symbol: "power", color: .mint, title: "Ouverture automatique",
                     subtitle: "Les notifications et les relevés hors VPN commencent dès l'ouverture de votre session.") {
            Toggle(isOn: Binding(get: { loginItem.requested }, set: { loginItem.set($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ouvrir VPN Rotate à la connexion au Mac")
                    Text(!loginItem.inApplications && !loginItem.requested
                         ? "Placez d'abord VPN Rotate dans le dossier Applications, puis ouvrez-la de là."
                         : menuBar ? "Seule l'icône de la barre des menus apparaît, sans la fenêtre."
                         : "La fenêtre s'ouvre, car l'icône de la barre des menus est désactivée.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            // Toujours possible de désactiver, même depuis un autre dossier
            .disabled(!loginItem.inApplications && !loginItem.requested)
            if loginItem.status == .requiresApproval {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("macOS attend votre accord pour ouvrir VPN Rotate.").font(.callout)
                    Spacer()
                    Button("Ouvrir les réglages") { SMAppService.openSystemSettingsLoginItems() }
                }
            }
            if let error = loginItem.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var updates: some View {
        let release: Release? = switch updater.phase {
        case .available(let r), .installing(let r, _): r
        default: nil
        }
        return SettingsCard(symbol: "arrow.down.circle.fill", color: .teal, title: "Mises à jour",
                            subtitle: "Version installée : \(updater.current). Les nouvelles versions viennent des Releases GitHub du projet.") {
            HStack(spacing: 8) {
                updateStatus
                Spacer()
                if updater.busy { ProgressView().controlSize(.small) }
                Button("Rechercher") { Task { await updater.check() } }
                    .disabled(updater.busy)
            }
            if let release {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Nouveautés de la version \(release.version)").font(.callout.weight(.semibold))
                    if !release.notes.isEmpty {
                        ScrollView {
                            Text(release.notes).font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 120)
                    }
                    HStack {
                        Link("Voir sur GitHub", destination: release.page).font(.callout)
                        Spacer()
                        Button("Installer et relancer") { Task { await updater.install(release) } }
                            .glassProminentButton()
                            .disabled(updater.busy)
                    }
                    Text("Le VPN continue pendant la mise à jour. Le mot de passe administrateur peut être demandé à son prochain démarrage.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            Toggle(isOn: $autoUpdate) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Rechercher automatiquement")
                    Text("Une fois par jour, tant que VPN Rotate est ouverte. Rien n'est installé sans votre accord.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
        }
    }

    @ViewBuilder private var updateStatus: some View {
        switch updater.phase {
        case .idle:
            Text("Pas encore vérifié").foregroundStyle(.secondary)
        case .checking:
            Text("Recherche…").foregroundStyle(.secondary)
        case .upToDate:
            Label("VPN Rotate est à jour", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .available(let r):
            Label("Version \(r.version) disponible", systemImage: "sparkles")
                .foregroundStyle(.teal)
        case .installing(_, let step):
            Text(step).foregroundStyle(.secondary)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var wireGuard: some View {
        SettingsCard(symbol: "lock.shield.fill", color: model.hasWireGuard ? .green : .orange,
                     title: "WireGuard",
                     subtitle: model.hasWireGuard ? "Inclus dans l'application, rien d'autre à installer."
                         : "Absent de cette copie de l'application.") {
            EmptyView()
        }
    }

    private var uninstall: some View {
        SettingsCard(symbol: "trash.fill", color: .red, title: "Désinstaller le service",
                     subtitle: "Supprime le service, l'autorisation sans mot de passe, la copie des serveurs et le journal. Vos serveurs ajoutés et vos statistiques sont conservés.") {
            HStack {
                Spacer()
                Button("Désinstaller…", role: .destructive) { confirmUninstall.value = true }
                    .controlSize(.large)
                    .disabled(model.busy)
            }
        }
    }
}

// MARK: - Journal

struct LogEntry: Equatable {
    let line: String
    let date: String?
    let time: String
    let message: String

    init(_ line: String) {
        self.line = line
        if Self.isDated(line) {
            date = String(line.prefix(10))
            time = String(line.dropFirst(11).prefix(8))
            message = String(line.dropFirst(20))
        } else {
            date = nil
            time = ""
            message = line
        }
    }

    /// Vrai si la ligne commence par "AAAA-MM-JJ HH:MM:SS " (sans expression régulière, plus rapide)
    private static func isDated(_ line: String) -> Bool {
        let pattern = Array("0000-00-00 00:00:00 ".utf8)
        var count = 0
        for (byte, expected) in zip(line.utf8, pattern) {
            if expected == UInt8(ascii: "0") {
                guard byte >= UInt8(ascii: "0"), byte <= UInt8(ascii: "9") else { return false }
            } else if byte != expected {
                return false
            }
            count += 1
        }
        return count == pattern.count
    }

    var style: (symbol: String, color: Color) {
        if message.contains("ÉCHEC") || message.contains("injoignable") { return ("xmark.octagon.fill", .red) }
        if ["sans réponse", "toujours ", "pas de réseau", "la reconnexion n'a pas pu", "le VPN n'a pas pu"]
            .contains(where: message.hasPrefix) { return ("exclamationmark.triangle.fill", .orange) }
        if message.contains(" KO") { return ("exclamationmark.triangle.fill", .orange) }
        if message.hasPrefix("connecté") { return ("checkmark.circle.fill", .green) }
        if message.hasPrefix("changement de serveur en") || message.hasPrefix("connexion en") { return ("bolt.fill", .secondary) }
        if message.hasPrefix("VPN arrêté") || message.hasPrefix("rotation arrêtée") { return ("stop.circle.fill", .secondary) }
        return ("info.circle", .secondary)
    }

    private static let parser: DateFormatter = {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        return parser
    }()

    /// "2026-11-27" devient "27 novembre 2026"
    static func day(_ date: String) -> String {
        guard let value = parser.date(from: date) else { return date }
        return value.formatted(.dateTime.day().month(.wide).year().locale(french))
    }
}

/// Une ligne du journal, avec le titre du jour quand elle en commence un
private struct LogRow: Identifiable {
    let id: Int
    let entry: LogEntry
    let text: String
    let day: String?
}

struct LogPage: View {
    @EnvironmentObject var model: Model
    @StateObject private var search = Box("")
    @StateObject private var detailed = Box(false)

    private var entries: [JournalEvent] {
        let all = detailed.value
            ? model.log.map { line in
                let entry = LogEntry(line)
                return JournalEvent(entry: entry, text: entry.message)
            }
            : model.events
        guard !search.value.isEmpty else { return all }
        return all.filter {
            $0.text.localizedCaseInsensitiveContains(search.value) || $0.entry.line.localizedCaseInsensitiveContains(search.value)
        }
    }

    /// Ce qui est affiché, prêt à coller
    private func copied(_ shown: [JournalEvent]) -> String {
        shown.map { detailed.value ? $0.entry.line : "\($0.entry.date ?? "") \($0.entry.time) \($0.text)" }
            .joined(separator: "\n")
    }

    private func rows(_ events: [JournalEvent]) -> [LogRow] {
        var previous: String?
        return events.enumerated().map { index, event in
            let entry = event.entry
            var day: String?
            if let date = entry.date {
                if date != previous { day = LogEntry.day(date) }
                previous = date
            }
            return LogRow(id: index, entry: entry, text: event.text, day: day)
        }
    }

    var body: some View {
        let shown = entries
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows(shown)) { row in
                    let entry = row.entry
                    if entry.date != nil {
                        if let day = row.day {
                            Text(day)
                                .font(.headline)
                                .padding(.top, row.id == 0 ? 0 : 14).padding(.bottom, 6)
                        }
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(entry.time).monospacedDigit().foregroundStyle(.secondary)
                            Image(systemName: entry.style.symbol).foregroundStyle(entry.style.color).frame(width: 18)
                            Text(row.text).textSelection(.enabled)
                        }
                        .padding(.vertical, 4)
                    } else {
                        Text(entry.line)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(.leading, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .defaultScrollAnchor(.bottom)
        .overlay {
            if shown.isEmpty {
                if search.value.isEmpty {
                    ContentUnavailableView("Journal vide", systemImage: "doc.text",
                                           description: Text("Les connexions apparaîtront ici."))
                } else {
                    ContentUnavailableView("Aucun résultat", systemImage: "magnifyingglass",
                                           description: Text("Essayez un autre mot."))
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Rechercher", text: $search.value).textFieldStyle(.plain)
                    if !search.value.isEmpty {
                        Button { search.value = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                            .accessibilityLabel("Effacer la recherche")
                    }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .frame(maxWidth: 280)
                Spacer()
                Picker("Affichage", selection: $detailed.value) {
                    Text("Simple").tag(false)
                    Text("Technique").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(copied(shown), forType: .string)
                } label: { Label("Copier", systemImage: "doc.on.doc") }
                    .help("Copier les lignes affichées")
                    .disabled(shown.isEmpty)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }
}

// MARK: - Fenêtre

/// Rubriques de la page Réglages
enum SettingsTab: String, CaseIterable, Identifiable {
    case rotation = "Rotation", automatic = "Automatique", security = "Sécurité", app = "App", maintenance = "Maintenance"
    var id: Self { self }
    var label: String { String(localized: String.LocalizationValue(rawValue)) }
}

/// Chaque carte des Réglages, dans l'ordre d'affichage, avec ses mots-clés de recherche
enum SettingsItem: String, CaseIterable, Identifiable {
    case mode = "Mode de connexion", profiles = "Profils", frequency = "Fréquence de rotation", order = "Ordre des serveurs"
    case schedule = "Horaires", battery = "Mode batterie", wifi = "Réseaux Wi-Fi", quiet = "Ne pas déranger", apps = "Apps et réveil"
    case killSwitch = "Blocage hors VPN", leaks = "Vérifier les fuites", speed = "Débit des serveurs", dataCap = "Limite de données"
    case notifications = "Notifications", menuBar = "Barre des menus", hotkey = "Raccourci clavier", shortcuts = "Raccourcis"
    case login = "Ouverture automatique"
    case diagnostic = "Diagnostic", updates = "Mises à jour", backup = "Sauvegarde", wireGuard = "WireGuard"
    case uninstall = "Désinstaller le service"
    var id: Self { self }

    var tab: SettingsTab {
        switch self {
        case .mode, .profiles, .frequency, .order: .rotation
        case .schedule, .battery, .wifi, .quiet, .apps: .automatic
        case .killSwitch, .leaks, .speed, .dataCap: .security
        case .notifications, .menuBar, .hotkey, .shortcuts, .login: .app
        case .diagnostic, .updates, .backup, .wireGuard, .uninstall: .maintenance
        }
    }

    /// Mots en plus du titre, en français et en anglais
    private var keywords: String {
        switch self {
        case .mode: "rotation serveur unique single server connection"
        case .profiles: "profil maison travail streaming home work profile"
        case .frequency: "rythme minutes intervalle durée changer interval frequency"
        case .order: "aléatoire hasard pays suite random country order"
        case .schedule: "nuit heure plage horaire night schedule time"
        case .battery: "batterie secteur énergie battery power"
        case .wifi: "wifi réseau maison câble network home ethernet"
        case .quiet: "appel téléchargement micro caméra call download do not disturb"
        case .apps: "app veille réveil pause sleep wake"
        case .killSwitch: "kill switch blocage coupure sécurité block protection"
        case .leaks: "fuite dns ipv6 adresse leak address test"
        case .speed: "débit vitesse rapide lent cloudflare speed fast slow latency temps de réponse"
        case .dataCap: "données go forfait limite quota data cap gb"
        case .notifications: "rappel arrêté reminder stopped alerte prévenir résumé semaine mois alert notify summary weekly monthly"
        case .menuBar: "icône couleur compte à rebours menu bar icon countdown"
        case .hotkey: "clavier touche raccourci keyboard shortcut hotkey"
        case .shortcuts: "applescript raccourcis siri shortcuts automation"
        case .login: "démarrage ouverture session login startup launch"
        case .diagnostic: "problème panne vérifier rapport erreur santé problem check report error health"
        case .updates: "version mise à jour github update"
        case .backup: "sauvegarde restaurer exporter importer fichier backup restore export import"
        case .wireGuard: "wireguard wg tunnel"
        case .uninstall: "supprimer désinstaller retirer remove uninstall delete"
        }
    }

    /// Vrai si chaque mot cherché se trouve dans le titre (français ou traduit) ou les mots-clés
    func matches(_ query: String) -> Bool {
        let fold: (String) -> String = { $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        let haystack = fold([rawValue, String(localized: String.LocalizationValue(rawValue)), keywords, tab.label].joined(separator: " "))
        let words = fold(query).split(whereSeparator: \.isWhitespace)
        return !words.isEmpty && words.allSatisfy { haystack.contains($0) }
    }
}

enum Page: String, CaseIterable, Identifiable {
    case home = "Carte", servers = "Serveurs", stats = "Statistiques", settings = "Réglages", log = "Journal"
    var id: Self { self }
    /// Nom affiché, traduit
    var label: String { String(localized: String.LocalizationValue(rawValue)) }
    var symbol: String {
        switch self {
        case .home: "map"
        case .servers: "server.rack"
        case .stats: "chart.bar.fill"
        case .settings: "gearshape"
        case .log: "list.bullet.rectangle"
        }
    }
}

struct Banner<Trailing: View>: View {
    let symbol: String
    let color: Color
    let text: Text
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(color)
            text.lineLimit(3).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: 560)
        .glassPanel(RoundedRectangle(cornerRadius: 14, style: .continuous), shadow: 10)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(color.opacity(0.45)))
    }
}

struct Banners: View {
    @EnvironmentObject var model: Model

    var body: some View {
        VStack(spacing: 8) {
            if let message = model.message {
                Banner(symbol: "exclamationmark.octagon.fill", color: .red, text: Text(verbatim: message)) {
                    Button { model.message = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).accessibilityLabel("Fermer le message")
                }
            }
            if let removal = model.removal {
                Banner(symbol: "arrow.uturn.backward.circle.fill", color: .blue, text: Text(verbatim: removal.text)) {
                    Button("Annuler le retrait") { model.undoRemoval() }
                        .buttonStyle(.borderedProminent)
                        .help("Remettre dans la liste, à la même place et avec les mêmes mesures")
                    Button { model.removal = nil } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless).accessibilityLabel("Fermer le message")
                }
            }
            if !model.hasWireGuard {
                Banner(symbol: "wrench.and.screwdriver.fill", color: .orange,
                       text: Text("WireGuard n'est pas inclus dans cette copie de l'application.")) { EmptyView() }
            }
            if model.installed && !model.pending && (model.scriptsOutdated || !model.statsEnabled) {
                Banner(symbol: "arrow.down.circle.fill", color: .blue,
                       text: model.paused == nil
                           ? Text("Réappliquez les réglages pour installer la mise à jour (brève coupure).")
                           : Text("Réappliquez les réglages pour installer la mise à jour (met fin à la pause).")) {
                    Button("Mettre à jour") { model.apply() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.busy || !model.hasWireGuard || !model.canStart)
                }
            }
            if model.pending {
                Banner(symbol: "arrow.triangle.2.circlepath", color: .orange,
                       text: !model.canStart ? Text("\(model.startHint) pour appliquer.")
                           : model.paused == nil ? Text("Modifications non appliquées.")
                           : Text("Modifications non appliquées. Les appliquer met fin à la pause.")) {
                    Button("Appliquer") { model.apply() }
                        .buttonStyle(.borderedProminent).disabled(!model.canApply)
                        .keyboardShortcut("s")
                        .help("Appliquer les changements (⌘S)")
                }
            }
        }
    }
}

struct RootView: View {
    @ObservedObject var model: Model
    @AppStorage(MenuBarSetting.key) private var menuBar = true
    @StateObject private var page = Box(Page.home)
    @StateObject private var importing = Box(false)
    @StateObject private var dropping = Box(false)
    @StateObject private var welcome = Box(false)
    @StateObject private var preview = MapPreview()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var serversOpen: Bool { page.value == .servers }
    /// Place prise à gauche par le panneau ouvert
    private var leading: CGFloat { serversOpen ? PanelWidth.servers : PanelWidth.control }

    var body: some View {
        ZStack(alignment: .topLeading) {
            DashboardView(leading: leading, serversOpen: serversOpen, preview: preview)
            panel
                // Collé à la fenêtre à gauche, en haut et en bas ; l'écart reste côté carte
                .padding(.trailing, PanelWidth.margin)
                // Le panneau monte sous les boutons de la fenêtre ; la carte, elle,
                // garde les marges pour cadrer dans la zone libre
                .ignoresSafeArea()
                .zIndex(1)
            Banners()
                .padding(.top, 14)
                .padding(.leading, leading + 14).padding(.trailing, 64)
                .frame(maxWidth: .infinity, alignment: .top)
                .zIndex(2)
            if let sheet = sheetTitle {
                FloatingSheet(title: sheet, close: { page.value = .home }) { content }
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
                    .zIndex(3)
            }
            if dropping.value {
                DropHint().ignoresSafeArea().transition(.opacity).zIndex(4)
            }
        }
        .animation(.easeOut(duration: 0.15), value: dropping.value)
        // Fichiers glissés sur la fenêtre : ajoutés, puis la liste des serveurs s'ouvre
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            model.addFiles(files)
            page.value = .servers
            return true
        } isTargeted: { dropping.value = $0 }
        .animation(reduceMotion ? .easeInOut(duration: 0.15) : .snappy(duration: 0.3), value: page.value)
        .environmentObject(model)
        .frame(minWidth: 900, minHeight: 640)
        .background { shortcuts }
        .fileImporter(isPresented: $importing.value,
                      allowedContentTypes: ServerFiles.types,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { model.addFiles(urls) }
        }
        .onChange(of: serversOpen) { if !serversOpen { preview.country = nil } }
        // Tâche à part : elle continue si la fenêtre se referme aussitôt (ouverture à la connexion au Mac)
        .onAppear { Task { await model.fetchIP() } }
        // Premier lancement : le guide, une seule fois
        .onAppear { if Welcome.shouldShow(model) { welcome.value = true } }
        .sheet(isPresented: $welcome.value) {
            WelcomeView(close: { welcome.value = false }).environmentObject(model)
        }
        // Fenêtre ouverte : icône dans le Dock. Fermée : seulement la barre des menus
        .onAppear { NSApp.setActivationPolicy(.regular) }
        .onDisappear { if menuBar { NSApp.setActivationPolicy(.accessory) } }
    }

    /// Panneau de contrôle, ou la liste des serveurs qui prend sa place
    @ViewBuilder private var panel: some View {
        if serversOpen {
            ServersView(preview: preview, add: { importing.value = true }, close: { page.value = .home })
                .frame(width: PanelWidth.servers - PanelWidth.margin)
                .frame(maxHeight: .infinity)
                .panelClip()
                .panelGlass()
                .transition(.move(edge: .leading).combined(with: .opacity))
        } else {
            ControlPanel(page: $page.value)
                .transition(.move(edge: .leading).combined(with: .opacity))
        }
    }

    private var sheetTitle: String? {
        switch page.value {
        case .stats, .settings, .log: page.value.label
        case .home, .servers: nil
        }
    }

    @ViewBuilder private var content: some View {
        switch page.value {
        case .stats: StatsPage()
        case .settings: SettingsPage()
        case .log: LogPage()
        case .home, .servers: EmptyView()
        }
    }

    /// Raccourcis clavier : ⌘1 à ⌘5 pour les pages, ⌘O pour ajouter des fichiers
    private var shortcuts: some View {
        Group {
            ForEach(Array(Page.allCases.enumerated()), id: \.element) { index, item in
                Button(item.label) { page.value = item }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
            }
            Button("Ajouter") { importing.value = true }.keyboardShortcut("o")
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

@main
struct RotationApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    /// Un seul modèle pour la fenêtre et la barre des menus : il vit tant que l'application tourne
    @StateObject private var models = Models()
    private var model: Model { models.model }
    @StateObject private var updater = Updater()
    @AppStorage(MenuBarSetting.key) private var menuBar = true

    var body: some Scene {
        Window("VPN Rotate", id: "main") { RootView(model: model).environmentObject(updater) }
            // Pas de barre de titre : la carte occupe toute la fenêtre
            .windowStyle(.hiddenTitleBar)
            .windowResizability(.contentMinSize)
            .defaultSize(width: 1080, height: 740)
            .commands {
                // Sous « À propos », comme dans les autres applications Mac
                CommandGroup(after: .appInfo) { UpdateCommand(updater: updater) }
            }
        MenuBarExtra(isInserted: $menuBar) {
            MenuBarMenu(model: model, updater: updater)
        } label: {
            MenuBarLabel(state: models.menuState, countdown: models.countdown)
        }
        .menuBarExtraStyle(.menu)
    }
}
