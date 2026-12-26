import SwiftUI

/// Temps de réponse des serveurs
extension Model {
    /// Serveurs au temps de réponse le plus court (plusieurs si égalité).
    /// Vide s'il n'y a pas au moins deux serveurs mesurés à comparer.
    var fastest: [Server] {
        let measured = library.servers.filter { latencies[$0.id]?.milliseconds != nil }
        guard measured.count >= 2,
              let best = measured.compactMap({ latencies[$0.id]?.milliseconds }).min() else { return [] }
        return measured.filter { latencies[$0.id]?.milliseconds == best }
    }

    /// Mesure tous les serveurs de la liste, VPN arrêté : sinon le ping passerait par
    /// le tunnel (temps faussé) ou serait arrêté par le blocage hors VPN
    func measureLatencies() {
        guard !busy, !measuring, !library.servers.isEmpty else { return }
        refresh()
        guard !installed, tunnelInterface == nil else {
            message = String(localized: "Arrêtez d'abord le VPN : les temps de réponse se mesurent sans lui, sinon ils seraient faussés.")
            return
        }
        let cards: PingCards
        do {
            cards = try PingCards.current()
        } catch PingCards.Failure.otherVPN {
            message = String(localized: "Un autre VPN est actif : coupez-le pour mesurer les temps de réponse.")
            return
        } catch {
            message = String(localized: "Pas de connexion réseau : les temps de réponse ne peuvent pas être mesurés.")
            return
        }

        var hosts: [UUID: String] = [:]
        for server in library.servers {
            hosts[server.id] = Pinger.host(in: contents(folder.appendingPathComponent(server.file).path))
        }
        let servers = library.servers.map(\.id)
        let current = PingCancel()
        measurement = current
        measuring = true
        message = nil
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Pinger.measure(Set(hosts.values), cards: cards) { current.cancelled }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    // Une action a interrompu cette mesure : ses résultats ne valent rien
                    guard self.measurement === current else { return }
                    self.cancelMeasurement()
                    self.refresh()
                    guard !self.installed, self.tunnelInterface == nil,
                          (try? PingCards.current()) == cards else {
                        self.message = String(localized: "La connexion a changé pendant la mesure : recommencez.")
                        return
                    }
                    guard result.values.contains(where: { $0 != .unreachable }) else {
                        self.message = String(localized: "Aucun serveur n'a pu être mesuré : vérifiez la connexion Internet.")
                        return
                    }
                    // Un serveur a pu être retiré entre-temps
                    let kept = Set(self.library.servers.map(\.id))
                    var latencies: [UUID: Latency] = [:]
                    for id in servers where kept.contains(id) {
                        latencies[id] = hosts[id].flatMap { result[$0] } ?? .unreachable
                    }
                    self.latencies = latencies
                    self.latencyDate = latencies.isEmpty ? nil : Date()
                }
            }
        }
    }

    func cancelMeasurement() {
        measurement?.cancel()
        measurement = nil
        assign(\.measuring, false)
    }
}
