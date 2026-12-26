import SwiftUI

struct Server: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var enabled = true
    /// Pour retrouver le serveur plus vite : sans effet sur le VPN
    var favorite = false
    /// Fournisseur VPN ("" : inconnu, nil : pas encore deviné)
    var provider: String?
    /// Secure Core, P2P… (nil : pas encore deviné)
    var kinds: [ServerKind]?
    var file: String { "\(id.uuidString).conf" }
}

extension Server {
    // Sans ceci, une liste enregistrée avant l'ajout d'un champ serait illisible, donc perdue
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        favorite = try c.decodeIfPresent(Bool.self, forKey: .favorite) ?? false
        provider = try c.decodeIfPresent(String.self, forKey: .provider)
        // Un type inconnu (version plus récente) ne doit pas rendre toute la liste illisible : il est redeviné
        kinds = try? c.decodeIfPresent([ServerKind].self, forKey: .kinds)
    }
}

struct Library: Codable, Equatable {
    var servers: [Server] = []
    var minutes = 30
    var random = false
    /// Bloque le trafic hors du tunnel (pare-feu pf)
    var killSwitch = true
    /// Reste sur un seul serveur, sans rotation
    var single = false
    /// Serveur de ce mode, gardé quand on repasse en rotation
    var singleServer: UUID?

    init() {}

    // Les réglages enregistrés avant l'ajout d'un champ restent lisibles
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        servers = try c.decodeIfPresent([Server].self, forKey: .servers) ?? []
        minutes = try c.decodeIfPresent(Int.self, forKey: .minutes) ?? 30
        random = try c.decodeIfPresent(Bool.self, forKey: .random) ?? false
        killSwitch = try c.decodeIfPresent(Bool.self, forKey: .killSwitch) ?? true
        single = try c.decodeIfPresent(Bool.self, forKey: .single) ?? false
        singleServer = try c.decodeIfPresent(UUID.self, forKey: .singleServer)
    }

    /// Serveurs à installer, dans l'ordre : vpn01, vpn02…
    var selected: [Server] { servers.filter { single ? $0.id == singleServer : $0.enabled } }

    /// Seulement ce qui change le service : le reste n'a pas besoin d'être appliqué
    var service: Library {
        var result = self
        if single {
            result.servers = selected.map { Server(id: $0.id, name: $0.name) }
            result.minutes = 30
            result.random = false
        } else {
            result.singleServer = nil
            for index in result.servers.indices {
                result.servers[index].favorite = false
                result.servers[index].provider = nil
                result.servers[index].kinds = nil
            }
        }
        return result
    }
}

struct IPInfo: Decodable, Equatable {
    let ip: String
    let city: String?
    let country: String?
    let org: String?
    let loc: String?
}

/// Services qui donnent l'adresse publique : le second ne sert que si le premier ne répond pas
enum IPService: CaseIterable {
    case main, spare

    var url: URL {
        switch self {
        case .main: URL(string: "https://ipinfo.io/json")!
        case .spare: URL(string: "https://ipwho.is/")!
        }
    }

    func decode(_ data: Data) throws -> IPInfo {
        guard self == .spare else { return try JSONDecoder().decode(IPInfo.self, from: data) }
        struct Reply: Decodable {
            struct Network: Decodable { let asn: Int?; let org: String? }
            let success: Bool
            let ip: String
            let city, country_code: String?
            let latitude, longitude: Double?
            let connection: Network?
        }
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.success else { throw URLError(.badServerResponse) }
        // Même présentation que le premier service : « AS13335 Cloudflare », « 48.85,2.35 »
        let org = [reply.connection?.asn.map { "AS\($0)" }, reply.connection?.org].compactMap { $0 }.joined(separator: " ")
        var loc: String?
        if let latitude = reply.latitude, let longitude = reply.longitude { loc = "\(latitude),\(longitude)" }
        return IPInfo(ip: reply.ip, city: reply.city, country: reply.country_code, org: org.isEmpty ? nil : org, loc: loc)
    }

    static func fetch(with session: URLSession) async throws -> (IPInfo, IPService) {
        var failure: Error = URLError(.unknown)
        for service in allCases {
            var request = URLRequest(url: service.url)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            request.timeoutInterval = service == .main ? 8 : 5
            do {
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                return (try service.decode(data), service)
            } catch {
                failure = error
                // Mac hors ligne : le second service ne répondrait pas non plus
                if (error as? URLError)?.code == .notConnectedToInternet { break }
            }
        }
        throw failure
    }
}

/// Cumul enregistré par stats.sh pour un serveur
struct ServerStat: Identifiable, Equatable {
    let id: String
    var name: String
    var seconds: Double = 0
    var received: Int64 = 0
    var sent: Int64 = 0
    var bytes: Int64 { received + sent }
}

struct Sample: Identifiable {
    let id: Int
    let down: Double
    let up: Double
}

/// Données du tunnel depuis la connexion au serveur en cours
struct Connection {
    let start: Date
    /// Octets reçus et envoyés au dernier relevé de WireGuard
    var recorded: (UInt64, UInt64)
    /// Mesuré sur la carte réseau depuis ce relevé
    var since: (UInt64, UInt64) = (0, 0)
    var received: UInt64 = 0
    var sent: UInt64 = 0

    mutating func update(recorded new: (UInt64, UInt64), traffic: (UInt64, UInt64)) {
        if new == recorded {
            since = (since.0 + traffic.0, since.1 + traffic.1)
        } else {
            recorded = new
            since = (0, 0)
        }
        // Un total affiché ne recule pas quand le relevé corrige l'estimation
        received = max(received, recorded.0 + since.0)
        sent = max(sent, recorded.1 + since.1)
    }
}

/// Compteurs d'octets (64 bits) des cartes réseau "en*". Les compteurs 32 bits de
/// getifaddrs repartent de zéro tous les 4 Go et obligeaient à relever chaque seconde.
func byteCounters() -> [String: (UInt64, UInt64)] {
    var result: [String: (UInt64, UInt64)] = [:]
    var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
    var length = 0
    guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return result }
    // Marge si une interface apparaît entre les deux appels
    length += 512
    var buffer = [UInt8](repeating: 0, count: length)
    guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return result }
    buffer.withUnsafeBytes { raw in
        let header = MemoryLayout<if_msghdr2>.size
        var offset = 0
        while offset + MemoryLayout<if_msghdr>.size <= length {
            let message = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
            let size = Int(message.ifm_msglen)
            guard size > 0 else { break }
            defer { offset += size }
            guard Int32(message.ifm_type) == RTM_IFINFO2,
                  offset + header + MemoryLayout<sockaddr_dl>.size <= length else { continue }
            let info = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
            // Le nom de l'interface suit l'en-tête, dans l'adresse de lien
            let link = raw.loadUnaligned(fromByteOffset: offset + header, as: sockaddr_dl.self)
            let start = offset + header + MemoryLayout.offset(of: \sockaddr_dl.sdl_data)!
            guard start + Int(link.sdl_nlen) <= length else { continue }
            let name = String(decoding: raw[start..<start + Int(link.sdl_nlen)], as: UTF8.self)
            guard name.hasPrefix("en") else { continue }
            result[name] = (info.ifm_data.ifi_ibytes, info.ifm_data.ifi_obytes)
        }
    }
    return result
}

/// Octets passés entre deux lectures des compteurs
func traffic(from old: [String: (UInt64, UInt64)], to new: [String: (UInt64, UInt64)],
             seconds: TimeInterval) -> (UInt64, UInt64) {
    // Au-delà de 12 Gbit/s, l'écart vient d'une interface recréée, pas du trafic
    let limit = max(seconds, 1) * 1.5e9
    var received: UInt64 = 0, sent: UInt64 = 0
    for (name, value) in new {
        guard let before = old[name] else { continue }
        // Un compteur qui recule : interface recréée, rien à compter
        if value.0 >= before.0, Double(value.0 - before.0) < limit { received += value.0 - before.0 }
        if value.1 >= before.1, Double(value.1 - before.1) < limit { sent += value.1 - before.1 }
    }
    return (received, sent)
}

/// Empreinte d'un fichier : évite de le relire tant qu'il n'a pas changé
struct FileStamp: Equatable {
    var seconds = 0, nanoseconds = 0
    var size: off_t = 0
    var inode: ino_t = 0

    init(_ path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return }
        seconds = info.st_mtimespec.tv_sec
        nanoseconds = info.st_mtimespec.tv_nsec
        size = info.st_size
        inode = info.st_ino
    }
}

/// Ce qui change chaque seconde, à part : seule la carte de débit se redessine
@MainActor
final class Live: ObservableObject {
    private(set) var samples: [Sample] = []
    private(set) var connection: Connection?
    /// Fenêtre cachée : les mesures continuent, plus espacées, sans rien redessiner
    var visible = true {
        didSet {
            guard visible != oldValue else { return }
            // Le graphique repart de zéro : des points pris toutes les 30 s n'y ont pas leur place
            if visible { objectWillChange.send() } else { samples = [] }
        }
    }

    /// `oldest` : les relevés jusqu'à ce numéro sortent de la fenêtre affichée
    func record(_ sample: Sample?, oldest: Int, connection: Connection?) {
        let count = samples.count
        if let sample { samples.append(sample) }
        samples.removeAll { $0.id <= oldest }
        let changed = sample != nil || samples.count != count
            || connection?.start != self.connection?.start
            || connection?.received != self.connection?.received || connection?.sent != self.connection?.sent
        self.connection = connection
        // Rien de neuf : rien à redessiner
        if visible, changed { objectWillChange.send() }
    }
}

/// Pause demandée. Dates passées : elle est finie, la reprise n'a pas encore commencé.
struct Pause: Equatable {
    let start: Date
    let end: Date

    static let over = Pause(start: .distantPast, end: .distantPast)

    /// Mêmes vérifications que pause_active dans net.sh, sauf le redémarrage du Mac :
    /// un fichier vide, illisible ou incorrect veut dire que le VPN doit reprendre.
    init(file text: String, now: Date = Date()) {
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard parts.count == 3, let start = Int(parts[0]), let end = Int(parts[1]),
              start > 0, end > start, end - start <= 3600,
              TimeInterval(start) <= now.timeIntervalSince1970 else { self = .over; return }
        self.init(start: Date(timeIntervalSince1970: TimeInterval(start)),
                  end: Date(timeIntervalSince1970: TimeInterval(end)))
    }

    private init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }
}

/// Tunnel monté dont le serveur ne répond pas encore
struct WaitingTunnel: Equatable {
    let id: String
    let interface: String
    let since: Date
}
