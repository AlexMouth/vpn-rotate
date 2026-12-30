import Foundation

/// Un événement du journal, écrit en phrase simple
struct JournalEvent: Equatable {
    var entry: LogEntry
    var text: String
}

/// Transforme le journal des scripts en événements lisibles. Les commandes et les vérifications
/// réussies sont laissées de côté ; une ligne inconnue est gardée telle quelle, jamais cachée.
enum Journal {
    /// Le journal garde beaucoup de lignes techniques : les événements sont lus dans tout le fichier
    static func events(in text: String, limit: Int = 500) -> [JournalEvent] {
        var events: [JournalEvent] = []
        // Connexion dont la durée est écrite juste après
        var connection: (index: Int, server: String)?
        for line in text.split(separator: "\n") {
            guard let first = line.utf8.first, first >= UInt8(ascii: "0"), first <= UInt8(ascii: "9") else { continue }
            let entry = LogEntry(String(line))
            guard entry.date != nil else { continue }
            if let seconds = switchSeconds(entry.message[...]) {
                if let found = connection {
                    let time = seconds.formatted(.number.precision(.fractionLength(1)).locale(french))
                    events[found.index].text = String(localized: "Connecté à \(place(found.server)) en \(time) s")
                    connection = nil
                }
                continue
            }
            guard let phrase = phrase(for: entry.message) else { continue }
            // Arrêt demandé deux fois de suite : une seule ligne
            if entry.message == "VPN arrêté", events.last?.entry.message == entry.message { continue }
            if let server = value(entry.message, "connecté : ") { connection = (events.count, server) } else { connection = nil }
            events.append(JournalEvent(entry: entry, text: phrase))
        }
        return Array(events.suffix(limit))
    }

    /// La phrase à montrer, ou nil pour un détail technique
    static func phrase(for message: String) -> String? {
        let details = ["IPv6 hors tunnel bloqué", "IPv6 rétabli", "DNS restaurés", "blocage hors VPN activé",
                       "blocage hors VPN retiré", "surveillant wg-quick", "vérifié à l'avance : aucune réponse"]
        if details.contains(where: message.hasPrefix) { return nil }
        if let checks = value(message, "vérification : ") {
            var failed: [String] = []
            for check in checks.components(separatedBy: ", ") where check.hasSuffix(" KO") {
                failed.append(check == "DNS KO" ? "DNS" : check == "résolution KO"
                              ? String(localized: "noms des sites") : String(localized: "accès à Internet"))
            }
            return failed.isEmpty ? nil : String(localized: "Problème de connexion : \(failed.joined(separator: ", "))")
        }
        if let server = value(message, "connecté : ") { return String(localized: "Connecté à \(place(server))") }
        if let time = value(message, "VPN en pause jusqu'à ") { return String(localized: "VPN en pause jusqu'à \(time)") }
        if let server = value(message, "serveur injoignable : ") { return String(localized: "\(place(server)) est injoignable") }
        // « serveur, détail » : les noms de serveurs ne contiennent pas « , »
        if let rest = value(message, "sans réponse : ") {
            return String(localized: "\(place(rest.components(separatedBy: ", ")[0])) ne répond plus")
        }
        if let rest = value(message, "connexion instable : ") {
            return String(localized: "\(place(rest.components(separatedBy: ", ")[0])) coupe par moments")
        }
        if let server = value(message, "mis de côté pour 24 h (pannes répétées) : ") {
            return String(localized: "\(place(server)) mis de côté pour 24 h après plusieurs pannes")
        }
        if let rest = value(message, "vérifié à l'avance, sans réponse :") {
            let parts = rest.trimmingCharacters(in: .whitespaces).components(separatedBy: " ; passage à ")
            if parts.count == 2 { return String(localized: "Pas de réponse de \(parts[0]), passage à \(place(parts[1]))") }
        }
        if message.hasPrefix("pas de réseau : ") { return String(localized: "Pas de réseau, le VPN attend") }
        if message.hasPrefix("toujours aucune réponse") { return String(localized: "Toujours aucune réponse, le VPN attend") }
        if message.hasPrefix("connexion principale changée") { return String(localized: "Le Mac a changé de connexion Internet") }
        if message.hasPrefix("le VPN n'a pas pu passer de ") { return String(localized: "Le VPN n'a pas suivi le changement de connexion") }
        switch message {
        // « rotation arrêtée » : journaux écrits jusqu'à la version 2.6
        case "VPN arrêté", "rotation arrêtée": return String(localized: "VPN arrêté")
        case "installation terminée": return String(localized: "Réglages appliqués")
        case "blocage hors VPN disparu, remis en place":
            return String(localized: "Le blocage hors VPN avait disparu, il a été remis")
        case "ÉCHEC : le pare-feu du Mac n'applique pas le blocage hors VPN":
            return String(localized: "Le pare-feu du Mac n'applique pas le blocage hors VPN")
        case "fin de la pause, reprise du VPN": return String(localized: "Fin de la pause, le VPN reprend")
        case "changement reporté : appel ou téléchargement en cours":
            return String(localized: "Changement de serveur reporté : appel ou téléchargement en cours")
        case "fin du report, changement de serveur": return String(localized: "Fin du report, changement de serveur")
        case "la reconnexion n'a pas pu être lancée": return String(localized: "La reconnexion n'a pas pu démarrer")
        case "la reprise du VPN n'a pas pu être lancée, nouvel essai dans une minute":
            return String(localized: "Le VPN n'a pas pu reprendre, nouvel essai dans une minute")
        case "le changement reporté n'a pas pu être lancé": return String(localized: "Le changement reporté n'a pas pu démarrer")
        case "ÉCHEC : aucun serveur joignable, VPN coupé": return String(localized: "Aucun serveur joignable, VPN coupé")
        case "ÉCHEC : aucun serveur joignable, trafic bloqué jusqu'à l'arrêt du VPN":
            return String(localized: "Aucun serveur joignable, Internet bloqué jusqu'à l'arrêt du VPN")
        case "ÉCHEC : aucune réponse, tunnel gardé en attente": return String(localized: "Aucun serveur ne répond, le VPN attend")
        default: return message.prefix(1).uppercased() + message.dropFirst()
        }
    }

    /// Nom du serveur avec son pays, quand le nom le donne
    private static func place(_ server: String) -> String {
        guard let code = countryCode(in: server) else { return server }
        let country = countryName(code)
        return server.localizedCaseInsensitiveContains(country) ? server : "\(server) (\(country))"
    }

    private static func value(_ message: String, _ prefix: String) -> String? {
        message.hasPrefix(prefix) ? String(message.dropFirst(prefix.count)) : nil
    }
}
