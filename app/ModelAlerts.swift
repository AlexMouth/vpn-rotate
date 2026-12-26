import SwiftUI

/// Notifications tirées du journal et de l'état du tunnel
extension Model {
    /// Lit les lignes ajoutées au journal depuis la dernière fois. Au premier
    /// passage et après un raccourcissement du journal, rien n'est notifié.
    func scanLog(_ journal: String) {
        let size = journal.utf8.count
        defer { logOffset = size }
        guard let start = logOffset, size > start else { return }
        let fresh = String(decoding: journal.utf8.dropFirst(start), as: UTF8.self)
        for raw in fresh.split(separator: "\n") {
            // Retire la date "AAAA-MM-JJ HH:MM:SS "
            let chars = Array(raw.prefix(20))
            let dated = chars.count == 20 && chars[4] == "-" && chars[10] == " " && chars[13] == ":"
            notify(forLogLine: dated ? String(raw.dropFirst(20)) : String(raw))
        }
    }

    private func notify(forLogLine line: String) {
        let alerts = notifier.alerts
        if line.hasPrefix("connecté : ") {
            let name = String(line.dropFirst("connecté : ".count))
            noteConnected(name)
            recordConnected(name)
            let announced = recoveredAt.map { Date().timeIntervalSince($0) < 120 } ?? false
            recoveredAt = nil
            if failed || unanswered || downNotified {
                if alerts { notifier.post(String(localized: "VPN rétabli"), String(localized: "Connecté à \(name)."), id: "state") }
            } else if announced {
                // « VPN rétabli » vient de partir pour cette connexion : ne pas le remplacer
            } else if notifier.changes, !NSApp.isActive {
                // Serveur unique : c'est souvent le même après une reconnexion
                notifier.post(interval > 0 ? String(localized: "Nouveau serveur") : String(localized: "VPN connecté"), name, id: "state")
            }
            failed = false
            unanswered = false
            downNotified = false
            downSince = nil
        } else if line.hasPrefix("serveur injoignable : ") {
            let name = String(line.dropFirst("serveur injoignable : ".count))
            noteUnreachable(name)
            // Serveur unique : l'échec qui suit suffit
            if alerts, interval > 0 {
                notifier.post(String(localized: "Serveur injoignable"), String(localized: "\(name) ne répond pas : passage au serveur suivant."),
                              id: "unreachable-\(name)")
            }
        } else if line.hasPrefix("ÉCHEC : aucun serveur joignable") {
            forgetUnconfirmedFailures()
            let single = interval == 0
            // Serveur unique : un nouvel essai chaque minute, une seule alerte
            let repeated = single && failed
            failed = true
            if alerts, !repeated {
                notifier.post(single ? String(localized: "Serveur injoignable") : String(localized: "Aucun serveur joignable"),
                              (line.contains("trafic bloqué")
                                  ? String(localized: "Internet est bloqué pour protéger votre adresse. Vérifiez votre connexion ou arrêtez le VPN.")
                                  : String(localized: "Le VPN est coupé : votre vraie adresse est visible."))
                                  + (single ? " " + String(localized: "Nouvel essai chaque minute.") : ""),
                              id: "state", sound: true)
            }
        } else if let seconds = switchSeconds(line[...]) {
            recordSwitchTime(seconds)
        } else if line.hasPrefix("connexion instable : ") {
            if let name = droppedServer(inLogLine: line) {
                recordDrop(name)
                if alerts {
                    notifier.post(String(localized: "Connexion instable"),
                                  String(localized: "\(name) coupe par moments. Passage au serveur suivant."), id: "slow")
                }
            }
        } else if line.hasPrefix("sans réponse : ") {
            // Chaque serveur muet prend une vingtaine de secondes : la recherche n'est pas une coupure
            downSince = nil
            // Le serveur utilisé a coupé (relevé de chaque minute), pas un essai pendant un changement
            if let name = droppedServer(inLogLine: line) { recordDrop(name) }
        } else if line.hasPrefix("ÉCHEC : aucune réponse") {
            forgetUnconfirmedFailures()
            // failed reste faux : si ce tunnel disparaît à son tour, il faut le signaler
            failed = false
            unanswered = true
            if alerts {
                notifier.post(String(localized: "Aucun serveur ne répond"),
                              String(localized: "Le tunnel reste en place et le VPN reprendra dès que possible. Vérifiez votre connexion Internet."),
                              id: "state", sound: true)
            }
        } else if line.hasPrefix("ÉCHEC : ") {
            let detail = String(line.dropFirst("ÉCHEC : ".count))
            if alerts {
                notifier.post(String(localized: "Problème détecté"), detail.prefix(1).uppercased() + detail.dropFirst(),
                              id: "failure-\(detail)", sound: true)
            }
        } else if line == "VPN arrêté" {
            failed = false
            unanswered = false
        } else if line.hasPrefix("VPN en pause") {
            // Coupure voulue : la reprise ne doit pas être annoncée comme un rétablissement
            failed = false
            unanswered = false
            downNotified = false
            downSince = nil
            recoveredAt = nil
        } else if line == "fin de la pause, reprise du VPN" {
            // La connexion a droit au délai habituel
            downSince = nil
        }
    }

    /// Tunnel tombé sans message dans le journal : signalé après une minute,
    /// plus long qu'un changement de serveur normal
    func watchTunnel() {
        guard installed, !busy, !failed else { downSince = nil; return }
        if currentID != nil {
            if downNotified {
                recoveredAt = Date()
                if notifier.alerts {
                    notifier.post(String(localized: "VPN rétabli"), String(localized: "Connecté à \(currentName ?? String(localized: "un serveur"))."), id: "state")
                }
            }
            downSince = nil
            downNotified = false
            return
        }
        // Tunnel en attente : toujours en place, rien à signaler de plus
        guard waiting == nil else { downSince = nil; return }
        let now = Date()
        // La fin de la pause est vérifiée chaque minute : la reprise peut prendre un peu de retard
        if let paused, now < paused.end.addingTimeInterval(90) { downSince = nil; return }
        guard let since = downSince else { downSince = now; return }
        guard !downNotified, now.timeIntervalSince(since) > 60 else { return }
        downNotified = true
        guard notifier.alerts else { return }
        if paused != nil {
            // Le blocage hors VPN n'est remis qu'au début de la reprise
            notifier.post(String(localized: "VPN toujours en pause"),
                          String(localized: "Le VPN n'a pas encore repris : votre vraie adresse est visible."),
                          id: "state", sound: true)
            return
        }
        notifier.post(String(localized: "VPN coupé"),
                      applied?.killSwitch ?? true
                          ? String(localized: "Le tunnel est tombé. Internet reste bloqué jusqu'à la reconnexion.")
                          : String(localized: "Le tunnel est tombé : votre vraie adresse est visible jusqu'à la reconnexion."),
                      id: "state", sound: true)
    }
}
