import SwiftUI

// Test de débit : vitesse réelle de téléchargement à travers chaque serveur

/// Débit mesuré d'un serveur
struct SpeedResult: Codable, Equatable {
    var mbps: Double
    var date: Date
    /// Temps de réponse en millisecondes (absent des mesures faites avant la v2.21)
    var ms: Double?
    /// Part des données perdues en route, de 0 à 1 (absente avant la v2.42, ou si elle n'a pas pu être mesurée)
    var loss: Double?

    private static let key = "serverSpeeds"

    static func load() -> [UUID: SpeedResult] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([String: SpeedResult].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }

    static func save(_ speeds: [UUID: SpeedResult]) {
        let plain = Dictionary(uniqueKeysWithValues: speeds.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(plain) { UserDefaults.standard.set(data, forKey: key) }
    }

    static func text(_ mbps: Double) -> String {
        mbps < 10 ? String(format: "%.1f Mbit/s", mbps) : String(format: "%.0f Mbit/s", mbps)
    }

    static func msText(_ ms: Double) -> String { String(format: "%.0f ms", ms) }

    /// À partir de 2 %, les appels et les jeux commencent à sauter
    static let badLoss = 0.02

    static func lossPercent(_ loss: Double) -> Int { Int((loss * 100).rounded()) }

    static func lossText(_ loss: Double) -> String {
        let percent = lossPercent(loss)
        return percent == 0 ? String(localized: "aucune perte") : String(localized: "\(percent) % de pertes")
    }
}

/// Résultat d'une mesure : débit, temps de réponse et pertes
struct SpeedSample {
    var mbps: Double
    var ms: Double?
    var loss: Double?

    var text: String {
        let speed = ms.map { String(localized: "\(SpeedResult.text(mbps)), réponse en \(SpeedResult.msText($0))") }
            ?? SpeedResult.text(mbps)
        return loss.map { "\(speed), \(SpeedResult.lossText($0))" } ?? speed
    }
}

enum SpeedProbe {
    /// Test de vitesse public de Cloudflare : renvoie le nombre d'octets demandé
    static let base = ProcessInfo.processInfo.environment["VPNROTATE_SPEED_URL"]
        ?? "https://speed.cloudflare.com/__down"

    /// Temps de réponse, pertes, puis téléchargement par morceaux de 5 Mo pendant environ 8 secondes (40 Mo au plus).
    /// Les pertes sont comptées avant : le téléchargement remplit la connexion et en causerait lui-même.
    /// nil : échec.
    static func measure(seconds: Double = 8, maxBytes: Int = 40_000_000, countLoss: Bool = true) async -> SpeedSample? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let url = URL(string: base + "?bytes=5000000") else { return nil }
        let ms = await latency(session)
        let lost = countLoss && ms != nil ? await loss() : nil
        var total = 0
        let start = Date()
        while Date().timeIntervalSince(start) < seconds, total < maxBytes {
            if Task.isCancelled { return nil }
            do {
                let (data, response) = try await session.data(from: url)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { break }
                total += data.count
            } catch {
                break
            }
        }
        let elapsed = Date().timeIntervalSince(start)
        guard total >= 1_000_000, elapsed > 0 else { return nil }
        return SpeedSample(mbps: Double(total) * 8 / elapsed / 1_000_000, ms: ms, loss: lost)
    }

    /// Part des données perdues entre le Mac et Cloudflare, à travers le serveur
    private static func loss() async -> Double? {
        guard let host = URL(string: base)?.host else { return nil }
        let stop = PingCancel()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(returning: Pinger.loss(to: host) { stop.cancelled })
                }
            }
        } onCancel: { stop.cancel() }
    }

    /// Temps de réponse : 6 requêtes vides sur la même connexion. La première (ouverture de la
    /// connexion chiffrée) est ignorée, on garde la valeur du milieu des 5 autres, en millisecondes.
    static func latency(_ session: URLSession) async -> Double? {
        guard let url = URL(string: base + "?bytes=0") else { return nil }
        var times: [Double] = []
        for index in 0..<6 {
            if Task.isCancelled { return nil }
            let start = Date()
            guard let (_, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
            if index > 0 { times.append(Date().timeIntervalSince(start) * 1000) }
        }
        return times.sorted()[times.count / 2]
    }

    /// Petit téléchargement (100 Ko) pour repérer une connexion qui rame. Durée en secondes, nil : échec.
    static func quickCheck() async -> TimeInterval? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 8
        config.timeoutIntervalForResource = 10
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let url = URL(string: base + "?bytes=100000") else { return nil }
        let start = Date()
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count >= 100_000 else { return nil }
        return Date().timeIntervalSince(start)
    }
}

extension Model {
    func record(_ sample: SpeedSample, for server: UUID) {
        // Un contrôle rapide ne compte pas les pertes : on garde les dernières connues
        speeds[server] = SpeedResult(mbps: sample.mbps, date: Date(), ms: sample.ms, loss: sample.loss ?? speeds[server]?.loss)
        SpeedResult.save(speeds)
        let point = SpeedPoint(date: Date(), mbps: sample.mbps, ms: sample.ms)
        speedHistory[server] = SpeedHistory.append(point, to: speedHistory[server] ?? [])
        SpeedHistory.save(speedHistory)
    }

    /// Mesure le serveur actuel (ou la connexion sans VPN) et renvoie une phrase
    func measureCurrentSpeed() async -> String {
        guard speedStatus == nil else { return String(localized: "Un test de débit est déjà en cours.") }
        let id = currentID, server = connectedServer, name = currentName, change = session
        let connected = id != nil && tunnelInterface != nil && paused == nil && !busy
        speedStatus = connected ? String(localized: "Mesure de \(name ?? String(localized: "ce serveur"))…") : String(localized: "Mesure sans VPN…")
        defer { speedStatus = nil }
        guard let sample = await SpeedProbe.measure() else {
            return String(localized: "Mesure impossible : connexion trop lente ou coupée.")
        }
        guard connected else { return String(localized: "Débit sans VPN : \(sample.text).") }
        guard let server, currentID == id, session == change else {
            return String(localized: "Le serveur a changé pendant la mesure : résultat ignoré.")
        }
        record(sample, for: server)
        return String(localized: "\(name ?? String(localized: "Serveur")) : \(sample.text).")
    }

    /// Possible seulement en rotation, VPN en marche et réglages appliqués
    var canTestAllSpeeds: Bool {
        guard let applied else { return false }
        return installed && !busy && paused == nil && !applied.single && !pending && !scriptsOutdated
            && applied.selected.count >= 2
    }

    /// Passe sur chaque serveur de la rotation, mesure son débit, puis revient au serveur de départ
    /// auto : mesure de la semaine, lancée toute seule (résultat dans l'historique, pas de message)
    func testAllSpeeds(auto: Bool = false) {
        guard speedStatus == nil, canTestAllSpeeds, let applied else { return }
        let entries = applied.selected.enumerated().map {
            (id: String(format: "vpn%02d", $0.offset + 1), server: $0.element.id, name: $0.element.name)
        }
        let start = currentID
        speedStatus = String(localized: "Préparation…")
        autoSpeedRunning = auto
        speedTask = Task { @MainActor in
            var measured = 0
            for (index, entry) in entries.enumerated() {
                guard !Task.isCancelled, installed, paused == nil else { break }
                speedStatus = auto ? String(localized: "Mesure de la semaine, serveur \(index + 1) sur \(entries.count) : \(entry.name)")
                    : String(localized: "Serveur \(index + 1) sur \(entries.count) : \(entry.name)")
                if currentID != entry.id {
                    guard await waitIdle() else { break }
                    changeNow(entry.id)
                }
                guard await waitConnected(to: entry.id) else { continue }
                let change = session
                if let sample = await SpeedProbe.measure(), !Task.isCancelled,
                   currentID == entry.id, session == change {
                    record(sample, for: entry.server)
                    measured += 1
                }
            }
            // Retour au serveur de départ
            if let start, await waitIdle(), installed, paused == nil, currentID != start {
                speedStatus = String(localized: "Retour au serveur de départ…")
                changeNow(start)
            }
            if auto {
                autoSpeedRunning = false
                if Task.isCancelled {
                    log(.remeasure, measured > 1 ? String(localized: "Mesure de la semaine interrompue : \(measured) serveurs mesurés.")
                        : String(localized: "Mesure de la semaine interrompue : \(measured) serveur mesuré."))
                } else {
                    log(.remeasure, measured > 1 ? String(localized: "Mesure de la semaine : \(measured) serveurs sur \(entries.count) mesurés.")
                        : String(localized: "Mesure de la semaine : \(measured) serveur sur \(entries.count) mesuré."))
                }
            } else {
                message = Task.isCancelled ? (measured > 1 ? String(localized: "Test de débit arrêté (\(measured) serveurs mesurés).")
                                               : String(localized: "Test de débit arrêté (\(measured) serveur mesuré)."))
                    : measured == entries.count ? nil
                    : entries.count - measured > 1 ? String(localized: "\(entries.count - measured) serveurs n'ont pas pu être mesurés.")
                    : String(localized: "1 serveur n'a pas pu être mesuré.")
            }
            speedStatus = nil
            speedTask = nil
        }
    }

    func cancelSpeedTest() { speedTask?.cancel() }

    private func waitIdle() async -> Bool {
        for _ in 0..<60 where busy {
            try? await Task.sleep(for: .seconds(1))
        }
        return !busy
    }

    private func waitConnected(to id: String) async -> Bool {
        for _ in 0..<60 {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled || !installed || paused != nil { return false }
            if currentID == id, tunnelInterface != nil, !busy {
                // Laisse la connexion se stabiliser
                try? await Task.sleep(for: .seconds(2))
                return currentID == id && !Task.isCancelled
            }
        }
        return false
    }

    /// Serveurs de la rotation deux fois plus lents que le plus rapide mesuré
    var slowServers: [UUID] {
        let measured = library.servers.filter(\.enabled).compactMap { s in speeds[s.id].map { (s.id, $0.mbps) } }
        guard measured.count >= 2, let best = measured.map(\.1).max() else { return [] }
        return measured.filter { $0.1 < best / 2 }.map(\.0)
    }

    /// Décoche les serveurs lents. Les réglages restent à appliquer, comme pour un décochage à la main.
    func dropSlowServers() {
        let slow = Set(slowServers)
        var new = library
        for index in new.servers.indices where slow.contains(new.servers[index].id) {
            new.servers[index].enabled = false
        }
        guard new.servers.filter(\.enabled).count >= 2 else {
            message = String(localized: "Il resterait moins de 2 serveurs dans la rotation : rien n'a été décoché.")
            return
        }
        library = new
    }
}

/// Étiquette « 3 % de pertes »
struct LossLabel: View {
    let loss: Double

    var body: some View {
        Text(SpeedResult.lossText(loss)).monospacedDigit()
            .foregroundStyle(loss >= SpeedResult.badLoss ? Theme.warm : Theme.dim)
            .help("Données perdues en route pendant le dernier test de débit. À partir de 2 %, les appels et les jeux peuvent sauter. Si tous les serveurs en perdent, cela vient plutôt de votre connexion.")
    }
}

/// Carte des Réglages
struct SpeedCard: View {
    @EnvironmentObject var model: Model
    @StateObject private var lastText = Box<String?>(nil)
    @AppStorage(SmartRotation.slowKey) private var switchWhenSlow = true
    @AppStorage(SmartRotation.fastKey) private var preferFast = true
    @AppStorage(SmartRotation.weeklyKey) private var weekly = true
    @StateObject private var showAllLog = Box(false)

    var body: some View {
        SettingsCard(symbol: "speedometer", title: "Débit des serveurs",
                     subtitle: "Vitesse réelle de téléchargement et données perdues à travers chaque serveur, via le test de vitesse de Cloudflare. Environ 40 Mo par serveur.") {
            Toggle(isOn: $switchWhenSlow) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changer de serveur si la connexion rame")
                    Text("Petit contrôle toutes les 5 minutes (100 Ko). Sous 3 Mbit/s, passage au serveur suivant, avec une notification. Une connexion qui coupe 3 fois en 15 minutes change aussi de serveur, même si ce réglage est coupé.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            Toggle(isOn: $preferFast) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Revenir plus souvent sur les serveurs rapides")
                    Text(model.speeds.count >= 2
                         ? "Le serveur suivant est tiré au sort, avec plus de chances pour les plus rapides, et moins pour ceux qui mettent longtemps à se connecter, coupent souvent ou perdent des données. Remplace l'ordre choisi tant que l'app est ouverte."
                         : "Mesurez d'abord au moins 2 serveurs : en attendant, l'ordre choisi s'applique.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            Toggle(isOn: $weekly) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Remesurer les serveurs chaque semaine")
                    Text("La nuit, entre 1 h et 6 h, quand le Mac n'est pas utilisé depuis 15 minutes. Environ 40 Mo par serveur. S'arrête dès que vous revenez.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.setting)
            if !model.smartLog.isEmpty {
                Divider()
                HStack {
                    Text("Ce que l'app a fait toute seule").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("Effacer") { model.clearSmartLog() }
                        .buttonStyle(.borderless).controlSize(.small)
                }
                let events = showAllLog.value ? model.smartLog : Array(model.smartLog.prefix(5))
                ForEach(events) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: icon(event.kind))
                            .foregroundStyle(color(event.kind))
                            .frame(width: 16)
                        Text(event.text).font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Text(event.date.formatted(.relative(presentation: .named)))
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                            .help(event.date.formatted(date: .abbreviated, time: .shortened))
                    }
                    .accessibilityElement(children: .combine)
                }
                if model.smartLog.count > 5 {
                    Button(showAllLog.value ? "Afficher moins" : "Tout afficher (\(model.smartLog.count))") {
                        showAllLog.value.toggle()
                    }
                    .buttonStyle(.borderless).controlSize(.small)
                }
            }
            Divider()
            HStack(spacing: 8) {
                Button {
                    Task { lastText.value = await model.measureCurrentSpeed() }
                } label: {
                    Label("Mesurer le serveur actuel", systemImage: "gauge.with.dots.needle.67percent")
                }
                .disabled(model.speedStatus != nil)
                if model.speedTask != nil {
                    Button("Arrêter", role: .cancel) { model.cancelSpeedTest() }
                } else {
                    Button("Tester toute la rotation") {
                        lastText.value = nil
                        model.testAllSpeeds()
                    }
                    .disabled(model.speedStatus != nil || !model.canTestAllSpeeds)
                    .help("Passe sur chaque serveur de la rotation, puis revient au serveur actuel.")
                }
                Spacer()
            }
            if let status = model.speedStatus {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(status).font(.callout).foregroundStyle(Theme.dim)
                }
            } else if let text = lastText.value {
                Text(text).font(.callout).foregroundStyle(Theme.dim)
            }
            if !model.canTestAllSpeeds && model.speedTask == nil {
                Text("Le test de toute la rotation demande le VPN en marche, en rotation, avec les réglages appliqués.")
                    .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let rows = results
            if !rows.isEmpty {
                Divider()
                SpeedChart()
                let best = rows.map(\.1.mbps).max() ?? 1
                let slow = Set(model.slowServers)
                ForEach(rows, id: \.0.id) { server, result in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(server.name).lineLimit(1)
                            if slow.contains(server.id) {
                                Text("lent").font(.caption.weight(.semibold)).foregroundStyle(Theme.exposed)
                            }
                            if !server.enabled {
                                Text("hors rotation").font(.system(size: 12)).foregroundStyle(Theme.dim)
                            }
                            Spacer()
                            if let loss = result.loss, SpeedResult.lossPercent(loss) > 0 { LossLabel(loss: loss).font(.caption) }
                            if let ms = result.ms {
                                Text(SpeedResult.msText(ms)).monospacedDigit().font(.caption)
                                    .foregroundStyle(Theme.dim)
                                    .help("Temps de réponse")
                            }
                            Text(SpeedResult.text(result.mbps)).monospacedDigit().font(.callout.weight(.medium))
                        }
                        GeometryReader { geo in
                            Capsule().fill(.quaternary)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(slow.contains(server.id) ? Theme.exposed : Theme.action)
                                        .frame(width: max(4, geo.size.width * result.mbps / best))
                                }
                        }
                        .frame(height: 4)
                        Text(result.date.formatted(.relative(presentation: .named)))
                            .font(.system(size: 11)).foregroundStyle(Theme.dim)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !slow.isEmpty && !model.library.single {
                    Divider()
                    HStack {
                        Text(slow.count > 1 ? String(localized: "\(slow.count) serveurs deux fois plus lents que le plus rapide.")
                             : String(localized: "1 serveur deux fois plus lent que le plus rapide."))
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Retirer de la rotation") { model.dropSlowServers() }
                    }
                    Text("Ils restent dans la liste, simplement décochés. Appliquez ensuite pour mettre la rotation à jour.")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func color(_ kind: SmartEvent.Kind) -> Color {
        switch kind {
        case .remeasure, .wake: Theme.accent
        case .hold: Theme.dim
        case .app: Theme.dim
        case .slow, .pause: Theme.exposed
        }
    }

    private func icon(_ kind: SmartEvent.Kind) -> String {
        switch kind {
        case .slow: "tortoise.fill"
        case .pause: "pause.circle.fill"
        case .remeasure: "arrow.clockwise.circle.fill"
        case .hold: "hand.raised.fill"
        case .app: "app.badge.fill"
        case .wake: "sunrise.fill"
        }
    }

    private var results: [(Server, SpeedResult)] {
        model.library.servers.compactMap { s in model.speeds[s.id].map { (s, $0) } }
            .sorted { $0.1.mbps > $1.1.mbps }
    }
}
