import SwiftUI

/// Adresse IP publique
extension Model {
    /// Après un changement de serveur, prévient si l'adresse publique est restée la même :
    /// certains serveurs partagent une adresse, et la rotation ne sert alors à rien
    private func compareAddress(_ address: String, server: String?, session change: Date?) {
        guard let server, let change else { assign(\.sameIP, false); return }
        guard lastVPNAddress?.session != change else { return }
        var same = false
        if let last = lastVPNAddress, last.server != server, last.ip == address, interval > 0 {
            same = true
            if notifier.alerts {
                let name = activeNames[server] ?? server, before = activeNames[last.server] ?? last.server
                notifier.post(String(localized: "Adresse IP inchangée"),
                              String(localized: "\(name) sort avec la même adresse que \(before) (\(address))."), id: "same-ip")
            }
        }
        assign(\.sameIP, same)
        lastVPNAddress = (change, server, address)
    }

    func fetchIP() async {
        let server = currentID, change = session, wasInstalled = installed
        // Même serveur qu'une requête en cours : sa réponse suffira
        let key = "\(server ?? "")|\(change?.timeIntervalSince1970 ?? 0)"
        guard fetchingIP != key else { return }
        fetchingIP = key
        defer { if fetchingIP == key { fetchingIP = nil } }
        lastIPFetch = Date()
        // Session neuve : pas de connexion réutilisée d'avant le changement
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (info, service) = try await IPService.fetch(with: session)
            // Réponse obtenue pendant un changement : on ne sait pas par où elle est passée
            guard server == currentID, change == self.session else { return }
            assign(\.ip, info)
            assign(\.ipChange, change)
            assign(\.ipError, false)
            compareAddress(info.ip, server: server, session: change)
            if let server { recordIP(info, server: activeNames[server] ?? server) }
            if server != nil { autoCheckLeaks(session: change) }
            if let server, let name = activeNames[server], let location = info.loc, serverLocations[name] != location,
               // Les deux services ne placent pas un serveur au même point : le premier garde la main
               service == .main || serverLocations[name] == nil {
                serverLocations[name] = location
                UserDefaults.standard.set(serverLocations, forKey: "serverLocations")
            }
            if !wasInstalled, !installed, !busy, server == nil, let location = info.loc {
                homeLocation = location
                UserDefaults.standard.set(location, forKey: "homeLocation")
            }
            // Adresse sans VPN, pour la vérification des fuites
            if !wasInstalled, !installed, !busy, server == nil, tunnelInterface == nil {
                UserDefaults.standard.set(info.ip, forKey: "homeIP")
                if let org = info.org { UserDefaults.standard.set(org, forKey: DNSTest.homeOrgKey) }
            }
        } catch {
            guard server == currentID, change == self.session else { return }
            assign(\.ip, nil)
            assign(\.ipError, true)
        }
    }
}
