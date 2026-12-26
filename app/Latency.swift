import Foundation
import SystemConfiguration

/// Temps de réponse d'un serveur au ping
enum Latency: Equatable {
    /// Temps médian en millisecondes
    case time(Double)
    /// Beaucoup de serveurs ignorent le ping : cela ne veut pas dire qu'ils sont en panne
    case silent
    /// Adresse introuvable, ou impossible à joindre avec la connexion actuelle
    case unreachable

    /// Arrondi affiché. C'est lui qui départage les serveurs : en dessous, l'écart n'a pas de sens.
    var milliseconds: Int? {
        if case .time(let value) = self { return max(1, Int(value.rounded())) }
        return nil
    }
}

/// Cartes réseau utilisées pour la mesure
struct PingCards: Equatable {
    var v4: UInt32?
    var v6: UInt32?

    enum Failure: Error { case noNetwork, otherVPN }

    /// Les cartes principales. Celle d'un autre VPN fausserait la mesure : elle est refusée.
    static func current() throws -> PingCards {
        func card(_ family: String) throws -> UInt32? {
            let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/\(family)" as CFString)
            guard let name = (state as? [String: Any])?["PrimaryInterface"] as? String else { return nil }
            if ["utun", "ppp", "ipsec"].contains(where: name.hasPrefix) { throw Failure.otherVPN }
            let index = if_nametoindex(name)
            return index == 0 ? nil : index
        }
        let cards = PingCards(v4: try card("IPv4"), v6: try card("IPv6"))
        if cards.v4 == nil, cards.v6 == nil { throw Failure.noNetwork }
        return cards
    }
}

/// Permet d'arrêter une mesure en cours depuis un autre fil
final class PingCancel: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func cancel() {
        lock.lock()
        value = true
        lock.unlock()
    }
}

/// Mesure le temps de réponse de plusieurs serveurs, sans droits administrateur.
/// Les pings sortent directement par la carte réseau : le VPN doit être arrêté.
enum Pinger {
    private static let rounds = 5
    /// Au-delà, la réponse est comptée comme perdue
    private static let timeout: UInt64 = 1_000_000_000
    /// Écart entre deux envois, pour ne pas fausser les temps par une rafale
    private static let spacing: UInt64 = 4_000_000
    private static let pause: UInt32 = 200_000
    private static let resolveTimeout = 5.0

    /// Seule ligne lue dans le fichier .conf : celle du serveur. La clé privée n'est pas utilisée.
    static func host(in text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "#", omittingEmptySubsequences: false)[0]
                .split(separator: "=", maxSplits: 1)
            guard parts.count == 2,
                  parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "endpoint" else { continue }
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("[") {
                guard let end = value.firstIndex(of: "]") else { return nil }
                return String(value[value.index(after: value.startIndex)..<end])
            }
            guard let colon = value.lastIndex(of: ":"), colon != value.startIndex else { return nil }
            return String(value[..<colon])
        }
        return nil
    }

    /// Bloque le fil appelant une dizaine de secondes, un peu plus avec des centaines de serveurs.
    /// `cancelled` est consulté régulièrement, sauf pendant la recherche des adresses.
    static func measure(_ hosts: Set<String>, cards: PingCards,
                        cancelled: () -> Bool) -> [String: Latency] {
        let addresses = resolve(hosts, cards: cards)
        var result = Dictionary(uniqueKeysWithValues: hosts.map { ($0, Latency.unreachable) })
        guard !addresses.isEmpty, !cancelled() else { return result }

        // Plusieurs serveurs peuvent partager la même adresse : un seul ping suffit
        let targets = Array(Set(addresses.values))
        let v4 = targets.contains { !$0.isV6 } ? Socket(v6: false, card: cards.v4) : nil
        let v6 = targets.contains { $0.isV6 } ? Socket(v6: true, card: cards.v6) : nil
        var samples = [[Double]](repeating: [], count: targets.count)
        var sent = Set<Int>()
        var sequence: UInt16 = 0

        for round in 0..<rounds {
            if round > 0 { usleep(pause) }
            var waiting: [UInt16: (target: Int, time: UInt64)] = [:]

            // Relève les réponses jusqu'à `end`, ou jusqu'à la dernière attendue
            func receive(until end: UInt64, stopWhenDone: Bool) {
                while !(stopWhenDone && waiting.isEmpty) {
                    let now = clock()
                    guard now < end else { return }
                    var polls = [v4, v6].compactMap { $0 }.map { pollfd(fd: $0.fd, events: Int16(POLLIN), revents: 0) }
                    let wait = min(Int32((end - now) / 1_000_000) + 1, 100)
                    let ready = poll(&polls, nfds_t(polls.count), wait)
                    if cancelled() { return }
                    guard ready > 0 else { continue }
                    let time = clock()
                    for socket in [v4, v6].compactMap({ $0 }) {
                        while let reply = socket.receive() {
                            guard let entry = waiting.removeValue(forKey: reply) else { continue }
                            let elapsed = time - min(time, entry.time)
                            if elapsed <= timeout { samples[entry.target].append(Double(elapsed) / 1_000_000) }
                        }
                    }
                }
            }

            for index in targets.indices.shuffled() {
                guard !cancelled(), let socket = targets[index].isV6 ? v6 : v4 else { continue }
                sequence &+= 1
                let time = clock()
                if socket.send(to: targets[index], sequence: sequence) {
                    waiting[sequence] = (index, time)
                    sent.insert(index)
                }
                receive(until: clock() + spacing, stopWhenDone: false)
            }
            receive(until: clock() + timeout, stopWhenDone: true)
            if cancelled() { return result }
        }

        for (host, address) in addresses {
            guard let index = targets.firstIndex(of: address), sent.contains(index) else { continue }
            let values = samples[index].sorted()
            // Une seule réponse sur cinq ne permet pas de comparer
            result[host] = values.count >= 2 ? .time(median(values)) : .silent
        }
        return result
    }

    // MARK: Pertes

    /// 100 pings : une perte compte pour 1 %
    private static let lossPings = 100
    private static let lossInterval: UInt64 = 60_000_000

    /// Part des pings restés sans réponse, par le chemin normal du Mac : donc à travers le VPN s'il est en marche.
    /// Bloque le fil appelant 6 à 7 secondes. nil : impossible à dire.
    static func loss(to host: String, pings: Int = lossPings, cancelled: () -> Bool) -> Double? {
        // Aucune carte imposée : ces numéros disent seulement que les deux sortes d'adresses conviennent
        guard let address = lookup(host, cards: PingCards(v4: 0, v6: 0)),
              let socket = Socket(v6: address.isV6) else { return nil }
        var waiting: [UInt16: UInt64] = [:]
        var sent = 0, received = 0

        func receive(until end: UInt64, stopWhenDone: Bool) {
            while !(stopWhenDone && waiting.isEmpty), !cancelled() {
                let now = clock()
                guard now < end else { return }
                var polls = [pollfd(fd: socket.fd, events: Int16(POLLIN), revents: 0)]
                guard poll(&polls, 1, min(Int32((end - now) / 1_000_000) + 1, 100)) > 0 else { continue }
                let time = clock()
                while let reply = socket.receive() {
                    guard let start = waiting.removeValue(forKey: reply) else { continue }
                    if time - min(time, start) <= timeout { received += 1 }
                }
            }
        }

        for index in 0..<pings {
            let time = clock()
            if socket.send(to: address, sequence: UInt16(index)) {
                waiting[UInt16(index)] = time
                sent += 1
            }
            receive(until: time + lossInterval, stopWhenDone: false)
            if cancelled() { return nil }
        }
        receive(until: clock() + timeout, stopWhenDone: true)
        // Le Mac n'a pas pu en envoyer assez : la mesure ne vaut rien
        guard !cancelled(), sent * 2 >= pings else { return nil }
        return lossShare(sent: sent, received: received)
    }

    /// Au-delà de la moitié de pertes, un téléchargement serait impossible : c'est que les pings sont filtrés en route
    static func lossShare(sent: Int, received: Int) -> Double? {
        guard sent > 0, received * 2 >= sent else { return nil }
        return Double(sent - min(sent, received)) / Double(sent)
    }

    private static func median(_ sorted: [Double]) -> Double {
        let middle = sorted.count / 2
        return sorted.count % 2 == 1 ? sorted[middle] : (sorted[middle - 1] + sorted[middle]) / 2
    }

    private static func clock() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    // MARK: Adresses

    private struct Address: Hashable {
        let bytes: Data
        let isV6: Bool
    }

    /// Tous les noms en même temps : un nom introuvable peut prendre plus de 30 secondes
    private static func resolve(_ hosts: Set<String>, cards: PingCards) -> [String: Address] {
        let lock = NSLock()
        let group = DispatchGroup()
        var found: [String: Address] = [:]
        for host in hosts {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                let address = lookup(host, cards: cards)
                lock.lock()
                found[host] = address
                lock.unlock()
            }
        }
        _ = group.wait(timeout: .now() + resolveTimeout)
        lock.lock()
        defer { lock.unlock() }
        return found
    }

    /// L'IPv4 d'abord, comme rotate.sh, si la connexion le permet
    private static func lookup(_ host: String, cards: PingCards) -> Address? {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_DGRAM
        var list: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return nil }
        defer { freeaddrinfo(list) }
        var v6: Address?
        var next = list
        while let info = next?.pointee {
            next = info.ai_next
            guard let pointer = info.ai_addr else { continue }
            let bytes = Data(bytes: pointer, count: Int(info.ai_addrlen))
            if info.ai_family == AF_INET, cards.v4 != nil { return Address(bytes: bytes, isV6: false) }
            if info.ai_family == AF_INET6, cards.v6 != nil, v6 == nil { v6 = Address(bytes: bytes, isV6: true) }
        }
        return v6
    }

    // MARK: Ping

    private final class Socket {
        let fd: Int32
        private let v6: Bool
        /// Reconnaît nos réponses : celles d'un autre programme peuvent aussi arriver ici
        private let token = (0..<16).map { _ in UInt8.random(in: 0...255) }

        /// Par le chemin normal du Mac, VPN compris
        init?(v6: Bool) {
            fd = socket(v6 ? AF_INET6 : AF_INET, SOCK_DGRAM, v6 ? IPPROTO_ICMPV6 : IPPROTO_ICMP)
            self.v6 = v6
            // deinit ferme fd, même si l'initialisation échoue ici
            guard fd >= 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
        }

        /// Par cette carte seulement. Sans carte, rien n'est envoyé : la mesure pourrait passer par un tunnel
        convenience init?(v6: Bool, card: UInt32?) {
            guard var card else { return nil }
            self.init(v6: v6)
            let bound = v6
                ? setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &card, socklen_t(MemoryLayout<UInt32>.size))
                : setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &card, socklen_t(MemoryLayout<UInt32>.size))
            guard bound == 0 else { return nil }
        }

        deinit {
            if fd >= 0 { close(fd) }
        }

        func send(to address: Address, sequence: UInt16) -> Bool {
            var packet: [UInt8] = [v6 ? 128 : 8, 0, 0, 0, token[0], token[1],
                                   UInt8(sequence >> 8), UInt8(sequence & 0xff)] + token
            // En IPv6, macOS calcule lui-même la somme de contrôle
            if !v6 {
                let sum = Self.checksum(packet)
                packet[2] = UInt8(sum >> 8)
                packet[3] = UInt8(sum & 0xff)
            }
            return address.bytes.withUnsafeBytes { raw in
                guard let target = raw.baseAddress?.assumingMemoryBound(to: sockaddr.self) else { return false }
                return sendto(fd, packet, packet.count, 0, target, socklen_t(raw.count)) == packet.count
            }
        }

        /// Numéro de la prochaine réponse à un de nos pings, nil s'il n'y en a plus
        func receive() -> UInt16? {
            var buffer = [UInt8](repeating: 0, count: 2048)
            while true {
                let count = recv(fd, &buffer, buffer.count, 0)
                guard count > 0 else { return nil }
                // En IPv4, la réponse arrive avec son en-tête IP
                let start = !v6 && buffer[0] >> 4 == 4 ? Int(buffer[0] & 0x0f) * 4 : 0
                guard count >= start + 8 + token.count, buffer[start] == (v6 ? 129 : 0),
                      Array(buffer[(start + 8)..<(start + 8 + token.count)]) == token else { continue }
                return UInt16(buffer[start + 6]) << 8 | UInt16(buffer[start + 7])
            }
        }

        private static func checksum(_ packet: [UInt8]) -> UInt16 {
            var sum: UInt32 = 0
            for index in stride(from: 0, to: packet.count, by: 2) {
                sum += UInt32(packet[index]) << 8 | UInt32(packet[index + 1])
            }
            while sum > 0xffff { sum = (sum >> 16) + (sum & 0xffff) }
            return ~UInt16(sum)
        }
    }
}
