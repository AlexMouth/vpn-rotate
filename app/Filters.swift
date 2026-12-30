import Foundation

// MARK: - Filtres de la page Serveurs

/// Ce qu'il faut savoir des serveurs pour les filtrer. Aucun affichage ici : tout est testé dans AppTests.
struct FilterData {
    let groups: ServerGroups
    let latencies: [UUID: Latency]
    /// Serveurs qui ne répondent plus depuis plusieurs jours
    let dead: Set<UUID>
    let duplicates: Set<UUID>

    init(_ groups: ServerGroups, latencies: [UUID: Latency] = [:], dead: Set<UUID> = [], duplicates: Set<UUID> = []) {
        self.groups = groups
        self.latencies = latencies
        self.dead = dead
        self.duplicates = duplicates
    }

    /// Sans mesure, ni « Répondent » ni le temps de réponse ne veulent dire quelque chose
    var measured: Bool { groups.servers.contains { latencies[$0.id] != nil } }
}

/// Filtres combinés : les choix d'un même groupe s'ajoutent (OU), les groupes se croisent (ET)
struct ServerFilters: Hashable {
    enum Facet: CaseIterable { case favorites, responding, time, rotation, continent, country, kind, provider, list }

    /// Temps de réponse proposés, en millisecondes. Le dernier veut dire « tous ».
    static let times = 10.0...300.0

    var favorites = false
    var responding = false
    var inRotation = false
    /// Temps de réponse à ne pas dépasser, nil : pas de limite
    var maxTime: Int?
    /// Choix cochés, dans l'ordre où ils l'ont été
    var chosen: [ServerGroup] = []
    var search = ""

    var active: Bool { self != ServerFilters() && (hasChoices || !words.isEmpty) }
    /// Au moins un filtre, sans compter la recherche
    var hasChoices: Bool { favorites || responding || inRotation || maxTime != nil || !chosen.isEmpty }
    var words: [String] { search.split(whereSeparator: \.isWhitespace).map(String.init) }

    static func facet(_ group: ServerGroup) -> Facet? {
        switch group {
        case .all: nil
        case .favorites: .favorites
        case .continent: .continent
        case .country, .unknown: .country
        case .provider: .provider
        case .kind, .kinds: .kind
        case .list: .list
        }
    }

    mutating func toggle(_ group: ServerGroup) {
        if let index = chosen.firstIndex(of: group) { chosen.remove(at: index) } else { chosen.append(group) }
    }

    /// Sans les choix qui n'existent plus : pays du dernier serveur retiré, liste supprimée…
    /// Une liste renommée reste cochée, avec son nouveau nom.
    func valid(in data: FilterData) -> ServerFilters {
        var copy = self
        copy.chosen = chosen.compactMap {
            let group = data.groups.existing($0)
            return group == .all ? nil : group
        }
        if !data.groups.hasFavorites { copy.favorites = false }
        if !data.measured { copy.responding = false; copy.maxTime = nil }
        return copy
    }

    /// Serveurs trouvés, dans l'ordre de la rotation. `except` : groupe à ignorer, pour compter ses choix.
    func members(_ data: FilterData, except: Facet? = nil) -> [Server] {
        let words = words
        let sets = Dictionary(grouping: chosen) { Self.facet($0) }.filter { $0.key != nil && $0.key != except }.values
        return data.groups.servers.filter { server in
            let time = data.latencies[server.id]?.milliseconds
            if favorites, except != .favorites, !server.favorite { return false }
            if inRotation, except != .rotation, !server.enabled { return false }
            if responding, except != .responding, time == nil || data.dead.contains(server.id) { return false }
            if let maxTime, except != .time, (time ?? .max) > maxTime { return false }
            return sets.allSatisfy { $0.contains { data.groups.contains(server, $0) } }
                && Self.matches(server, words, duplicate: data.duplicates.contains(server.id))
        }
    }

    /// Choix proposés pour un groupe. Un seul choix qui prend tous les serveurs ne filtre rien : il est caché.
    func choices(_ facet: Facet, _ data: FilterData) -> [ServerGroup] {
        let groups = data.groups
        let all: [ServerGroup] = switch facet {
        case .continent: groups.continentSections
        case .country: groups.countries
        case .kind: groups.kinds + (groups.members(.kinds([])).isEmpty ? [] : [.kinds([])])
        case .provider: groups.providers
        case .list: groups.listGroups
        default: []
        }
        if all.count == 1, !chosen.contains(all[0]), groups.members(all[0]).count == groups.servers.count { return [] }
        return all
    }

    /// Chaque mot cherché doit se retrouver dans le nom, le pays (français ou anglais), le type ou le fournisseur
    static func matches(_ server: Server, _ words: [String], duplicate: Bool = false) -> Bool {
        guard !words.isEmpty else { return true }
        let path = route(in: server.name)
        let codes = [path.entry, path.exit].compactMap { $0 }
        let languages = ["fr", "en"].map(Locale.init(identifier:))
        var fields = [server.name, server.provider ?? ""] + codes + codes.map(countryName)
        for language in languages { fields += codes.compactMap { language.localizedString(forRegionCode: $0) } }
        fields += server.kindList.flatMap { [$0.title, $0.rawValue] }
        if duplicate { fields.append(String(localized: "Doublon")) }
        return words.allSatisfy { word in fields.contains { $0.localizedStandardContains(word) } }
    }
}

extension ServerGroup {
    /// Nom sans drapeau, pour les filtres
    var plainTitle: String {
        if case .country(let code) = self { return countryName(code) }
        return title
    }
}
