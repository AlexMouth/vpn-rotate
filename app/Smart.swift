import CoreGraphics
import Foundation

// Rotation intelligente : quitter un serveur qui rame, revenir plus souvent sur les rapides

enum SmartRotation {
    static let slowKey = "switchWhenSlow"
    static let fastKey = "preferFast"
    static var switchWhenSlow: Bool { UserDefaults.standard.object(forKey: slowKey) as? Bool ?? true }
    static var preferFast: Bool { UserDefaults.standard.object(forKey: fastKey) as? Bool ?? true }
    /// En ordre aléatoire, jamais deux fois de suite le même pays de sortie (s'il y a le choix)
    static let countryKey = "differentCountry"
    static var differentCountry: Bool { UserDefaults.standard.object(forKey: countryKey) as? Bool ?? true }

    /// En dessous, le serveur est jugé trop lent
    static let slowMbps = 3.0
    /// Le petit téléchargement de contrôle prend plus longtemps : une vraie mesure confirme
    static let suspectSeconds = 1.2
    /// Un contrôle toutes les 5 minutes (100 Ko, environ 30 Mo par jour)
    static let checkEvery: TimeInterval = 300
    /// Au-delà de 3 changements par heure, c'est plutôt la connexion Internet qui rame
    static let maxSwitchesPerHour = 3

    /// Nouvelle mesure de toute la rotation une fois par semaine, quand personne n'utilise le Mac
    static let weeklyKey = "weeklySpeedTest"
    static var weekly: Bool { UserDefaults.standard.object(forKey: weeklyKey) as? Bool ?? true }
    /// Mesures plus vieilles qu'une semaine : on remesure
    static let weeklyAge: TimeInterval = 7 * 86400
    /// Sans nuit disponible pendant 10 jours (Mac éteint la nuit), une absence de 30 min suffit
    static let overdueAge: TimeInterval = 10 * 86400
    static let nightHours = 1..<6
    static let awayAtNight: TimeInterval = 15 * 60
    static let awayOverdue: TimeInterval = 30 * 60

    /// Secondes depuis le dernier clic, mouvement de souris ou appui sur une touche
    static var idleSeconds: TimeInterval {
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any)
    }
}

/// Une action faite toute seule par l'app, gardée dans l'historique de la carte Débit
struct SmartEvent: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case slow, pause, remeasure, hold, app, wake }
    var id = UUID()
    var date: Date
    var kind: Kind
    var text: String

    private static let key = "smartLog"
    /// Les 30 dernières actions suffisent
    static let limit = 30

    static func load() -> [SmartEvent] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([SmartEvent].self, from: data) else { return [] }
        return saved
    }

    static func save(_ events: [SmartEvent]) {
        if let data = try? JSONEncoder().encode(events) { UserDefaults.standard.set(data, forKey: key) }
    }
}

extension Model {
    /// Rotation en marche avec les réglages appliqués, et rien d'autre en cours
    var rotationIdle: Bool {
        guard let applied else { return false }
        return installed && !busy && paused == nil && !applied.single && !pending && !scriptsOutdated
            && interval > 0 && applied.selected.count >= 2 && speedStatus == nil && interface != nil
            && holdReason == nil
    }

    /// Appelé régulièrement (voir automate)
    func smartRotation(_ now: Date) {
        weeklySpeedTest(now)
        preferFastServers(now)
        watchSlowness(now)
    }

    /// Ajoute une ligne à l'historique (la plus récente en premier)
    func log(_ kind: SmartEvent.Kind, _ text: String) {
        smartLog = Array(([SmartEvent(date: Date(), kind: kind, text: text)] + smartLog).prefix(SmartEvent.limit))
        SmartEvent.save(smartLog)
    }

    func clearSmartLog() {
        smartLog = []
        SmartEvent.save([])
    }

    /// Nom du serveur installé sous cet identifiant (vpn01, vpn02…)
    func serverName(_ id: String) -> String? {
        guard let rank = Int(id.dropFirst(3)), let servers = applied?.selected,
              servers.indices.contains(rank - 1) else { return nil }
        return servers[rank - 1].name
    }

    // MARK: Nouvelle mesure chaque semaine

    /// Date de la plus vieille mesure parmi les serveurs de la rotation (distantPast si l'un n'est pas mesuré)
    var oldestSpeed: Date {
        applied?.selected.map { speeds[$0.id]?.date ?? .distantPast }.min() ?? .distantPast
    }

    private func weeklySpeedTest(_ now: Date) {
        if autoSpeedRunning {
            // Vous êtes revenu devant le Mac : la mesure s'arrête pour ne pas vous gêner
            if SmartRotation.idleSeconds < 30 { cancelSpeedTest() }
            return
        }
        guard SmartRotation.weekly, keepUntil == nil, canTestAllSpeeds, speedStatus == nil, speedTask == nil, interface != nil,
              // Une tentative au plus toutes les 6 heures (serveur injoignable, retour devant le Mac…)
              now.timeIntervalSince(autoSpeedAttempt) >= 6 * 3600 else { return }
        let age = now.timeIntervalSince(oldestSpeed)
        guard age >= SmartRotation.weeklyAge else { return }
        let away = SmartRotation.idleSeconds
        let night = SmartRotation.nightHours.contains(Calendar.current.component(.hour, from: now))
        guard (night && away >= SmartRotation.awayAtNight)
              || (age >= SmartRotation.overdueAge && away >= SmartRotation.awayOverdue) else { return }
        autoSpeedAttempt = now
        testAllSpeeds(auto: true)
    }

    // MARK: Serveurs rapides plus souvent

    /// Juste avant le changement prévu, l'app choisit elle-même le serveur suivant,
    /// au hasard mais en proportion de son débit mesuré
    private func preferFastServers(_ now: Date) {
        guard SmartRotation.preferFast || SmartRotation.differentCountry, rotationIdle, let last = lastChange, fastSession != last else { return }
        let due = last.addingTimeInterval(interval)
        let left = due.timeIntervalSince(now)
        // Le relevé tourne toutes les 30 à 60 s quand la fenêtre est fermée : une plage de 80 s ne peut pas être manquée
        guard left > 15, left <= 95 else { return }
        // Un changement de plage horaire arrive : les horaires s'en occupent
        if NightSchedule.on, let boundary = NightSchedule.nextBoundary(after: now), boundary <= due { return }
        guard let id = weightedNext() else { return }
        fastSession = last
        changeNow(id)
    }

    /// Les serveurs rapides passent vraiment plus souvent : l'option est cochée et au moins deux débits sont connus
    var fastFirst: Bool {
        SmartRotation.preferFast && !library.single && library.selected.filter { speeds[$0.id]?.mbps != nil }.count >= 2
    }

    /// Serveur suivant tiré au sort, chacun avec une chance proportionnelle à son débit,
    /// réduite s'il est lent à se connecter, coupe souvent ou perd des données,
    /// et si possible dans un autre pays que le serveur actuel (en ordre aléatoire).
    /// nil quand l'app n'a rien à choisir : la rotation habituelle s'applique.
    func weightedNext(random: Double = Double.random(in: 0..<1)) -> String? {
        guard let applied else { return nil }
        let lowestLoss = applied.selected.compactMap { speeds[$0.id]?.loss }.min()
        let entries = applied.selected.enumerated().map {
            (id: String(format: "vpn%02d", $0.offset + 1), mbps: speeds[$0.element.id]?.mbps,
             country: countryCode(in: $0.element.name),
             preference: (records[$0.element.id]?.preference() ?? 1)
                 * (1 - ServerScore.lossPenalty(speeds[$0.element.id]?.loss, best: lowestLoss)))
        }
        let measured = entries.compactMap(\.mbps).sorted()
        let weighted = SmartRotation.preferFast && measured.count >= 2
        let others = entries.filter { $0.id != currentID }
        let available = others.filter { (benched[$0.id] ?? .distantPast) <= Date() }
        var pool = available.isEmpty ? others : available
        // Pas deux fois de suite le même pays, s'il reste un autre pays possible
        var avoided = false
        if SmartRotation.differentCountry, applied.random,
           let here = entries.first(where: { $0.id == currentID })?.country {
            let elsewhere = pool.filter { $0.country != here }
            if !elsewhere.isEmpty, elsewhere.count < pool.count { pool = elsewhere; avoided = true }
        }
        guard weighted || avoided, !pool.isEmpty else { return nil }
        // Un serveur pas encore mesuré compte comme un serveur moyen
        let typical = measured.isEmpty ? 1 : measured[measured.count / 2]
        let weights = pool.map { weighted ? max($0.mbps ?? typical, 0.5) * $0.preference : 1 }
        let total = weights.reduce(0, +)
        guard total > 0 else { return pool.first?.id }
        var target = random * total
        for (entry, weight) in zip(pool, weights) {
            if target < weight { return entry.id }
            target -= weight
        }
        return pool.last?.id
    }

    // MARK: Quitter un serveur qui rame

    private func watchSlowness(_ now: Date) {
        guard SmartRotation.switchWhenSlow, rotationIdle, !checkingSlow, let last = lastChange,
              slowSession != last,
              // Laisse la connexion s'installer
              now.timeIntervalSince(last) >= 120,
              now.timeIntervalSince(slowCheck) >= SmartRotation.checkEvery else { return }
        // Inutile juste avant un changement prévu
        if let next = nextChange, next.timeIntervalSince(now) < 180 { return }
        slowCheck = now
        checkingSlow = true
        let id = currentID, name = currentName ?? String(localized: "Serveur"), server = connectedServer
        Task { @MainActor in
            defer { self.checkingSlow = false }
            if let seconds = await SpeedProbe.quickCheck(), seconds < SmartRotation.suspectSeconds { return }
            // Contrôle suspect : une vraie mesure courte confirme avant de changer
            guard self.lastChange == last, self.currentID == id, self.rotationIdle else { return }
            let sample = await SpeedProbe.measure(seconds: 4, maxBytes: 5_000_000, countLoss: false)
            let mbps = sample?.mbps
            guard self.lastChange == last, self.currentID == id, self.rotationIdle else { return }
            if let sample, let server { self.record(sample, for: server) }
            if let mbps, mbps >= SmartRotation.slowMbps { return }
            self.slowSession = last
            let hourAgo = Date().addingTimeInterval(-3600)
            self.slowSwitches = self.slowSwitches.filter { $0 > hourAgo }
            let speed = mbps.map { SpeedResult.text($0) } ?? String(localized: "aucune réponse")
            guard self.slowSwitches.count < SmartRotation.maxSwitchesPerHour else {
                if self.slowSwitches.count == SmartRotation.maxSwitchesPerHour {
                    self.log(.pause, String(localized: "Plusieurs serveurs lents en une heure : sans doute la connexion Internet. Changements automatiques en pause pendant une heure."))
                }
                if self.slowSwitches.count == SmartRotation.maxSwitchesPerHour, self.notifier.alerts {
                    self.notifier.post(String(localized: "Connexion lente"),
                                       String(localized: "Plusieurs serveurs ont été lents en une heure : c'est sans doute la connexion Internet. Plus de changement automatique pendant une heure."),
                                       id: "slow")
                }
                // Une seule alerte par heure
                self.slowSwitches.append(Date())
                return
            }
            self.slowSwitches.append(Date())
            let next = self.weightedNext()
            self.changeNow(next)
            self.log(.slow, String(localized: "\(name) à \(speed)") + " → \(next.flatMap(self.serverName) ?? String(localized: "serveur suivant"))")
            if self.notifier.alerts {
                self.notifier.post(String(localized: "Serveur trop lent"), String(localized: "\(name) : \(speed). Passage au serveur suivant."), id: "slow")
            }
        }
    }
}
