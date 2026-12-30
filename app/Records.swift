import SwiftUI

/// Ce que l'app retient de chaque serveur au fil des connexions, pour le bilan
/// et pour choisir le serveur suivant
struct ServerRecord: Codable, Equatable {
    /// Durées des derniers changements vers ce serveur, en secondes
    var switchTimes: [Double] = []
    /// Coupures pendant qu'il était utilisé (sans réponse, Internet bloqué, connexion instable)
    var drops: [Date] = []
    var lastUsed: Date?
    var uses = 0

    static let key = "serverRecords"
    /// Les 10 derniers changements suffisent pour une moyenne
    static let keptTimes = 10
    /// Les coupures comptent pendant 30 jours
    static let dropAge: TimeInterval = 30 * 86400

    var averageSwitch: Double? {
        switchTimes.isEmpty ? nil : switchTimes.reduce(0, +) / Double(switchTimes.count)
    }

    func recentDrops(_ now: Date = Date(), within age: TimeInterval = 7 * 86400) -> Int {
        drops.filter { now.timeIntervalSince($0) < age }.count
    }

    /// Entre 0,25 et 1 : un serveur lent à se connecter ou qui coupe souvent est moins choisi
    func preference(_ now: Date = Date()) -> Double {
        // Jusqu'à 5 s, aucun malus ; 10 s : moitié moins de chances ; 20 s : quatre fois moins
        let connect = averageSwitch.map { min(1, 5 / max($0, 5)) } ?? 1
        let stability = max(0.25, 1 - 0.15 * Double(recentDrops(now)))
        return max(0.25, connect * stability)
    }

    static func load() -> [UUID: ServerRecord] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONDecoder().decode([String: ServerRecord].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: stored.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    static func save(_ list: [UUID: ServerRecord]) {
        let stored = Dictionary(uniqueKeysWithValues: list.map { ($0.key.uuidString, $0.value) })
        UserDefaults.standard.set(try? JSONEncoder().encode(stored), forKey: key)
    }
}

extension Model {
    private func serverID(named name: String) -> UUID? {
        library.servers.first { $0.name == name }?.id
    }

    private func updateRecord(_ name: String?, _ change: (inout ServerRecord) -> Void) {
        guard let name, let id = serverID(named: name) else { return }
        var list = records.filter { key, _ in library.servers.contains { $0.id == key } }
        var entry = list[id] ?? ServerRecord()
        change(&entry)
        list[id] = entry
        records = list
        ServerRecord.save(list)
    }

    /// Ligne « connecté : … » du journal
    func recordConnected(_ name: String, now: Date = Date()) {
        lastConnectedName = name
        updateRecord(name) {
            $0.lastUsed = now
            $0.uses += 1
        }
    }

    /// Ligne « changement de serveur en 4,2 s » : elle suit toujours « connecté : … »
    func recordSwitchTime(_ seconds: Double) {
        updateRecord(lastConnectedName) {
            $0.switchTimes = Array(($0.switchTimes + [seconds]).suffix(ServerRecord.keptTimes))
        }
    }

    /// Le serveur utilisé a coupé
    func recordDrop(_ name: String, now: Date = Date()) {
        updateRecord(name) {
            $0.drops = $0.drops.filter { now.timeIntervalSince($0) < ServerRecord.dropAge } + [now]
        }
    }

    func clearRecords() {
        records = [:]
        ServerRecord.save([:])
        clearSwitches()
    }
}

/// Nom du serveur dans « sans réponse : Nom, … » ou « connexion instable : Nom, … »
func droppedServer(inLogLine line: String) -> String? {
    for prefix in ["sans réponse : ", "connexion instable : "] where line.hasPrefix(prefix) {
        let rest = line.dropFirst(prefix.count)
        // Les noms de serveurs ne contiennent pas « , » suivi d'une espace
        guard let comma = rest.range(of: ", ") else { return nil }
        return String(rest[..<comma.lowerBound])
    }
    return nil
}

// MARK: - Bilan des serveurs

/// Un serveur de la liste qui gêne : à retirer de la rotation ?
private func weakness(_ record: ServerRecord?, _ failure: ServerFailures?) -> String? {
    if failure?.dead == true { return String(localized: "Ne répond plus depuis plusieurs jours") }
    if let record, record.recentDrops() >= 3 { return String(localized: "Coupe souvent") }
    if let time = record?.averageSwitch, time >= 10 { return String(localized: "Lent à se connecter") }
    return nil
}

/// Tableau de tous les serveurs : note, débit, temps de connexion, coupures, dernière utilisation
struct ServerReportCard: View {
    @EnvironmentObject var model: Model
    @StateObject private var showAll = Box(false)

    private struct Row: Identifiable {
        let id: UUID
        let name: String
        let enabled: Bool
        let score: Double?
        let mbps: Double?
        let loss: Double?
        let record: ServerRecord?
        let failure: ServerFailures?
    }

    private var rows: [Row] {
        let scores = model.scores
        return model.library.servers.map {
            Row(id: $0.id, name: $0.name, enabled: $0.enabled, score: scores[$0.id], mbps: model.speeds[$0.id]?.mbps,
                loss: model.speeds[$0.id]?.loss,
                record: model.records[$0.id], failure: model.failures[$0.id])
        }
        // Les serveurs utilisés d'abord, les mieux notés en tête
        .sorted { a, b in
            if a.enabled != b.enabled { return a.enabled }
            return (a.score ?? -1, b.name) > (b.score ?? -1, a.name)
        }
    }

    var body: some View {
        let rows = rows
        let shown = showAll.value ? rows : Array(rows.prefix(12))
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Bilan des serveurs", systemImage: "list.bullet.rectangle")
                    .font(.headline)
                Spacer()
                if !model.records.isEmpty || !model.switches.isEmpty {
                    Button("Remettre à zéro") { model.clearRecords() }
                        .buttonStyle(SoftStyle(height: 28))
                        .help("Oublier les temps de connexion, coupures et dates d'utilisation notés jusqu'ici")
                }
            }
            Text("Temps de connexion : moyenne des 10 derniers changements. Coupures : sur les 7 derniers jours. Pertes : données perdues en route au dernier test de débit. Les serveurs lents à se connecter, qui coupent souvent ou perdent des données sont moins choisis.")
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("Serveur")
                    Text("Note")
                    Text("Débit")
                    Text("Pertes").help("Données perdues en route pendant le dernier test de débit")
                    Text("Connexion")
                    Text("Coupures")
                    Text("Utilisé")
                }
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
                Divider()
                ForEach(shown) { row in
                    GridRow {
                        HStack(spacing: 6) {
                            if let reason = weakness(row.record, row.failure) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(Theme.exposed)
                                    .help(String(localized: "\(reason) : à retirer de la rotation ?"))
                                    .accessibilityLabel(reason)
                            }
                            Text(row.name).lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(row.enabled ? .primary : .secondary)
                        }
                        Group {
                            if let score = row.score { ScoreLabel(score: score) } else { Text("—").foregroundStyle(.tertiary) }
                        }
                        cell(row.mbps.map { SpeedResult.text($0) })
                        cell(row.loss.map { "\(SpeedResult.lossPercent($0)) %" })
                        cell(row.record?.averageSwitch.map {
                            String(localized: "\($0.formatted(.number.precision(.fractionLength(1)))) s")
                        })
                        cell(row.record.map { "\($0.recentDrops())" })
                        cell(row.record?.lastUsed.map { $0.formatted(.relative(presentation: .named)) })
                    }
                    .font(.callout).monospacedDigit()
                }
            }
            if rows.count > 12 {
                Button(showAll.value ? "Afficher moins" : "Afficher les \(rows.count) serveurs") { showAll.value.toggle() }
                    .buttonStyle(SoftStyle(height: 28))
            }
        }
        .statCard()
    }

    private func cell(_ text: String?) -> some View {
        Text(text ?? "—").foregroundStyle(text == nil ? .tertiary : .primary).lineLimit(1)
    }
}
