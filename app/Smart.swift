import Foundation

// Rotation intelligente : quitter un serveur qui rame, revenir plus souvent sur les rapides

enum SmartRotation {
    static let slowKey = "switchWhenSlow"
    static let fastKey = "preferFast"
    static var switchWhenSlow: Bool { UserDefaults.standard.object(forKey: slowKey) as? Bool ?? true }
    static var preferFast: Bool { UserDefaults.standard.object(forKey: fastKey) as? Bool ?? true }

    /// En dessous, le serveur est jugé trop lent
    static let slowMbps = 3.0
    /// Le petit téléchargement de contrôle prend plus longtemps : une vraie mesure confirme
    static let suspectSeconds = 1.2
    /// Un contrôle toutes les 5 minutes (100 Ko, environ 30 Mo par jour)
    static let checkEvery: TimeInterval = 300
    /// Au-delà de 3 changements par heure, c'est plutôt la connexion Internet qui rame
    static let maxSwitchesPerHour = 3
}

extension Model {
    /// Rotation en marche avec les réglages appliqués, et rien d'autre en cours
    var rotationIdle: Bool {
        guard let applied else { return false }
        return installed && !busy && paused == nil && !applied.single && !pending && !scriptsOutdated
            && interval > 0 && applied.selected.count >= 2 && speedStatus == nil && interface != nil
    }

    /// Appelé régulièrement (voir automate)
    func smartRotation(_ now: Date) {
        preferFastServers(now)
        watchSlowness(now)
    }

    // MARK: Serveurs rapides plus souvent

    /// Juste avant le changement prévu, l'app choisit elle-même le serveur suivant,
    /// au hasard mais en proportion de son débit mesuré
    private func preferFastServers(_ now: Date) {
        guard SmartRotation.preferFast, rotationIdle, let last = lastChange, fastSession != last else { return }
        let due = last.addingTimeInterval(interval)
        let left = due.timeIntervalSince(now)
        // Le relevé tourne toutes les 30 s quand la fenêtre est fermée : une plage de 60 s ne peut pas être manquée
        guard left > 20, left <= 80 else { return }
        // Un changement de plage horaire arrive : les horaires s'en occupent
        if NightSchedule.on, let boundary = NightSchedule.nextBoundary(after: now), boundary <= due { return }
        guard let id = weightedNext() else { return }
        fastSession = last
        changeNow(id)
    }

    /// Serveur suivant tiré au sort, chacun avec une chance proportionnelle à son débit.
    /// nil si moins de 2 serveurs ont été mesurés : la rotation habituelle s'applique.
    func weightedNext(random: Double = Double.random(in: 0..<1)) -> String? {
        guard let applied else { return nil }
        let entries = applied.selected.enumerated().map {
            (id: String(format: "vpn%02d", $0.offset + 1), mbps: speeds[$0.element.id]?.mbps)
        }
        let measured = entries.compactMap(\.mbps).sorted()
        guard measured.count >= 2 else { return nil }
        // Un serveur pas encore mesuré compte comme un serveur moyen
        let typical = measured[measured.count / 2]
        let others = entries.filter { $0.id != currentID }
        let available = others.filter { (benched[$0.id] ?? .distantPast) <= Date() }
        let pool = available.isEmpty ? others : available
        let weights = pool.map { max($0.mbps ?? typical, 0.5) }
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
        let id = currentID, name = currentName ?? "Serveur", server = connectedServer
        Task { @MainActor in
            defer { self.checkingSlow = false }
            if let seconds = await SpeedProbe.quickCheck(), seconds < SmartRotation.suspectSeconds { return }
            // Contrôle suspect : une vraie mesure courte confirme avant de changer
            guard self.lastChange == last, self.currentID == id, self.rotationIdle else { return }
            let mbps = await SpeedProbe.measure(seconds: 4, maxBytes: 5_000_000)
            guard self.lastChange == last, self.currentID == id, self.rotationIdle else { return }
            if let mbps, let server { self.record(mbps, for: server) }
            if let mbps, mbps >= SmartRotation.slowMbps { return }
            self.slowSession = last
            let hourAgo = Date().addingTimeInterval(-3600)
            self.slowSwitches = self.slowSwitches.filter { $0 > hourAgo }
            let speed = mbps.map { SpeedResult.text($0) } ?? "aucune réponse"
            guard self.slowSwitches.count < SmartRotation.maxSwitchesPerHour else {
                if self.slowSwitches.count == SmartRotation.maxSwitchesPerHour, self.notifier.alerts {
                    self.notifier.post("Connexion lente",
                                       "Plusieurs serveurs ont été lents en une heure : c'est sans doute la connexion Internet. Plus de changement automatique pendant une heure.",
                                       id: "slow")
                }
                // Une seule alerte par heure
                self.slowSwitches.append(Date())
                return
            }
            self.slowSwitches.append(Date())
            self.changeNow(SmartRotation.preferFast ? self.weightedNext() : nil)
            if self.notifier.alerts {
                self.notifier.post("Serveur trop lent", "\(name) : \(speed). Passage au serveur suivant.", id: "slow")
            }
        }
    }
}
