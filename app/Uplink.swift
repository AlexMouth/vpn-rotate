import Foundation
import SystemConfiguration

/// Connexion du Mac par laquelle passe le VPN
enum Uplink: Equatable {
    case cable, wifi

    var title: String {
        switch self {
        case .cable: String(localized: "Câble")
        case .wifi: "Wi-Fi"
        }
    }

    var symbol: String {
        switch self {
        case .cable: "cable.connector"
        case .wifi: "wifi"
        }
    }
}

/// Retrouve la connexion utilisée par le VPN, sans droits administrateur
struct UplinkReader {
    /// Dernière carte reconnue. Son numéro change si elle est débranchée puis rebranchée.
    private var known: (index: UInt32, type: Uplink)?

    /// nil : connexion inconnue ou d'un autre type, rien n'est affiché
    mutating func read() -> Uplink? {
        let routes = serverInterfaces()
        // Pas de route vers le serveur : le tunnel ne prend pas tout le trafic
        // et le serveur est joint par la connexion principale
        let index = routes.isEmpty ? primaryInterface() : routes.count == 1 ? routes.first : nil
        guard let index, index != 0 else { return nil }
        if let known, known.index == index { return known.type }
        known = Self.type(of: index).map { (index, $0) }
        return known?.type
    }

    /// Cartes des routes fixes vers une seule adresse, en passant par un routeur : c'est ainsi
    /// que wg-quick joint le serveur. Sans réseau, il la fait pointer vers lo0, sans type connu.
    /// Un autre logiciel peut en créer aussi : si les cartes diffèrent, on ne peut pas trancher.
    private func serverInterfaces() -> Set<UInt32> {
        var result: Set<UInt32> = []
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_FLAGS, RTF_STATIC]
        var length = 0
        guard sysctl(&mib, 6, nil, &length, nil, 0) == 0, length > 0 else { return result }
        // Marge si une route apparaît entre les deux appels
        length += 1024
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 6, &buffer, &length, nil, 0) == 0 else { return result }
        let wanted = RTF_UP | RTF_GATEWAY | RTF_HOST | RTF_STATIC
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<rt_msghdr>.size <= length {
                let message = raw.loadUnaligned(fromByteOffset: offset, as: rt_msghdr.self)
                guard message.rtm_msglen > 0 else { break }
                offset += Int(message.rtm_msglen)
                // RTF_IFSCOPE : route réservée à une carte, pas celle du serveur
                guard message.rtm_flags & (wanted | RTF_IFSCOPE) == wanted else { continue }
                let index = UInt32(message.rtm_index)
                if let name = Self.name(of: index), !name.hasPrefix("utun") { result.insert(index) }
            }
        }
        return result
    }

    private func primaryInterface() -> UInt32? {
        for family in ["IPv4", "IPv6"] {
            let state = SCDynamicStoreCopyValue(nil, "State:/Network/Global/\(family)" as CFString)
            if let name = (state as? [String: Any])?["PrimaryInterface"] as? String { return if_nametoindex(name) }
        }
        return nil
    }

    private static func name(of index: UInt32) -> String? {
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
        return if_indextoname(index, &name) == nil ? nil : String(cString: name)
    }

    /// Le type vient de macOS : les numéros (en0, en12…) ne disent rien de la carte
    private static func type(of index: UInt32) -> Uplink? {
        guard let name = name(of: index),
              let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface],
              let card = all.first(where: { SCNetworkInterfaceGetBSDName($0) as String? == name }),
              let type = SCNetworkInterfaceGetInterfaceType(card) else { return nil }
        if type == kSCNetworkInterfaceTypeIEEE80211 { return .wifi }
        if type == kSCNetworkInterfaceTypeEthernet { return .cable }
        return nil
    }
}
