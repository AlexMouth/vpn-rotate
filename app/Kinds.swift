import Foundation

// MARK: - Fournisseur et type de serveur

/// Type de serveur, comme les classent les fournisseurs VPN
enum ServerKind: String, Codable, CaseIterable, Identifiable {
    case secureCore, p2p, tor, streaming, free

    var id: Self { self }

    var title: String {
        switch self {
        case .secureCore: "Secure Core"
        case .p2p: "P2P"
        case .tor: "Tor"
        case .streaming: "Streaming"
        case .free: String(localized: "Gratuit")
        }
    }

    var symbol: String {
        switch self {
        case .secureCore: "lock.shield"
        case .p2p: "arrow.up.arrow.down"
        case .tor: "circle.circle"
        case .streaming: "play.tv"
        case .free: "gift"
        }
    }
}

/// Ce que le nom du serveur et son fichier .conf laissent deviner. Rien ne part sur Internet.
enum ServerTraits {
    /// Fournisseurs reconnus : un mot de l'adresse du serveur, ou le DNS qu'ils donnent dans le tunnel
    private static let known: [(name: String, words: [String], dns: [String])] = [
        ("Proton VPN", ["protonvpn", "proton.me"], ["10.2.0.1"]),
        ("Mullvad", ["mullvad"], ["10.64.0.1"]),
        ("Surfshark", ["surfshark"], []),
        ("Windscribe", ["windscribe"], []),
        ("IVPN", ["ivpn"], []),
        ("AirVPN", ["airvpn", "airdns"], []),
        ("AzireVPN", ["azirevpn", "azire"], []),
        ("NordVPN", ["nordvpn"], []),
    ]

    /// Fournisseurs proposés quand on le choisit à la main
    static var knownNames: [String] { known.map(\.name) }

    /// Nom du fournisseur, "" s'il n'est pas reconnu
    static func provider(name: String, config: String) -> String {
        let text = config.lowercased()
        let dns = values(of: "DNS", in: config)
        for provider in known {
            if provider.words.contains(where: { text.contains($0) || name.lowercased().contains($0) })
                || provider.dns.contains(where: dns.contains) {
                return provider.name
            }
        }
        // Fichiers Proton : options propres à Proton écrites en commentaire
        if text.contains("# netshield") || text.contains("# vpn accelerator") { return "Proton VPN" }
        return ""
    }

    /// Types reconnus, dans l'ordre de `ServerKind`
    static func kinds(name: String, config: String) -> [ServerKind] {
        // Nom donné par le fournisseur, écrit en commentaire sous [Peer] (« CH-DE#9 » chez Proton)
        let labels = [name] + comments(after: "[Peer]", in: config)
        var found = Set<ServerKind>()
        for label in labels {
            if route(in: label).entry != nil { found.insert(.secureCore) }
            if hasWord("TOR", in: label) { found.insert(.tor) }
            if hasWord("FREE", in: label) { found.insert(.free) }
            if hasWord("P2P", in: label) { found.insert(.p2p) }
        }
        // Proton n'ouvre le partage de port que sur ses serveurs P2P
        if config.range(of: "(?im)^\\s*#\\s*NAT-PMP[^=]*=\\s*on\\b", options: .regularExpression) != nil {
            found.insert(.p2p)
        }
        return ServerKind.allCases.filter(found.contains)
    }

    /// Mot entier, en majuscules ou non : « TOR » dans « CH-TOR#1 », pas dans « Toronto »
    /// Empreinte du serveur distant : sa clé publique et son adresse, lues dans [Peer].
    /// Deux fichiers avec la même empreinte mènent au même serveur. "" si introuvable.
    /// La clé privée ([Interface]) n'est jamais lue.
    static func peer(config: String) -> String {
        guard let key = values(of: "PublicKey", in: config).first, !key.isEmpty else { return "" }
        let endpoint = values(of: "Endpoint", in: config).first?.lowercased() ?? ""
        return key + "|" + endpoint
    }

    private static func hasWord(_ word: String, in text: String) -> Bool {
        text.range(of: "(?<![A-Za-z])\(word)(?![A-Za-z])", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Valeurs d'une ligne « Clé = a, b » du fichier
    private static func values(of key: String, in config: String) -> [String] {
        config.split(whereSeparator: \.isNewline).flatMap { line -> [String] in
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(key) == .orderedSame
            else { return [] }
            return parts[1].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }

    /// Commentaires de la section donnée (sans les clés, qui ne sont jamais en commentaire)
    private static func comments(after section: String, in config: String) -> [String] {
        var inside = false
        var result: [String] = []
        for line in config.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { inside = trimmed == section; continue }
            if inside, trimmed.hasPrefix("#") {
                let comment = trimmed.dropFirst().trimmingCharacters(in: .whitespaces)
                // Une ligne « clé = valeur » en commentaire n'est pas un nom de serveur
                if !comment.contains("=") { result.append(comment) }
            }
        }
        return result
    }
}

extension Server {
    /// Remplit ce qui n'a jamais été deviné, sans toucher à ce qui a été choisi à la main
    mutating func describe(config: String) {
        if provider == nil { provider = ServerTraits.provider(name: name, config: config) }
        if kinds == nil { kinds = ServerTraits.kinds(name: name, config: config) }
    }

    var kindList: [ServerKind] { kinds ?? [] }
}

