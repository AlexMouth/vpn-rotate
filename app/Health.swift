import Foundation

/// Échecs d'affilée d'un serveur : sans connexion réussie entre deux, il ne répond peut-être plus du tout
struct ServerFailures: Codable, Equatable {
    var count: Int
    var since: Date
    var last: Date

    static let key = "serverFailures"
    /// Au moins ce nombre d'échecs…
    static let minimum = 3
    /// …étalés sur au moins deux jours : une panne passagère ne suffit pas
    static let span: TimeInterval = 2 * 86400

    var dead: Bool { count >= Self.minimum && last.timeIntervalSince(since) >= Self.span }

    static func load() -> [UUID: ServerFailures] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONDecoder().decode([String: ServerFailures].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    static func save(_ list: [UUID: ServerFailures]) {
        let stored = Dictionary(uniqueKeysWithValues: list.map { ($0.key.uuidString, $0.value) })
        UserDefaults.standard.set(try? JSONEncoder().encode(stored), forKey: key)
    }
}

extension Model {
    /// Un serveur a refusé de répondre. Compté seulement si un autre répond ensuite :
    /// sinon c'est plutôt la connexion Internet qui manquait.
    func noteUnreachable(_ name: String) {
        if !unconfirmedFailures.contains(name) { unconfirmedFailures.append(name) }
    }

    /// Aucun serveur n'a répondu : les échecs en attente ne disent rien des serveurs
    func forgetUnconfirmedFailures() { unconfirmedFailures = [] }

    /// Un serveur a répondu : son compteur repart de zéro, les échecs en attente comptent
    func noteConnected(_ name: String, now: Date = Date()) {
        let failed = unconfirmedFailures
        unconfirmedFailures = []
        let servers = library.servers
        func id(_ name: String) -> UUID? { servers.first { $0.name == name }?.id }
        var list = failures.filter { key, _ in servers.contains { $0.id == key } }
        if let working = id(name) { list[working] = nil }
        var newlyDead: [String] = []
        for other in failed where other != name {
            guard let key = id(other) else { continue }
            var entry = list[key] ?? ServerFailures(count: 0, since: now, last: now)
            let wasDead = entry.dead
            entry.count += 1
            entry.last = now
            list[key] = entry
            if entry.dead, !wasDead { newlyDead.append(other) }
        }
        if list != failures {
            failures = list
            ServerFailures.save(list)
        }
        guard !newlyDead.isEmpty, notifier.alerts else { return }
        notifier.post(newlyDead.count == 1 ? String(localized: "Un serveur ne répond plus")
                                           : String(localized: "\(newlyDead.count) serveurs ne répondent plus"),
                      String(localized: "\(newlyDead.joined(separator: ", ")) : aucune réponse depuis deux jours. Vous pouvez le sortir de la rotation dans la page Serveurs."),
                      id: "dead")
    }

    /// Serveurs de la rotation qui ne répondent plus
    var deadInRotation: [Server] {
        library.servers.filter { $0.enabled && failures[$0.id]?.dead == true }
    }

    /// Sort de la rotation les serveurs qui ne répondent plus
    func benchDeadServers() {
        let dead = Set(deadInRotation.map(\.id))
        for index in library.servers.indices where dead.contains(library.servers[index].id) {
            library.servers[index].enabled = false
        }
    }

    /// Le compteur repart de zéro, par exemple après avoir remplacé le fichier
    func forgetFailures(_ server: Server) {
        failures[server.id] = nil
        ServerFailures.save(failures)
    }
}
