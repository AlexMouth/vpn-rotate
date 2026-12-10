import SwiftUI

// MARK: - Favoris, pays et continents

/// Continent d'un pays (code M49 de l'ONU : "150" pour l'Europe), nil s'il est inconnu
func continentCode(_ country: String) -> String? {
    // L'ONU classe Chypre en Asie, mais le pays est dans l'Union européenne
    country == "CY" ? "150" : Locale.Region(country).continent?.identifier
}

/// Partie de la liste de serveurs
enum ServerGroup: Hashable {
    case all, favorites, continent(String), country(String), unknown
    /// Fournisseur ("" : inconnu)
    case provider(String)
    /// Serveurs de ce type, avec ou sans un autre
    case kind(ServerKind)
    /// Serveurs avec exactement ces types (aucun : standard)
    case kinds([ServerKind])
    /// Liste de l'utilisateur (son nom, pour l'afficher)
    case list(UUID, String)

    var title: String {
        switch self {
        case .all: String(localized: "Tous les serveurs")
        case .favorites: String(localized: "Favoris")
        case .continent(""): String(localized: "Continent inconnu")
        case .continent(let code): french.localizedString(forRegionCode: code) ?? code
        case .country(let code): "\(flag(code)) \(countryName(code))"
        case .unknown: String(localized: "Pays inconnu")
        case .provider(""): String(localized: "Fournisseur inconnu")
        case .provider(let name): name
        case .kind(let kind): kind.title
        case .kinds([]): String(localized: "Standard")
        case .kinds(let kinds): kinds.map(\.title).joined(separator: " + ")
        case .list(_, let name): name
        }
    }
}

/// Ordre d'affichage des serveurs. La rotation garde toujours son propre ordre.
enum ServerSort: Int, CaseIterable, Identifiable {
    case rotation, name, country, latency, provider, score

    static let key = "serverSort"
    var id: Self { self }
    var title: String {
        switch self {
        case .rotation: String(localized: "Ordre de la rotation")
        case .name: String(localized: "Nom")
        case .country: String(localized: "Pays")
        case .latency: String(localized: "Temps de réponse")
        case .provider: String(localized: "Fournisseur")
        case .score: String(localized: "Note")
        }
    }
}

/// Parties de la liste des serveurs
enum ServerGrouping: Int, CaseIterable, Identifiable {
    case none, country, continent, provider, kind

    /// -1 : pas encore choisi, l'ancien réglage « Regrouper par pays » s'applique
    static let key = "serverGrouping"
    var id: Self { self }
    var title: String {
        switch self {
        case .none: String(localized: "Aucun")
        case .country: String(localized: "Pays")
        case .continent: String(localized: "Continent")
        case .provider: String(localized: "Fournisseur")
        case .kind: String(localized: "Type")
        }
    }
}

/// Classement des serveurs, sans jamais changer leur ordre : c'est celui de la rotation
struct ServerGroups {
    let servers: [Server]
    /// Pays de chaque serveur ("" : inconnu)
    let places: [UUID: String]
    /// Listes de l'utilisateur
    var lists: [ServerList] = []

    /// `frozen` : pays à garder pour ces serveurs, même si leur nom vient de changer
    init(_ servers: [Server], frozen: [UUID: String] = [:]) {
        self.servers = servers
        places = Dictionary(servers.map { ($0.id, frozen[$0.id] ?? countryCode(in: $0.name) ?? "") },
                            uniquingKeysWith: { first, _ in first })
    }

    func members(_ group: ServerGroup) -> [Server] {
        servers.filter { server in
            let place = places[server.id] ?? ""
            return switch group {
            case .all: true
            case .favorites: server.favorite
            case .continent(""): place.isEmpty || continentCode(place) == nil
            case .continent(let code): !place.isEmpty && continentCode(place) == code
            case .country(let code): !place.isEmpty && place == code
            case .unknown: place.isEmpty
            case .provider(let name): (server.provider ?? "") == name
            case .kind(let kind): server.kindList.contains(kind)
            case .kinds(let kinds): server.kindList == kinds
            case .list(let id, _): lists.first { $0.id == id }?.servers.contains(server.id) ?? false
            }
        }
    }

    /// Pays présents, par ordre alphabétique, puis les serveurs au pays inconnu
    var countries: [ServerGroup] {
        let codes = Set(places.values)
        return sorted(codes.filter { !$0.isEmpty }, by: countryName).map(ServerGroup.country)
            + (codes.contains("") ? [.unknown] : [])
    }

    /// Continents présents, par ordre alphabétique
    var continents: [ServerGroup] {
        sorted(Set(places.values.filter { !$0.isEmpty }.compactMap(continentCode))) {
            ServerGroup.continent($0).title
        }.map(ServerGroup.continent)
    }

    /// Continents présents, puis les serveurs sans continent
    var continentSections: [ServerGroup] {
        continents + (members(.continent("")).isEmpty ? [] : [.continent("")])
    }

    /// Fournisseurs présents, par ordre alphabétique, puis les serveurs au fournisseur inconnu
    var providers: [ServerGroup] {
        let names = Set(servers.map { $0.provider ?? "" })
        return names.filter { !$0.isEmpty }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map(ServerGroup.provider) + (names.contains("") ? [.provider("")] : [])
    }

    /// Types présents, dans l'ordre de `ServerKind`
    var kinds: [ServerGroup] {
        ServerKind.allCases.filter { kind in servers.contains { $0.kindList.contains(kind) } }.map(ServerGroup.kind)
    }

    /// Combinaisons de types présentes : chaque serveur n'est que dans une seule. Les standards à la fin.
    var kindSections: [ServerGroup] {
        let order = ServerKind.allCases
        let rank: ([ServerKind]) -> [Int] = { $0.isEmpty ? [order.count] : $0.compactMap(order.firstIndex) }
        return Set(servers.map(\.kindList)).sorted { rank($0).lexicographicallyPrecedes(rank($1)) }
            .map(ServerGroup.kinds)
    }

    /// Parties de la liste pour ce regroupement
    func sections(_ grouping: ServerGrouping) -> [ServerGroup] {
        switch grouping {
        case .none: [.all]
        case .country: countries
        case .continent: continentSections
        case .provider: providers
        case .kind: kindSections
        }
    }

    /// Ordre d'affichage. À égalité, l'ordre de la rotation est gardé.
    /// `names` : noms à garder pendant qu'un nom est modifié, pour que la ligne ne bouge pas
    func sorted(_ list: [Server], by sort: ServerSort, latencies: [UUID: Latency],
                names: [UUID: String] = [:], scores: [UUID: Double] = [:]) -> [Server] {
        guard sort != .rotation else { return list }
        func text(_ server: Server) -> String {
            switch sort {
            case .name: names[server.id] ?? server.name
            case .country: places[server.id].flatMap { $0.isEmpty ? nil : countryName($0) } ?? ""
            case .provider: server.provider ?? ""
            default: ""
            }
        }
        func latency(_ server: Server) -> (Int, Int) {
            switch latencies[server.id] {
            case .some(.time): (0, latencies[server.id]?.milliseconds ?? 0)
            case .some(.silent): (1, 0)
            case .some(.unreachable): (2, 0)
            case .none: (3, 0)
            }
        }
        return list.enumerated().sorted { a, b in
            if sort == .score {
                // Les mieux notés d'abord, les serveurs sans note à la fin
                let (x, y) = (scores[a.element.id] ?? -1, scores[b.element.id] ?? -1)
                if x != y { return x > y }
            } else if sort == .latency {
                let (x, y) = (latency(a.element), latency(b.element))
                if x != y { return x < y }
            } else {
                let (x, y) = (text(a.element), text(b.element))
                // Les inconnus à la fin
                if x.isEmpty != y.isEmpty { return !x.isEmpty }
                let order = x.compare(y, options: [.caseInsensitive, .numeric, .diacriticInsensitive], locale: french)
                if order != .orderedSame { return order == .orderedAscending }
            }
            return a.offset < b.offset
        }.map(\.element)
    }

    var hasFavorites: Bool { servers.contains(where: \.favorite) }

    /// Ce groupe, ou toute la liste s'il n'a plus aucun serveur
    func existing(_ group: ServerGroup) -> ServerGroup {
        // Une liste renommée garde sa place, avec son nouveau nom
        if case .list(let id, _) = group {
            guard let list = lists.first(where: { $0.id == id }) else { return .all }
            let current = ServerGroup.list(list.id, list.name)
            return members(current).isEmpty ? .all : current
        }
        return members(group).isEmpty ? .all : group
    }

    /// Listes de l'utilisateur qui ont au moins un serveur
    var listGroups: [ServerGroup] {
        lists.map { ServerGroup.list($0.id, $0.name) }.filter { !members($0).isEmpty }
    }

    private func sorted(_ codes: Set<String>, by name: (String) -> String) -> [String] {
        codes.sorted { name($0).compare(name($1), locale: french) == .orderedAscending }
    }
}

extension Library {
    enum RotationChange { case only, add, remove }

    /// Change les serveurs de la rotation en une seule fois, sans toucher à leur ordre
    mutating func setRotation(_ chosen: [Server], _ change: RotationChange) {
        let ids = Set(chosen.map(\.id))
        for index in servers.indices {
            let inside = ids.contains(servers[index].id)
            switch change {
            case .only: servers[index].enabled = inside
            case .add: if inside { servers[index].enabled = true }
            case .remove: if inside { servers[index].enabled = false }
            }
        }
    }
}

/// Contenu d'un menu de serveurs : les favoris d'abord, sans changer l'ordre du reste
struct FavoritesFirst<Item, ID: Hashable, Row: View>: View {
    let items: [Item]
    let id: KeyPath<Item, ID>
    let favorite: (Item) -> Bool
    @ViewBuilder let row: (Item) -> Row

    var body: some View {
        let favorites = items.filter(favorite)
        if favorites.isEmpty || favorites.count == items.count {
            ForEach(items, id: id, content: row)
        } else {
            Section("Favoris") { ForEach(favorites, id: id, content: row) }
            Section("Autres serveurs") { ForEach(items.filter { !favorite($0) }, id: id, content: row) }
        }
    }
}
