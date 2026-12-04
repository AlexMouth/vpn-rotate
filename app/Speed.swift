import SwiftUI

// Test de débit : vitesse réelle de téléchargement à travers chaque serveur

/// Débit mesuré d'un serveur
struct SpeedResult: Codable, Equatable {
    var mbps: Double
    var date: Date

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
}

enum SpeedProbe {
    /// Test de vitesse public de Cloudflare : renvoie le nombre d'octets demandé
    static let base = ProcessInfo.processInfo.environment["VPNROTATE_SPEED_URL"]
        ?? "https://speed.cloudflare.com/__down"

    /// Télécharge par morceaux de 5 Mo pendant environ 8 secondes (40 Mo au plus). nil : échec.
    static func measure(seconds: Double = 8, maxBytes: Int = 40_000_000) async -> Double? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 25
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        guard let url = URL(string: base + "?bytes=5000000") else { return nil }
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
        return Double(total) * 8 / elapsed / 1_000_000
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
    func record(_ mbps: Double, for server: UUID) {
        speeds[server] = SpeedResult(mbps: mbps, date: Date())
        SpeedResult.save(speeds)
        speedHistory[server] = SpeedHistory.append(SpeedPoint(date: Date(), mbps: mbps), to: speedHistory[server] ?? [])
        SpeedHistory.save(speedHistory)
    }

    /// Mesure le serveur actuel (ou la connexion sans VPN) et renvoie une phrase
    func measureCurrentSpeed() async -> String {
        guard speedStatus == nil else { return "Un test de débit est déjà en cours." }
        let id = currentID, server = connectedServer, name = currentName, change = session
        let connected = id != nil && tunnelInterface != nil && paused == nil && !busy
        speedStatus = connected ? "Mesure de \(name ?? "ce serveur")…" : "Mesure sans VPN…"
        defer { speedStatus = nil }
        guard let mbps = await SpeedProbe.measure() else {
            return "Mesure impossible : connexion trop lente ou coupée."
        }
        guard connected else { return "Débit sans VPN : \(SpeedResult.text(mbps))." }
        guard let server, currentID == id, session == change else {
            return "Le serveur a changé pendant la mesure : résultat ignoré."
        }
        record(mbps, for: server)
        return "\(name ?? "Serveur") : \(SpeedResult.text(mbps))."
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
        speedStatus = "Préparation…"
        autoSpeedRunning = auto
        speedTask = Task { @MainActor in
            var measured = 0
            for (index, entry) in entries.enumerated() {
                guard !Task.isCancelled, installed, paused == nil else { break }
                speedStatus = (auto ? "Mesure de la semaine, serveur " : "Serveur ") + "\(index + 1) sur \(entries.count) : \(entry.name)"
                if currentID != entry.id {
                    guard await waitIdle() else { break }
                    changeNow(entry.id)
                }
                guard await waitConnected(to: entry.id) else { continue }
                let change = session
                if let mbps = await SpeedProbe.measure(), !Task.isCancelled,
                   currentID == entry.id, session == change {
                    record(mbps, for: entry.server)
                    measured += 1
                }
            }
            // Retour au serveur de départ
            if let start, await waitIdle(), installed, paused == nil, currentID != start {
                speedStatus = "Retour au serveur de départ…"
                changeNow(start)
            }
            let plural = measured > 1 ? "s" : ""
            if auto {
                autoSpeedRunning = false
                if Task.isCancelled {
                    log(.remeasure, "Mesure de la semaine interrompue : \(measured) serveur\(plural) mesuré\(plural).")
                } else {
                    log(.remeasure, "Mesure de la semaine : \(measured) serveur\(plural) sur \(entries.count) mesuré\(plural).")
                }
            } else {
                message = Task.isCancelled ? "Test de débit arrêté (\(measured) serveur\(measured > 1 ? "s" : "") mesuré\(measured > 1 ? "s" : ""))."
                    : measured == entries.count ? nil
                    : "\(entries.count - measured) serveur\(entries.count - measured > 1 ? "s" : "") n'\(entries.count - measured > 1 ? "ont" : "a") pas pu être mesuré\(entries.count - measured > 1 ? "s" : "")."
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
            message = "Il resterait moins de 2 serveurs dans la rotation : rien n'a été décoché."
            return
        }
        library = new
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
        SettingsCard(symbol: "speedometer", color: .orange, title: "Débit des serveurs",
                     subtitle: "Vitesse réelle de téléchargement à travers chaque serveur, via le test de vitesse de Cloudflare. Environ 40 Mo par serveur.") {
            Toggle(isOn: $switchWhenSlow) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Changer de serveur si la connexion rame")
                    Text("Petit contrôle toutes les 5 minutes (100 Ko). Sous 3 Mbit/s, passage au serveur suivant, avec une notification.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            Toggle(isOn: $preferFast) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Revenir plus souvent sur les serveurs rapides")
                    Text(model.speeds.count >= 2
                         ? "Le serveur suivant est tiré au sort, avec plus de chances pour les plus rapides. Remplace l'ordre choisi tant que l'app est ouverte."
                         : "Mesurez d'abord au moins 2 serveurs : en attendant, l'ordre choisi s'applique.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
            Toggle(isOn: $weekly) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Remesurer les serveurs chaque semaine")
                    Text("La nuit, entre 1 h et 6 h, quand le Mac n'est pas utilisé depuis 15 minutes. Environ 40 Mo par serveur. S'arrête dès que vous revenez.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.switch)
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
                            .font(.caption).foregroundStyle(.secondary)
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
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
            } else if let text = lastText.value {
                Text(text).font(.callout).foregroundStyle(.secondary)
            }
            if !model.canTestAllSpeeds && model.speedTask == nil {
                Text("Le test de toute la rotation demande le VPN en marche, en rotation, avec les réglages appliqués.")
                    .font(.caption).foregroundStyle(.secondary)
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
                                Text("lent").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                            }
                            if !server.enabled {
                                Text("hors rotation").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(SpeedResult.text(result.mbps)).monospacedDigit().font(.callout.weight(.medium))
                        }
                        GeometryReader { geo in
                            Capsule().fill(.quaternary)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(slow.contains(server.id) ? Color.orange : Color.accentColor)
                                        .frame(width: max(4, geo.size.width * result.mbps / best))
                                }
                        }
                        .frame(height: 4)
                        Text(result.date.formatted(.relative(presentation: .named)))
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    .accessibilityElement(children: .combine)
                }
                if !slow.isEmpty && !model.library.single {
                    Divider()
                    HStack {
                        Text("\(slow.count) serveur\(slow.count > 1 ? "s" : "") deux fois plus lent\(slow.count > 1 ? "s" : "") que le plus rapide.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Retirer de la rotation") { model.dropSlowServers() }
                    }
                    Text("Ils restent dans la liste, simplement décochés. Appliquez ensuite pour mettre la rotation à jour.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func color(_ kind: SmartEvent.Kind) -> Color {
        switch kind {
        case .remeasure, .wake: .accentColor
        case .hold: .teal
        case .app: .purple
        case .slow, .pause: .orange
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
