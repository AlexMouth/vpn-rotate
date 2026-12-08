import Foundation

/// Une heure d'utilisation d'un serveur, ou une journée entière pour les jours anciens
struct HistoryEntry {
    let hour: Date
    let server: String
    let seconds: Double
    let received: Int64
    let sent: Int64

    /// Les totaux d'une journée sont datés de midi et une seconde :
    /// seule une heure ronde est un détail par heure
    var isDaily: Bool { hour.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600) != 0 }
}

/// Identifiant des heures passées sans le VPN, à côté de ceux des serveurs
let offlineID = "offline"

enum History {
    /// Jours relevés gardés heure par heure, comme HISTORY_DAYS dans stats.sh.
    /// Comptés en UTC et non d'après l'horloge, avec deux jours de marge :
    /// une date fausse n'efface pas tout le détail récent
    static let hourlyDays = 92

    private static var gregorian: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .autoupdatingCurrent
        return value
    }

    /// Réunit les heures du jour le plus ancien en une ligne par serveur, s'il y a trop de jours.
    /// Un seul jour par appel, comme stats.sh : un long historique ne bloque pas l'app.
    /// Renvoie nil s'il n'y a rien à réunir.
    static func compacted(_ list: [HistoryEntry], limit: Int = hourlyDays,
                          calendar: Calendar? = nil) -> [HistoryEntry]? {
        let calendar = calendar ?? gregorian
        var days = Set<Double>()
        var oldest: Date?
        for entry in list where !entry.isDaily {
            days.insert((entry.hour.timeIntervalSince1970 / 86400).rounded(.down))
            oldest = min(oldest ?? entry.hour, entry.hour)
        }
        guard days.count > limit, let oldest,
              let day = calendar.dateInterval(of: .day, for: oldest),
              let noon = calendar.date(bySettingHour: 12, minute: 0, second: 1, of: day.start),
              day.start <= oldest, oldest < day.end, day.start <= noon, noon < day.end,
              noon.timeIntervalSince1970.truncatingRemainder(dividingBy: 3600) != 0 else { return nil }

        var kept: [HistoryEntry] = []
        var totals: [HistoryEntry] = []
        for entry in list {
            guard entry.hour == noon || (!entry.isDaily && entry.hour >= day.start && entry.hour < day.end) else {
                kept.append(entry)
                continue
            }
            if let index = totals.firstIndex(where: { $0.server == entry.server }) {
                let total = totals[index]
                totals[index] = HistoryEntry(hour: noon, server: entry.server,
                                             seconds: total.seconds + entry.seconds,
                                             received: total.received + entry.received,
                                             sent: total.sent + entry.sent)
            } else {
                totals.append(HistoryEntry(hour: noon, server: entry.server, seconds: entry.seconds,
                                           received: entry.received, sent: entry.sent))
            }
        }
        return totals + kept
    }

    /// Début du détail par heure : le lendemain du dernier jour réuni, ou nil s'il n'y en a pas.
    /// Avant, les heures d'une seule source passeraient pour un total complet
    static func hourlyStart(_ list: [HistoryEntry], calendar: Calendar? = nil) -> Date? {
        guard let last = list.lazy.filter(\.isDaily).map(\.hour).max() else { return nil }
        return (calendar ?? gregorian).dateInterval(of: .day, for: last)?.end ?? last
    }

    // MARK: Export CSV

    /// Tableau pour un tableur : UTF-8 avec BOM, points-virgules et fins de ligne Windows.
    /// Le décalage distingue les deux heures identiques du passage à l'heure d'hiver
    static func csv(_ list: [HistoryEntry], names: [String: String], timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var lines = [String(localized: "Date;Heure;Détail;Décalage;Serveur;Pays;Temps (s);Reçu (octets);Envoyé (octets)")]
        let rows = list.map { (entry: $0, name: names[$0.server] ?? String(localized: "Serveur retiré")) }
            .sorted { $0.entry.hour != $1.entry.hour ? $0.entry.hour < $1.entry.hour : $0.name < $1.name }
        for (entry, name) in rows {
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: entry.hour)
            let offset = timeZone.secondsFromGMT(for: entry.hour) / 60
            let columns = [
                String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0),
                entry.isDaily ? "" : String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0),
                entry.isDaily ? "Jour" : "Heure",
                // « UTC » devant : « +01:00 » seul serait lu comme un calcul
                String(format: "UTC%@%02d:%02d", offset < 0 ? "-" : "+", abs(offset) / 60, abs(offset) % 60),
                quoted(name),
                entry.server == offlineID ? "" : quoted(countryCode(in: name).map(countryName) ?? ""),
                String(format: "%.0f", entry.seconds),
                String(entry.received),
                String(entry.sent)
            ]
            lines.append(columns.joined(separator: ";"))
        }
        return "\u{FEFF}" + lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Un nom vient des fichiers importés : il ne doit ni casser une ligne
    /// ni être exécuté comme une formule par le tableur
    static func quoted(_ name: String) -> String {
        let blank = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        var text = String(String.UnicodeScalarView(name.unicodeScalars.map {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0
        }))
        if let first = text.unicodeScalars.first(where: { !blank.contains($0) }), "=+-@＝＋－＠".unicodeScalars.contains(first) {
            text = "'" + text
        }
        return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"", options: .literal) + "\""
    }
}
