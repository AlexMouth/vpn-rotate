import SwiftUI

/// Historique, données hors VPN et compteurs de la connexion
extension Model {
    func loadHistory(_ path: String) {
        guard changed(path) else { return }
        history = contents(path).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t")
            guard parts.count == 5, let hour = TimeInterval(parts[0]), let seconds = Double(parts[2]),
                  let received = Int64(parts[3]), let sent = Int64(parts[4]) else { return nil }
            return HistoryEntry(hour: Date(timeIntervalSince1970: hour), server: String(parts[1]),
                                seconds: seconds, received: received, sent: sent)
        }
        updateCountryWeek()
    }

    /// Temps par pays sur 7 jours glissants, d'après l'historique heure par heure
    func updateCountryWeek(now: Date = Date()) {
        let since = now.addingTimeInterval(-7 * 86400)
        var names = Dictionary(stats.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for server in library.servers { names[server.id.uuidString] = server.name }
        var totals: [String: Double] = [:]
        for entry in history where !entry.isDaily && entry.hour >= since && entry.server != offlineID {
            guard let name = names[entry.server], let code = countryCode(in: name) else { continue }
            totals[code, default: 0] += entry.seconds
        }
        if totals != countryWeek { countryWeek = totals }
    }

    /// Ajoute à l'heure en cours ce qui est passé par les interfaces réseau depuis le dernier relevé
    func recordOffline(_ moved: (UInt64, UInt64), seconds: TimeInterval, at now: Date) {
        guard seconds > 0 else { return }
        // La veille est retirée au réveil ; un écart anormal restant (processus suspendu) n'est pas compté
        let time = seconds <= 600 ? seconds : tickInterval
        let epoch = now.timeIntervalSince1970
        let hour = Date(timeIntervalSince1970: epoch - epoch.truncatingRemainder(dividingBy: 3600))
        Self.merge(HistoryEntry(hour: hour, server: offlineID, seconds: time,
                                received: Int64(clamping: moved.0), sent: Int64(clamping: moved.1)),
                   into: &pendingOffline)
    }

    private static func merge(_ new: HistoryEntry, into list: inout [HistoryEntry]) {
        if let index = list.lastIndex(where: { $0.hour == new.hour }) {
            let entry = list[index]
            list[index] = HistoryEntry(hour: new.hour, server: offlineID, seconds: entry.seconds + new.seconds,
                                       received: entry.received + new.received, sent: entry.sent + new.sent)
        } else {
            list.append(new)
        }
    }

    /// Ajoute les relevés en attente aux statistiques affichées
    func flushOffline() {
        guard !pendingOffline.isEmpty else { return }
        var merged = offline
        for entry in pendingOffline { Self.merge(entry, into: &merged) }
        pendingOffline = []
        offline = merged
        offlineChanged = true
    }

    ///   offline.tsv : heure (epoch), secondes, octets reçus, octets envoyés.
    ///   Les jours anciens n'ont qu'une ligne (voir HistoryEntry.isDaily)
    func loadOffline() {
        guard FileManager.default.fileExists(atPath: offlineFile.path) else {
            offlineWritable = true
            return
        }
        guard let text = try? String(contentsOf: offlineFile, encoding: .utf8) else { return }
        offlineWritable = true
        offline = text.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t")
            guard parts.count == 4, let hour = TimeInterval(parts[0]), let seconds = Double(parts[1]),
                  let received = Int64(parts[2]), let sent = Int64(parts[3]) else { return nil }
            return HistoryEntry(hour: Date(timeIntervalSince1970: hour), server: offlineID,
                                seconds: seconds, received: received, sent: sent)
        }
    }

    func saveOffline() {
        flushOffline()
        guard offlineWritable, offlineChanged else { return }
        if let shorter = History.compacted(offline) { offline = shorter }
        let text = offline.map {
            "\(Int($0.hour.timeIntervalSince1970))\t\($0.seconds)\t\($0.received)\t\($0.sent)\n"
        }.joined()
        if (try? Data(text.utf8).write(to: offlineFile, options: .atomic)) != nil { offlineChanged = false }
    }

    /// Le relevé de la minute donne le chiffre exact ; la carte réseau complète entre deux
    func trackConnection(_ moved: (UInt64, UInt64)) -> Connection? {
        guard interface != nil, let start = lastChange else { return nil }
        let saved = savedCounters(start: start)
        let known = live.connection?.start == start ? live.connection : nil
        var current = known ?? Connection(start: start, recorded: saved)
        // La première seconde d'une connexion peut dater d'avant elle
        current.update(recorded: saved, traffic: known == nil ? (0, 0) : moved)
        return current
    }

    /// Octets de la connexion en cours au dernier relevé des statistiques
    private func savedCounters(start: Date) -> (UInt64, UInt64) {
        let path = sharePath + "/stats.state"
        if changed(path) { savedState = contents(path).split(whereSeparator: \.isWhitespace).map(String.init) }
        let parts = savedState
        guard let currentID, parts.count == 4, parts[0] == "\(currentID)-\(Int(start.timeIntervalSince1970))",
              let received = UInt64(parts[2]), let sent = UInt64(parts[3]) else { return (0, 0) }
        return (received, sent)
    }
}
