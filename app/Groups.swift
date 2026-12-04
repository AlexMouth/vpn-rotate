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

    var title: String {
        switch self {
        case .all: String(localized: "Tous les serveurs")
        case .favorites: "Favoris"
        case .continent(let code): french.localizedString(forRegionCode: code) ?? code
        case .country(let code): "\(flag(code)) \(countryName(code))"
        case .unknown: "Pays inconnu"
        }
    }
}

/// Classement des serveurs, sans jamais changer leur ordre : c'est celui de la rotation
struct ServerGroups {
    let servers: [Server]
    /// Pays de chaque serveur ("" : inconnu)
    let places: [UUID: String]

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
            case .continent(let code): !place.isEmpty && continentCode(place) == code
            case .country(let code): !place.isEmpty && place == code
            case .unknown: place.isEmpty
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

    var hasFavorites: Bool { servers.contains(where: \.favorite) }

    /// Ce groupe, ou toute la liste s'il n'a plus aucun serveur
    func existing(_ group: ServerGroup) -> ServerGroup { members(group).isEmpty ? .all : group }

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
