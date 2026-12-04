import Charts
import SwiftUI

// Historique du débit et du temps de réponse de chaque serveur : pour voir si un serveur se dégrade avec le temps

struct SpeedPoint: Codable, Equatable {
    var date: Date
    var mbps: Double
    /// Temps de réponse en millisecondes (absent des mesures faites avant la v2.21)
    var ms: Double?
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
        return SpeedResult.load().mapValues { [SpeedPoint(date: $0.date, mbps: $0.mbps, ms: $0.ms)] }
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

    /// Moyenne des dernières mesures comparée aux premières : mieux, moins bien ou stable.
    /// Pour le débit, plus haut est mieux ; pour le temps de réponse, plus bas est mieux.
    static func trend(_ values: [Double], metric: SpeedMetric) -> String? {
        guard values.count >= 4 else { return nil }
        let half = values.count / 2
        let before = values.prefix(half).reduce(0, +) / Double(half)
        let after = values.suffix(half).reduce(0, +) / Double(half)
        guard before > 0 else { return nil }
        let change = (after - before) / before
        let percent = Int((abs(change) * 100).rounded())
        guard abs(change) >= 0.25 else { return String(localized: "Stable dans le temps.") }
        switch metric {
        case .speed:
            return change < 0 ? String(localized: "En baisse : \(percent) % plus lent qu'au début.")
                : String(localized: "En hausse : \(percent) % plus rapide qu'au début.")
        case .latency:
            return change > 0 ? String(localized: "Répond \(percent) % moins vite qu'au début.")
                : String(localized: "Répond \(percent) % plus vite qu'au début.")
        }
    }
}

enum SpeedMetric: String, CaseIterable {
    case speed, latency

    func value(_ point: SpeedPoint) -> Double? {
        switch self {
        case .speed: point.mbps
        case .latency: point.ms
        }
    }

    func text(_ value: Double) -> String {
        switch self {
        case .speed: SpeedResult.text(value)
        case .latency: SpeedResult.msText(value)
        }
    }
}

/// Courbe du débit (ou du temps de réponse) d'un serveur choisi, dans la carte Débit des serveurs
struct SpeedChart: View {
    @EnvironmentObject var model: Model
    @StateObject private var chosen = Box<UUID?>(nil)
    @StateObject private var hovered = Box<Date?>(nil)
    @AppStorage("speedChartMetric") private var metric = SpeedMetric.speed

    /// Serveurs de la liste avec au moins 2 mesures
    private var servers: [Server] {
        model.library.servers.filter { (model.speedHistory[$0.id]?.count ?? 0) >= 2 }
    }

    var body: some View {
        let list = servers
        if !list.isEmpty {
            let id = selection(list)
            let points = (model.speedHistory[id] ?? []).filter { metric.value($0) != nil }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Picker("Mesure", selection: $metric) {
                        Text("Débit").tag(SpeedMetric.speed)
                        Text("Temps de réponse").tag(SpeedMetric.latency)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Spacer()
                    Picker("Serveur", selection: Binding(get: { id }, set: { chosen.value = $0 })) {
                        ForEach(list) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                if points.count >= 2 {
                    chart(points)
                    let values = points.compactMap(metric.value)
                    if let trend = SpeedHistory.trend(values, metric: metric) {
                        Text("\(trend) \(points.count) mesures.")
                            .font(.caption).foregroundStyle(.secondary)
                    } else {
                        Text("\(points.count) mesures. La tendance apparaît à partir de 4.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("Pas encore assez de mesures du temps de réponse pour ce serveur. Il est mesuré avec le débit, à chaque test.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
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
        let values = points.compactMap(metric.value)
        let average = values.reduce(0, +) / Double(max(values.count, 1))
        let near = hovered.value.flatMap { date in
            points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
        }
        let tint = metric == .speed ? Color.accentColor : Color.teal
        return Chart {
            ForEach(points, id: \.date) { point in
                let value = metric.value(point) ?? 0
                LineMark(x: .value("Date", point.date), y: .value("Valeur", value))
                    .interpolationMethod(.monotone)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                PointMark(x: .value("Date", point.date), y: .value("Valeur", value))
                    .symbolSize(near == point ? 70 : 28)
            }
            .foregroundStyle(tint)
            RuleMark(y: .value("Moyenne", average))
                .foregroundStyle(.secondary)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .annotation(position: .top, alignment: .leading) {
                    Text("moyenne \(metric.text(average))").font(.caption2).foregroundStyle(.secondary)
                }
            if let near, let value = metric.value(near) {
                RuleMark(x: .value("Date", near.date))
                    .foregroundStyle(.tertiary)
                    .annotation(position: .top, overflowResolution: .init(x: .fit, y: .disabled)) {
                        VStack(spacing: 1) {
                            Text(metric.text(value)).font(.caption.weight(.semibold)).monospacedDigit()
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
        .chartYAxisLabel(metric == .speed ? "Mbit/s" : "ms")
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
        .accessibilityLabel(metric == .speed
            ? "Courbe du débit : \(points.count) mesures, moyenne \(metric.text(average))."
            : "Courbe du temps de réponse : \(points.count) mesures, moyenne \(metric.text(average)).")
    }
}
