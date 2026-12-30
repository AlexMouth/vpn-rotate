import SwiftUI

// Colonnes de la page Serveurs : les filtres à gauche, la carte de ce qu'ils trouvent à droite

// MARK: - Filtres

struct FiltersPanel: View {
    @EnvironmentObject var model: Model
    @ObservedObject var navigation: Navigation
    /// Filtres valables et données de la page, déjà calculés pour la liste
    let filters: ServerFilters
    let data: FilterData
    @StateObject private var allCountries = Box(false)

    /// Pays affichés avant « Tous les pays »
    private static let firstCountries = 6

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 0) {
                    if data.groups.hasFavorites || filters.favorites {
                        choice(Text("Favoris"), count: found(.favorites).filter(\.favorite).count, on: filters.favorites) {
                            $0.favorites.toggle()
                        }
                    }
                    if data.measured {
                        choice(Text("Répondent"), count: answering, on: filters.responding) { $0.responding.toggle() }
                            .help("Ont répondu à la dernière mesure. Un serveur muet peut quand même fonctionner.")
                    }
                    if !model.library.single {
                        choice(Text("Dans la rotation"), count: found(.rotation).filter(\.enabled).count, on: filters.inRotation) {
                            $0.inRotation.toggle()
                        }
                    }
                }
                time
                group("Région", .continent)
                countries
                group("Type", .kind)
                group("Fournisseur", .provider)
                group("Mes listes", .list)
            }
            .padding(.horizontal, 14).padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }

    /// Ce que trouvent les autres filtres : base des nombres affichés
    private func found(_ facet: ServerFilters.Facet) -> [Server] { filters.members(data, except: facet) }

    private var answering: Int {
        var other = filters
        other.responding = true
        return other.members(data).count
    }

    private func change(_ edit: (inout ServerFilters) -> Void) {
        var new = filters
        edit(&new)
        navigation.filters = new
    }

    // MARK: Temps de réponse

    @ViewBuilder private var time: some View {
        if data.measured {
            VStack(alignment: .leading, spacing: 6) {
                title("Temps de réponse")
                Slider(value: Binding(get: { Double(filters.maxTime ?? Int(ServerFilters.times.upperBound)) },
                                      set: { exact in
                                          // De 10 en 10, sans les repères que macOS dessinerait
                                          let value = (exact / 10).rounded() * 10
                                          change { $0.maxTime = value >= ServerFilters.times.upperBound ? nil : Int(value) }
                                      }),
                       in: ServerFilters.times) { Text("Temps de réponse maximal") }
                    .labelsHidden().tint(Theme.action)
                Text(filters.maxTime.map { String(localized: "Moins de \($0) ms") } ?? String(localized: "Tous"))
                    .font(.system(size: 13)).foregroundStyle(Theme.dim).monospacedDigit()
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                title("Temps de réponse")
                Text("Pas encore mesuré").font(.system(size: 13)).foregroundStyle(Theme.dim)
                Button("Mesurer") { model.measureLatencies() }
                    .buttonStyle(SoftStyle(height: 30))
                    .disabled(model.busy || model.measuring)
                    .help("Mesurer les temps de réponse (VPN arrêté)")
            }
        }
    }

    // MARK: Choix

    @ViewBuilder private func group(_ name: LocalizedStringKey, _ facet: ServerFilters.Facet) -> some View {
        let choices = filters.choices(facet, data)
        if !choices.isEmpty {
            let base = found(facet)
            VStack(alignment: .leading, spacing: 4) {
                title(name)
                VStack(spacing: 0) { ForEach(choices, id: \.self) { choice($0, in: base) } }
            }
        }
    }

    /// Les pays les plus fournis d'abord. Ceux que les autres filtres écartent ne sont pas montrés.
    @ViewBuilder private var countries: some View {
        let base = found(.country)
        let groups = data.groups
        let sorted = filters.choices(.country, data)
            .map { (group: $0, total: groups.members($0).count) }
            .enumerated().sorted { ($1.element.total, $0.offset) < ($0.element.total, $1.offset) }.map(\.element.group)
            .filter { group in filters.chosen.contains(group) || base.contains { groups.contains($0, group) } }
        if !sorted.isEmpty {
            let short = !allCountries.value && sorted.count > Self.firstCountries + 1
            let shown = short ? sorted.enumerated().filter { $0.offset < Self.firstCountries || filters.chosen.contains($0.element) }.map(\.element)
                : sorted
            VStack(alignment: .leading, spacing: 4) {
                title("Pays")
                VStack(spacing: 0) { ForEach(shown, id: \.self) { choice($0, in: base) } }
                if sorted.count > Self.firstCountries + 1 {
                    Button(short ? "Tous les pays (\(sorted.count))" : "Moins de pays") { allCountries.value.toggle() }
                        .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                        .padding(.top, 4)
                }
            }
        }
    }

    private func title(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim)
            .accessibilityAddTraits(.isHeader)
    }

    private func choice(_ group: ServerGroup, in base: [Server]) -> some View {
        choice(Text(verbatim: group.plainTitle), count: base.filter { data.groups.contains($0, group) }.count,
               on: filters.chosen.contains(group)) { $0.toggle(group) }
    }

    private func choice(_ label: Text, count: Int, on: Bool, _ edit: @escaping (inout ServerFilters) -> Void) -> some View {
        Button { change(edit) } label: {
            HStack(spacing: 9) {
                CheckMark(on: on)
                label.font(.system(size: 14)).foregroundStyle(Theme.text).lineLimit(2)
                Spacer(minLength: 4)
                Text("\(count)").font(.system(size: 13)).foregroundStyle(Theme.dim).monospacedDigit()
            }
            .frame(minHeight: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(count == 0 && !on ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(count) serveurs")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

/// Case à cocher : bleue une fois cochée
struct CheckMark: View {
    let on: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(on ? Theme.action : Theme.surface)
            .overlay {
                if on { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white) }
                else { RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Theme.dim, lineWidth: 1.2) }
            }
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }
}

// MARK: - Filtres actifs

/// Une étiquette par filtre actif : un clic l'enlève
struct FilterChips: View {
    @ObservedObject var navigation: Navigation
    let filters: ServerFilters

    var body: some View {
        Flow(spacing: 6) {
            if filters.favorites { chip(String(localized: "Favoris")) { $0.favorites = false } }
            if filters.responding { chip(String(localized: "Répondent")) { $0.responding = false } }
            if filters.inRotation { chip(String(localized: "Dans la rotation")) { $0.inRotation = false } }
            if let time = filters.maxTime { chip(String(localized: "Moins de \(time) ms")) { $0.maxTime = nil } }
            ForEach(filters.chosen, id: \.self) { group in chip(group.plainTitle) { $0.toggle(group) } }
            if !filters.words.isEmpty { chip("« \(filters.words.joined(separator: " ")) »") { $0.search = "" } }
            Button("Tout effacer") { navigation.filters = ServerFilters() }
                .buttonStyle(.plain).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim)
                .frame(height: 28).padding(.horizontal, 6)
        }
    }

    private func chip(_ text: String, _ edit: @escaping (inout ServerFilters) -> Void) -> some View {
        Button {
            var new = filters
            edit(&new)
            navigation.filters = new
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: text).lineLimit(1)
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
            .padding(.horizontal, 11).frame(height: 28)
            .background(Theme.selected, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Enlever ce filtre")
        .accessibilityLabel("Enlever le filtre \(text)")
    }
}

/// Range les vues de gauche à droite, puis à la ligne
struct Flow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, place(subviews, width: bounds.width).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, frames: [CGRect]) {
        var frames: [CGRect] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if x > 0, x + size.width > width { x = 0; y += line + spacing; line = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + line), frames)
    }
}

// MARK: - Carte de la sélection

/// Les pays trouvés, et ce qu'on peut faire de ces serveurs
struct SelectionMap: View {
    @EnvironmentObject var model: Model
    @ObservedObject var preview: MapPreview
    let servers: [Server]
    let countries: [String]
    let keep: ([Server]) -> Void
    @StateObject private var map = WorldMapController()

    private var connected: String? {
        model.library.servers.first { $0.id == model.connectedServer }.flatMap { countryCode(in: $0.name) }
    }

    var body: some View {
        WorldMap(controller: map, highlight: connected, preview: preview.country, lit: Set(countries),
                 lines: [], heat: [:], heatTime: [:], recenter: recenter) { project in
            ForEach(countries, id: \.self) { code in
                if let point = countryCoordinate(code) {
                    ServerDot(hovered: preview.country == code).mapMarker(at: point, project)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !servers.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    SelectionText(servers: servers, countries: countries.count)
                    SelectionButtons(servers: servers, keep: keep, stacked: true)
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surfaceCard(16)
                .padding(10)
            }
        }
        .onChange(of: countries, initial: true) { old, new in
            if let region { map.show(region, animated: old != new) }
        }
    }

    private func recenter() {
        if let region { map.show(region, animated: true) }
    }

    /// Des pays du monde entier ne tiennent pas dans cette colonne : la carte montre alors
    /// le continent qui en compte le plus
    private var region: MapRegion? {
        guard let whole = MapRegion(countries: countries), whole.longitudeDelta > 170 else { return MapRegion(countries: countries) }
        let continents = Dictionary(grouping: countries) { continentCode($0) ?? "" }
        let largest = continents.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }
        return largest.flatMap { MapRegion(countries: $0.value) } ?? whole
    }
}

struct SelectionText: View {
    @EnvironmentObject var model: Model
    let servers: [Server]
    let countries: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(servers.count) \(servers.count > 1 ? String(localized: "serveurs") : String(localized: "serveur")), \(countries) \(String(localized: "pays"))")
                .font(.system(size: 18, weight: .bold)).foregroundStyle(Theme.text)
            Text(explanation).font(.system(size: 13)).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var explanation: String {
        if servers.count < 2 { return String(localized: "Il faut au moins 2 serveurs pour tourner.") }
        if model.isRotation(servers) { return String(localized: "Le VPN tourne déjà sur ces serveurs.") }
        return String(localized: "Le VPN passera de l'un à l'autre toutes les \(model.library.minutes) min.")
    }
}

struct SelectionButtons: View {
    @EnvironmentObject var model: Model
    let servers: [Server]
    let keep: ([Server]) -> Void
    var stacked = false

    var body: some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Button("Tourner sur ces serveurs") { model.useServers(servers) }
                .buttonStyle(SoftStyle(prominent: true, height: stacked ? 44 : 38, wide: stacked))
                .disabled(servers.count < 2 || model.busy || model.isRotation(servers))
                .help("Ces serveurs deviennent la rotation, les autres en sortent")
            Button("Garder comme liste…") { keep(servers) }
                .buttonStyle(SoftStyle(height: stacked ? 40 : 38, wide: stacked))
                .disabled(servers.isEmpty || model.serverLists.count >= ServerList.limit)
                .help("Donner un nom à cette sélection pour la retrouver en un clic")
        }
    }
}

extension Model {
    /// Ces serveurs, et eux seuls, sont déjà ceux de la rotation
    func isRotation(_ servers: [Server]) -> Bool {
        !library.single && !servers.isEmpty && Set(servers.map(\.id)) == Set(library.servers.filter(\.enabled).map(\.id))
    }
}
