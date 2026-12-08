import Foundation

/// Test DNS par Internet : quels serveurs DNS le reste du monde voit vraiment.
/// Le Mac demande quelques noms inventés à bash.ws, qui note les serveurs DNS venus les chercher.
/// Seulement sur demande : la vérification habituelle, elle, reste sur ce Mac.
enum DNSTest {
    static let homeOrgKey = "homeOrg"
    private static let host = "bash.ws"

    struct Resolver: Equatable {
        let ip: String
        let org: String
        let country: String
    }

    private struct Entry: Decodable {
        let ip: String?
        let country_name: String?
        let asn: String?
        let type: String?
    }

    /// Numéro d'opérateur (AS1234) au début d'un nom comme « AS1234 Orange S.A. »
    static func asn(_ org: String?) -> String? {
        guard let first = org?.split(separator: " ").first, first.hasPrefix("AS") else { return nil }
        return String(first)
    }

    /// Nom lisible sans le numéro : « Orange S.A. »
    static func name(_ org: String) -> String {
        guard asn(org) != nil, let space = org.firstIndex(of: " ") else { return org }
        return String(org[org.index(after: space)...])
    }

    /// Lance le test. nil : le service n'a pas répondu.
    static func run() async -> [Resolver]? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, _) = try? await session.data(from: URL(string: "https://\(host)/id")!) else { return nil }
        let id = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // Un identifiant douteux ne doit pas finir dans un nom de domaine
        guard (8...64).contains(id.count), id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        await Task.detached {
            for index in 1...5 { lookup("\(index).\(id).\(host)") }
        }.value
        try? await Task.sleep(for: .seconds(1))
        guard let url = URL(string: "https://\(host)/dnsleak/test/\(id)?json"),
              let (result, _) = try? await session.data(from: url),
              let entries = try? JSONDecoder().decode([Entry].self, from: result) else { return nil }
        let resolvers = entries.filter { $0.type == "dns" }.compactMap { entry -> Resolver? in
            guard let ip = entry.ip else { return nil }
            return Resolver(ip: ip, org: entry.asn ?? "", country: entry.country_name ?? "")
        }
        return resolvers
    }

    /// Demande un nom au DNS du Mac, comme n'importe quelle app. La réponse ne compte pas.
    private static func lookup(_ name: String) {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var result: UnsafeMutablePointer<addrinfo>?
        if getaddrinfo(name, nil, &hints, &result) == 0, let result { freeaddrinfo(result) }
    }

    /// Juge le résultat. Fuite : un serveur DNS appartient à votre opérateur habituel.
    static func item(resolvers: [Resolver]?, connected: Bool, homeOrg: String?, exitOrg: String?) -> LeakItem {
        let title = String(localized: "DNS vus par Internet")
        guard let resolvers else {
            return LeakItem(title: title, detail: String(localized: "Le service de test (bash.ws) n'a pas répondu."), ok: nil)
        }
        guard !resolvers.isEmpty else {
            return LeakItem(title: title, detail: String(localized: "Aucun serveur DNS n'a été vu."), ok: nil)
        }
        // Un même opérateur peut avoir plusieurs serveurs : on les regroupe
        var groups: [(org: String, country: String, count: Int)] = []
        for resolver in resolvers {
            if let index = groups.firstIndex(where: { $0.org == resolver.org && $0.country == resolver.country }) {
                groups[index].count += 1
            } else {
                groups.append((resolver.org, resolver.country, 1))
            }
        }
        let list = groups.map { group in
            let name = group.org.isEmpty ? String(localized: "opérateur inconnu") : Self.name(group.org)
            let place = group.country.isEmpty ? "" : " – \(group.country)"
            return group.count > 1 ? "\(name)\(place) (×\(group.count))" : "\(name)\(place)"
        }.joined(separator: ", ")
        guard connected else { return LeakItem(title: title, detail: list + ".", ok: nil) }
        let home = asn(homeOrg), exit = asn(exitOrg)
        let leaking = home != nil && home != exit && resolvers.contains { asn($0.org) == home }
        if leaking {
            return LeakItem(title: title, detail: String(localized: "Votre opérateur habituel voit vos demandes : \(list)."), ok: false)
        }
        if home != nil, home != exit {
            return LeakItem(title: title, detail: String(localized: "Aucun ne vient de votre opérateur habituel : \(list)."), ok: true)
        }
        return LeakItem(title: title, detail: String(localized: "\(list). Opérateur sans VPN pas encore connu pour comparer."), ok: nil)
    }
}

extension Model {
    /// Vérification habituelle, plus le test DNS par Internet
    func checkLeaksOnline() async {
        guard !checkingLeaks else { return }
        let report = await checkLeaks()
        checkingLeaks = true
        defer { checkingLeaks = false }
        let connected = tunnelInterface != nil && currentID != nil && paused == nil
        let change = session
        let resolvers = await DNSTest.run()
        // Serveur changé pendant le test : le résultat ne dit rien du serveur actuel
        guard change == session else { return }
        let item = DNSTest.item(resolvers: resolvers, connected: connected,
                                homeOrg: UserDefaults.standard.string(forKey: DNSTest.homeOrgKey),
                                exitOrg: ip?.org)
        leakReport = LeakReport(date: report.date, items: report.items + [item])
    }
}
