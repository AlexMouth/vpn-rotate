import Foundation

// Résumé de la semaine : une notification le dimanche soir

enum WeeklySummary {
    static let key = "weeklySummary"
    static let lastKey = "weeklySummaryDate"
    static var on: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
    static var last: Date? { UserDefaults.standard.object(forKey: lastKey) as? Date }

    /// Le dimanche à partir de 18 h, une fois par semaine
    static func due(_ now: Date, last: Date?, calendar: Calendar = .current) -> Bool {
        guard calendar.component(.weekday, from: now) == 1, calendar.component(.hour, from: now) >= 18 else {
            return false
        }
        guard let last else { return true }
        return now.timeIntervalSince(last) >= 6 * 86400
    }

    /// Texte de la notification ; nil si la semaine n'a rien à raconter (VPN pas utilisé)
    static func text(history: [HistoryEntry], fastest: (name: String, mbps: Double)?,
                     events: [SmartEvent], now: Date) -> String? {
        let weekAgo = now.addingTimeInterval(-7 * 86400)
        let bytes = history.filter { $0.server != offlineID && $0.hour >= weekAgo }
            .reduce(Int64(0)) { $0 &+ $1.received &+ $1.sent }
        guard bytes > 0 else { return nil }
        var lines = ["Données passées par le VPN : \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))."]
        if let fastest {
            lines.append("Serveur le plus rapide : \(fastest.name) (\(SpeedResult.text(fastest.mbps))).")
        }
        let recent = events.filter { $0.date >= weekAgo }
        let slow = recent.filter { $0.kind == .slow }.count
        let held = recent.filter { $0.kind == .hold }.count
        var actions: [String] = []
        if slow > 0 { actions.append("\(slow) changement\(slow > 1 ? "s" : "") pour lenteur") }
        if held > 0 { actions.append("\(held) changement\(held > 1 ? "s" : "") reporté\(held > 1 ? "s" : "") pour ne pas vous couper") }
        lines.append(actions.isEmpty ? "Aucune action automatique." : "Actions automatiques : " + actions.joined(separator: ", ") + ".")
        return lines.joined(separator: " ")
    }
}

extension Model {
    /// Appelé régulièrement (voir automate)
    func weeklySummary(_ now: Date) {
        guard WeeklySummary.on, WeeklySummary.due(now, last: WeeklySummary.last) else { return }
        UserDefaults.standard.set(now, forKey: WeeklySummary.lastKey)
        let fastest = library.servers.compactMap { server in speeds[server.id].map { (name: server.name, mbps: $0.mbps) } }
            .max { $0.mbps < $1.mbps }
        guard let body = WeeklySummary.text(history: history, fastest: fastest, events: smartLog, now: now) else { return }
        notifier.post("Votre semaine avec VPN Rotate", body, id: "weekly")
    }
}
