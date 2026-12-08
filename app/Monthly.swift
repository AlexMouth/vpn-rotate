import Foundation

// Bilan du mois : une notification au début du mois, sur le mois écoulé

enum MonthlyReport {
    static let key = "monthlyReport"
    /// Dernier mois raconté : « 2026-11 »
    static let lastKey = "monthlyReportMonth"
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func monthKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    /// Mois écoulé à raconter, du 1er au 7 à partir de 9 h (Mac éteint le 1er : pas de bilan perdu)
    static func due(_ now: Date, last: String?, calendar: Calendar = .current) -> DateInterval? {
        let day = calendar.component(.day, from: now)
        guard day <= 7, day > 1 || calendar.component(.hour, from: now) >= 9,
              let thisMonth = calendar.dateInterval(of: .month, for: now),
              let previous = calendar.dateInterval(of: .month, for: thisMonth.start.addingTimeInterval(-1)),
              monthKey(previous.start, calendar: calendar) != last else { return nil }
        return previous
    }

    /// Texte de la notification ; nil si le VPN n'a pas servi ce mois-là
    static func text(month: DateInterval, history: [HistoryEntry], names: [String: String],
                     best: (name: String, score: Double)?) -> String? {
        let entries = history.filter { $0.server != offlineID && month.contains($0.hour) && $0.hour < month.end }
        let bytes = entries.reduce(Int64(0)) { $0 &+ max(0, $1.received) &+ max(0, $1.sent) }
        let seconds = entries.reduce(0) { $0 + $1.seconds }
        guard bytes > 0 || seconds >= 60 else { return nil }
        let monthName = month.start.formatted(Date.FormatStyle(locale: french).month(.wide))
        var lines = [String(localized: "En \(monthName) : \(dataSize(bytes)) passés par le VPN, \(duration(seconds)) de connexion.")]
        // Pays où le VPN a passé le plus de temps
        var byCountry: [String: Double] = [:]
        for entry in entries {
            guard let name = names[entry.server], let code = countryCode(in: name) else { continue }
            byCountry[code, default: 0] += entry.seconds
        }
        let top = byCountry.filter { $0.value > 0 }.sorted { $0.value > $1.value }.prefix(3).map { countryName($0.key) }
        if !top.isEmpty {
            lines.append(top.count > 1 ? String(localized: "Pays les plus utilisés : \(top.joined(separator: ", ")).")
                                       : String(localized: "Pays le plus utilisé : \(top[0])."))
        }
        if let best {
            lines.append(String(localized: "Meilleur serveur : \(best.name) (★ \(ServerScore.text(best.score)))."))
        }
        return lines.joined(separator: " ")
    }
}

extension Model {
    /// Appelé régulièrement (voir automate)
    func monthlyReport(_ now: Date) {
        guard MonthlyReport.on, !history.isEmpty,
              let month = MonthlyReport.due(now, last: UserDefaults.standard.string(forKey: MonthlyReport.lastKey)) else { return }
        UserDefaults.standard.set(MonthlyReport.monthKey(month.start), forKey: MonthlyReport.lastKey)
        var names = Dictionary(stats.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for server in library.servers { names[server.id.uuidString] = server.name }
        let scores = scores
        let best = library.servers.compactMap { server in scores[server.id].map { (name: server.name, score: $0) } }
            .max { $0.score < $1.score }
        guard let body = MonthlyReport.text(month: month, history: history, names: names, best: best) else { return }
        notifier.post(String(localized: "Votre mois avec VPN Rotate"), body, id: "monthly")
    }
}
