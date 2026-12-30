import SwiftUI

/// État en direct : relecture des fichiers des scripts, surveillance et relevé régulier
extension Model {
    /// Publie une valeur seulement si elle change : sinon toute l'interface se redessinerait
    func assign<T: Equatable>(_ keyPath: ReferenceWritableKeyPath<Model, T>, _ value: T) {
        if self[keyPath: keyPath] != value { self[keyPath: keyPath] = value }
    }

    /// Vrai au premier appel, puis quand le fichier a changé
    func changed(_ path: String) -> Bool {
        let stamp = FileStamp(path)
        guard stamps[path] != stamp else { return false }
        stamps[path] = stamp
        return true
    }

    func contents(_ path: String) -> String {
        (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
    }

    func refresh() {
        let fm = FileManager.default
        let share = sharePath
        let before = session
        assign(\.installed, fm.fileExists(atPath: plistPath))
        assign(\.hasWireGuard, Bundle.main.resourcePath
            .map { fm.isExecutableFile(atPath: $0 + "/wireguard/bin/wg-quick") } == true)

        assign(\.blockState, BlockState(file: contents(share + "/killswitch")))

        let intervalPath = share + "/interval"
        if changed(intervalPath) {
            assign(\.interval, TimeInterval(contents(intervalPath)
                .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 1800)
        }

        let namesPath = share + "/names.tsv"
        if changed(namesPath) {
            var names: [String: String] = [:]
            for line in contents(namesPath).split(separator: "\n") {
                let parts = line.split(separator: "\t")
                if parts.count == 2 { names[String(parts[0])] = String(parts[1]) }
            }
            assign(\.activeNames, names)
        }

        let benchedPath = share + "/benched"
        if changed(benchedPath) {
            var until: [String: Date] = [:]
            for line in contents(benchedPath).split(separator: "\n") {
                let parts = line.split(separator: " ")
                if parts.count == 2, let epoch = TimeInterval(parts[1]) {
                    until[String(parts[0])] = Date(timeIntervalSince1970: epoch)
                }
            }
            assign(\.benched, until)
        }

        func fields(_ file: String) -> [String] {
            contents(share + "/" + file).trimmingCharacters(in: .newlines)
                .split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        }
        let status = fields("status")
        var id: String?, iface: String?, date: Date?
        if status.count == 3, let epoch = TimeInterval(status[2]) {
            id = status[0]
            iface = status[1].isEmpty ? nil : status[1]
            date = Date(timeIntervalSince1970: epoch)
            // Après un redémarrage, le fichier d'état peut rester alors que le tunnel n'existe plus
            if let name = iface, if_nametoindex(name) == 0 { id = nil; iface = nil; date = nil }
        }
        assign(\.currentID, id)
        assign(\.interface, iface)
        assign(\.lastChange, date)

        var tunnel: WaitingTunnel?
        let held = id == nil ? fields("waiting") : []
        if held.count == 3, let epoch = TimeInterval(held[2]), if_nametoindex(held[1]) != 0 {
            tunnel = WaitingTunnel(id: held[0], interface: held[1], since: Date(timeIntervalSince1970: epoch))
        }
        assign(\.waiting, tunnel)
        // Une vérification des fuites ne vaut que pour la connexion où elle a été faite
        if before != session { assign(\.leakReport, nil) }
        let pausePath = share + "/paused"
        assign(\.paused, fm.fileExists(atPath: pausePath) ? Pause(file: contents(pausePath)) : nil)
        // Le passage du Wi-Fi au câble est noté dans le journal, dont l'écriture amène ici
        assign(\.uplink, tunnelInterface == nil ? nil : uplinkReader.read())

        // Les scripts installés ne sont comparés à nouveau que si l'un d'eux a changé
        if Self.scripts.map({ changed(helperPath + "/" + $0) }).contains(true) {
            scriptsMatch = Self.scripts.allSatisfy { upToDate($0, $0) }
            statsMatch = upToDate("stats.sh", "stats.sh")
        }
        // Vrai seulement si la version installée du relevé est celle de l'application
        assign(\.statsEnabled, fm.fileExists(atPath: statsPlistPath) && statsMatch)
        assign(\.scriptsOutdated, installed && !scriptsMatch)

        loadHistory(share + "/history.tsv")

        let sincePath = share + "/stats-since"
        if changed(sincePath) {
            assign(\.statsSince, TimeInterval(contents(sincePath).trimmingCharacters(in: .whitespacesAndNewlines))
                .map(Date.init(timeIntervalSince1970:)))
        }

        let statsPath = share + "/stats.tsv"
        if changed(statsPath) {
            assign(\.stats, contents(statsPath).split(separator: "\n").compactMap { line in
                let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 5, let seconds = Double(parts[2]),
                      let received = Int64(parts[3]), let sent = Int64(parts[4]) else { return nil }
                return ServerStat(id: parts[0], name: parts[1], seconds: seconds, received: received, sent: sent)
            })
        }

        if changed(logPath) {
            let journal = contents(logPath)
            assign(\.log, Array(journal.split(separator: "\n").suffix(500).map(String.init)))
            assign(\.events, Journal.events(in: journal))
            // Tout le journal : les messages de WireGuard repoussent vite les connexions au-delà de 500 lignes
            assign(\.circuit, visits(inLog: journal))
            updateSwitches(log: journal)
            scanLog(journal)
        }
        watchTunnel()
    }

    /// Une seconde fenêtre affichée (graphique), 30 s sinon : les compteurs 64 bits
    /// ne repartent pas de zéro entre deux relevés, rien n'est perdu.
    /// 60 s en mode économie d'énergie, ou sans VPN quand aucune règle Wi-Fi n'attend un changement de réseau.
    var tickInterval: TimeInterval {
        if live.visible { return 1 }
        let relaxed = ProcessInfo.processInfo.isLowPowerModeEnabled || (tunnelInterface == nil && !WiFiRules.on)
        return relaxed ? 60 : 30
    }

    /// La mesure ne dépend pas de la fenêtre : elle continue, plus espacée, quand elle est fermée
    func startTicking() {
        timer?.invalidate()
        let interval = tickInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // Laisse macOS regrouper les réveils du processeur
        timer.tolerance = interval < 2 ? 0.2 : interval / 6
        // .common : continue aussi pendant l'ouverture d'un menu ou un défilement
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Une fenêtre principale à l'écran, pas seulement l'icône de la barre des menus
    func updateVisibility() {
        let visible = NSApp.windows.contains {
            $0.isVisible && !$0.isMiniaturized && $0.canBecomeMain && $0.occlusionState.contains(.visible)
        }
        guard visible != live.visible else { return }
        // Relevé immédiat avec l'ancien rythme, puis le nouveau
        tick()
        live.visible = visible
        startTicking()
    }

    func tick() {
        tickCount += 1
        let now = Date()
        // Contrôle de secours : les fichiers sont surveillés, mais un dossier peut apparaître ou disparaître
        if now.timeIntervalSince(lastRefresh) >= 29 {
            reload()
            watchFiles()
            backUpDaily(now: now)
        }
        // Après un échec (réseau pas encore prêt par exemple), nouvel essai sans attendre 15 minutes
        if now.timeIntervalSince(lastIPFetch) >= (ipError ? 60 : 900) { Task { await fetchIP() } }
        automate(now: now)

        // Toujours les cartes réseau : macOS compte presque en double ce qui est reçu sur utun
        let bytes = byteCounters()
        var moved: (UInt64, UInt64) = (0, 0)
        var sample: Sample?
        if let previous, previous.interface == tunnelInterface {
            let seconds = now.timeIntervalSince(previous.time)
            moved = traffic(from: previous.bytes, to: bytes, seconds: seconds)
            if tunnelInterface == nil, !bytes.isEmpty { recordOffline(moved, seconds: seconds, at: now) }
            if tunnelInterface != nil { noteTraffic(moved.0, seconds: seconds, at: now) }
            // Le graphique n'affiche que des points pris à une seconde d'écart
            if live.visible, seconds > 0, seconds <= 2 {
                sample = Sample(id: tickCount, down: Double(moved.0) / seconds, up: Double(moved.1) / seconds)
            }
        }
        previous = (now, tunnelInterface, bytes)
        // Seuls les points des 60 secondes affichées sont gardés, même s'il en manque
        live.record(sample, oldest: tickCount - 60, connection: trackConnection(moved))
        if now.timeIntervalSince(lastSave) >= 29 {
            lastSave = now
            saveOffline()
        }
        // Rythme à adapter (VPN démarré ou arrêté, économie d'énergie)
        if let timer, timer.timeInterval != tickInterval { startTicking() }
    }

    /// Relit l'état ; un changement de serveur demande la nouvelle adresse
    func reload() {
        let before = session
        refresh()
        lastRefresh = Date()
        if before != session { Task { await fetchIP() } }
    }

    /// Surveille le dossier partagé (fichiers remplacés ou recréés), le journal et les
    /// programmes installés. Appelé à nouveau par le contrôle de secours : un dossier
    /// créé à l'installation ou un journal recréé est alors pris en compte.
    func watchFiles() {
        let paths = [sharePath, logPath, helperPath]
        for (path, source) in watchers where !paths.contains(path) {
            source.cancel()
            watchers[path] = nil
        }
        for path in paths where watchers[path] == nil {
            let fd = open(path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: .main)
            source.setEventHandler { [weak self, weak source] in
                MainActor.assumeIsolated {
                    guard let self, let source else { return }
                    // Fichier ou dossier supprimé ou déplacé : à surveiller de nouveau
                    if !source.data.isDisjoint(with: [.delete, .rename]) {
                        source.cancel()
                        if self.watchers[path] === source { self.watchers[path] = nil }
                    }
                    self.scheduleReload()
                }
            }
            source.setCancelHandler { close(fd) }
            source.resume()
            watchers[path] = source
        }
    }

    /// Regroupe les événements d'une même écriture (un script modifie plusieurs fichiers)
    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reload()
                self.watchFiles()
            }
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }
}
