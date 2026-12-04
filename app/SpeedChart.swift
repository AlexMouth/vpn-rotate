import Charts
import SwiftUI

// Historique du débit de chaque serveur : pour voir si un serveur ralentit avec le temps

struct SpeedPoint: Codable, Equatable {
    var date: Date
    var mbps: Double
}

enum SpeedHistory {
    private static let key = "speedHistory"
    /// Gardé 120 jours, au plus 60 mesures par serveur
    static let days = 120
    static let perServer = 60

    static func load() -> [UUID: [SpeedPoint]] {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([String: [SpeedPoint]].self, from: data) {
            return Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
        }
        // Première fois : on part des dernières mesures connues
        return SpeedResult.load().mapValues { [SpeedPoint(date: $0.date, mbps: $0.mbps)] }
    }

    static func save(_ history: [UUID: [SpeedPoint]]) {
        let plain = Dictionary(uniqueKeysWithValues: history.map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(plain) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Ajoute une mesure, retire les trop anciennes
    static func append(_ point: SpeedPoint, to list: [SpeedPoint]) -> [SpeedPoint] {
        let limit = point.date.addingTimeInterval(-TimeInterval(days * 86400))
        let kept = (list + [point]).filter { $0.date >= limit }.sorted { $0.date < $1.date }
        return Array(kept.suffix(perServer))
    }

    /// Moyenne des dernières mesures comparée aux premières : en hausse, en baisse ou stable
    static func trend(_ points: [SpeedPoint]) -> String? {
        guard points.count >= 4 else { return nil }
        let half = points.count / 2
        let before = points.prefix(half).map(\.mbps).reduce(0, +) / Double(half)
        let after = points.suffix(half).map(\.mbps).reduce(0, +) / Double(half)
        guard before > 0 else { return nil }
        let change = (after - before) / before
        if change <= -0.25 { return "En baisse : \(Int((-change * 100).rounded())) % plus lent qu'au début." }
        if change >= 0.25 { return "En hausse : \(Int((change * 100).rounded())) % plus rapide qu'au début." }
        return "Stable dans le temps."
    }
}

/// Courbe du débit d'un serveur choisi, dans la carte Débit des serveurs
struct SpeedChart: View {
    @EnvironmentObject var model: Model
    @StateObject private var chosen = Box<UUID?>(nil)
    @StateObject private var hovered = Box<Date?>(nil)

    /// Serveurs de la liste avec au moins 2 mesures
    private var servers: [Server] {
        model.library.servers.filter { (model.speedHistory[$0.id]?.count ?? 0) >= 2 }
    }

    var body: some View {
        let list = servers
        if !list.isEmpty {
            let id = selection(list)
            let points = model.speedHistory[id] ?? []
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Débit dans le temps").font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("Serveur", selection: Binding(get: { id }, set: { chosen.value = $0 })) {
                        ForEach(list) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                chart(points)
                if let trend = SpeedHistory.trend(points) {
                    Text(trend + " \(points.count) mesures.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("\(points.count) mesures. La tendance apparaît à partir de 4.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Divider()
            }
        }
    }

    /// Le serveur choisi, sinon le serveur connecté, sinon le premier
    private func selection(_ list: [Server]) -> UUID {
        if let id = chosen.value, list.contains(where: { $0.id == id }) { return id }
        if let id = model.connectedServer, list.contains(where: { $0.id == id }) { return id }
        return list[0].id
    }

    private func chart(_ points: [SpeedPoint]) -> some View {
        let average = points.map(\.mbps).reduce(0, +) / Double(max(points.count, 1))
        let near = hovered.value.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
        return Chart {
            ForEach(points, id: \.date) { point in
                LineMark(x: .value("Date", point.date), y: .value("Débit", point.mbps))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                PointMark(x: .value("Date", point.date), y: .value("Débit", point.mbps))
                    .symbolSize(near == point ? 70 : 28)
            }
            .foregroundStyle(Color.accentColor)
            RuleMark(y: .value("Moyenne", average))
                .foregroundStyle(.secondary)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .annotation(position: .top, alignment: .leading) {
                    Text("moyenne \(SpeedResult.text(average))").font(.caption2).foregroundStyle(.secondary)
                }
            if let near {
                RuleMark(x: .value("Date", near.date))
                    .foregroundStyle(.tertiary)
                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                        VStack(spacing: 1) {
                            Text(SpeedResult.text(near.mbps)).font(.caption.weight(.semibold)).monospacedDigit()
                            Text(near.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 6).padding(.vertical, 3)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                    }
            }
        }
        .chartYAxis {
            AxisMarks { value in
                AxisGridLine().foregroundStyle(.quaternary)
                AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v))") } }
            }
        }
        .chartYAxisLabel("Mbit/s")
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                AxisValueLabel(format: .dateTime.day().month(.abbreviated))
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard let frame = proxy.plotFrame else { return }
                            hovered.value = proxy.value(atX: location.x - geo[frame].origin.x, as: Date.self)
                        case .ended:
                            hovered.value = nil
                        }
                    }
            }
        }
        .frame(height: 140)
        .accessibilityLabel("Courbe du débit : \(points.count) mesures, moyenne \(SpeedResult.text(average)).")
    }
}
