import Charts
import SwiftUI

// Durée de chaque changement de serveur, lue dans le journal : pour voir si les changements vont plus vite ou moins vite

struct SwitchPoint: Codable, Equatable {
    var date: Date
    var server: String
    var seconds: Double
}

enum SwitchHistory {
    private static let key = "switchHistory"
    private static let clearedKey = "switchHistoryCleared"
    /// Environ trois jours de rotation toutes les 15 minutes ; bien plus avec un rythme normal
    static let limit = 300
    /// Nombre de changements récents comparés aux précédents
    static let recent = 10

    static func load() -> [SwitchPoint] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([SwitchPoint].self, from: data)) ?? []
    }

    static func save(_ list: [SwitchPoint]) {
        if let data = try? JSONEncoder().encode(list) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Dernière remise à zéro : le journal garde les anciens changements, il ne faut pas les reprendre
    static var cleared: Date? {
        get { UserDefaults.standard.object(forKey: clearedKey) as? Date }
        set { UserDefaults.standard.set(newValue, forKey: clearedKey) }
    }

    /// Changements écrits dans le journal après cette date. Les démarrages (« connexion en… ») sont laissés
    /// de côté : aucun serveur à quitter, ils sont toujours plus courts et fausseraient la comparaison.
    static func read(log: String, after floor: Date?) -> [SwitchPoint] {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        var server: String?
        var result: [SwitchPoint] = []
        for line in log.split(separator: "\n") {
            guard let first = line.utf8.first, first >= UInt8(ascii: "0"), first <= UInt8(ascii: "9") else { continue }
            let message = line.dropFirst(20)
            if message.hasPrefix("connecté : ") {
                server = String(message.dropFirst("connecté : ".count))
            } else if message.hasPrefix("changement de serveur en "), let name = server, let seconds = switchSeconds(message),
                      let date = format.date(from: String(line.prefix(19))) {
                server = nil
                if let floor, date <= floor { continue }
                result.append(SwitchPoint(date: date, server: name, seconds: seconds))
            }
        }
        return result
    }

    /// Ajoute les changements nouveaux du journal à ceux déjà gardés : le journal, lui, est raccourci de temps en temps
    static func merge(_ known: [SwitchPoint], log: String, cleared: Date?, now: Date = Date()) -> [SwitchPoint] {
        // Une date dans le futur (horloge déréglée) empêcherait tout ajout
        let kept = known.filter { $0.date <= now.addingTimeInterval(3600) }
        let floor = [kept.last?.date, cleared].compactMap { $0 }.max()
        return Array((kept + read(log: log, after: floor)).suffix(limit))
    }

    static func average(_ points: some Collection<SwitchPoint>) -> Double? {
        points.isEmpty ? nil : points.map(\.seconds).reduce(0, +) / Double(points.count)
    }

    /// Moyenne des derniers changements et de ceux d'avant (nil : pas encore assez pour comparer)
    static func comparison(_ points: [SwitchPoint]) -> (recent: Double, before: Double)? {
        guard points.count >= recent * 2, let new = average(points.suffix(recent)),
              let old = average(points.dropLast(recent)) else { return nil }
        return (new, old)
    }

    struct ServerAverage: Identifiable, Equatable {
        var id: String { name }
        let name: String
        let count: Int
        let seconds: Double
    }

    /// Moyenne de chaque serveur, le plus lent d'abord
    static func byServer(_ points: [SwitchPoint]) -> [ServerAverage] {
        Dictionary(grouping: points, by: \.server)
            .map { ServerAverage(name: $0.key, count: $0.value.count, seconds: average($0.value) ?? 0) }
            .sorted { ($1.seconds, $0.name) < ($0.seconds, $1.name) }
    }

    /// Rangs où écrire la date : le premier changement de chaque jour, sans que deux dates se touchent
    static func dayMarks(_ points: [SwitchPoint], calendar: Calendar = .current) -> [Int] {
        let gap = max(1, points.count / 7)
        var marks: [Int] = []
        for index in points.indices
        where index == 0 || !calendar.isDate(points[index].date, inSameDayAs: points[index - 1].date) {
            if let last = marks.last, index - last < gap { continue }
            marks.append(index)
        }
        return marks
    }
}

extension Model {
    func updateSwitches(log: String) {
        let merged = SwitchHistory.merge(switches, log: log, cleared: SwitchHistory.cleared)
        guard merged != switches else { return }
        switches = merged
        SwitchHistory.save(merged)
    }

    func clearSwitches() {
        SwitchHistory.cleared = Date()
        switches = []
        SwitchHistory.save([])
    }
}

/// Un point par changement, dans l'ordre : avec une échelle de temps, une journée de rotation serait un trait vertical
struct SwitchCard: View {
    @EnvironmentObject var model: Model
    @StateObject private var hovered = Box<Int?>(nil)
    @StateObject private var showAll = Box(false)
    private static let shownServers = 5

    var body: some View {
        // Au-delà de 100, les points se toucheraient
        let points = Array(model.switches.suffix(100))
        VStack(alignment: .leading, spacing: 12) {
            Label("Temps de changement", systemImage: "stopwatch").font(.headline)
            if points.count < 2 {
                Text("La courbe apparaît après deux changements de serveur.")
                    .font(.callout).foregroundStyle(Theme.dim)
            } else {
                Text(summary).font(.callout).fixedSize(horizontal: false, vertical: true)
                Text("Secondes pour chaque changement, du plus ancien au plus récent. En pointillés, la moyenne.").font(.system(size: 12)).foregroundStyle(Theme.dim)
                chart(points)
                Divider()
                servers
            }
        }
        .statCard()
    }

    private func text(_ seconds: Double) -> String {
        String(localized: "\(seconds.formatted(.number.precision(.fractionLength(1)).locale(french))) s")
    }

    private var summary: String {
        let all = model.switches
        guard let (recent, before) = SwitchHistory.comparison(all) else {
            let average = text(SwitchHistory.average(all) ?? 0)
            return String(localized: "\(average) en moyenne sur \(all.count) changements. La comparaison dans le temps commence à \(SwitchHistory.recent * 2).")
        }
        let new = text(recent), old = text(before), count = SwitchHistory.recent
        // Moins d'une demi-seconde d'écart : simple hasard
        if recent < before - 0.5 { return String(localized: "Plus rapide : \(new) en moyenne sur les \(count) derniers changements, contre \(old) avant.") }
        if recent > before + 0.5 { return String(localized: "Plus lent : \(new) en moyenne sur les \(count) derniers changements, contre \(old) avant.") }
        return String(localized: "Stable : \(new) en moyenne sur les \(count) derniers changements, contre \(old) avant.")
    }

    private func chart(_ points: [SwitchPoint]) -> some View {
        let average = SwitchHistory.average(points) ?? 0
        let marks = SwitchHistory.dayMarks(points)
        let top = max(5, points.map(\.seconds).max() ?? 0)
        let near = hovered.value.map { min(max($0, 0), points.count - 1) }
        return Chart {
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                LineMark(x: .value("Changement", index), y: .value("Secondes", point.seconds))
                    .lineStyle(StrokeStyle(lineWidth: 2))
                PointMark(x: .value("Changement", index), y: .value("Secondes", point.seconds))
                    .symbolSize(near == index ? 70 : points.count > 50 ? 12 : 28)
                    .accessibilityLabel(point.server)
                    .accessibilityValue(text(point.seconds))
            }
            .foregroundStyle(Theme.accent)
            RuleMark(y: .value("Moyenne", average))
                .foregroundStyle(Theme.dim)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            if let near {
                let point = points[near]
                RuleMark(x: .value("Changement", near))
                    .foregroundStyle(.primary.opacity(0.15))
                    .zIndex(-1)
                    .annotation(position: .top, alignment: .center, spacing: 2,
                                overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(text(point.seconds)).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                            Text(point.server).font(.system(size: 12))
                            Text(point.date.formatted(Date.FormatStyle(locale: french).day().month(.abbreviated).hour().minute()))
                                .font(.system(size: 11)).foregroundStyle(Theme.dim)
                        }
                        .padding(6)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.12)))
                    }
            }
        }
        .chartYScale(domain: 0 ... top * 1.15)
        .chartXScale(domain: 0 ... points.count - 1, range: .plotDimension(padding: 8))
        .chartXAxis {
            AxisMarks(values: marks) { value in
                AxisTick()
                // Près du bord droit, la date s'écrit à gauche du repère, sinon elle disparaît
                AxisValueLabel(anchor: (value.as(Int.self) ?? 0) * 10 > points.count * 9 ? .topTrailing : .topLeading) {
                    if let index = value.as(Int.self), points.indices.contains(index) {
                        Text(points[index].date.formatted(Date.FormatStyle(locale: french).day().month(.abbreviated)))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .chartXSelection(value: $hovered.value)
        .frame(height: 140)
        .accessibilityLabel("Temps de changement : \(points.count) changements, moyenne \(text(average)).")
    }

    private var servers: some View {
        let list = SwitchHistory.byServer(model.switches)
        let shown = showAll.value ? list : Array(list.prefix(Self.shownServers))
        let slowest = max(list.first?.seconds ?? 1, 0.1)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Moyenne par serveur, les plus lents d'abord").font(.system(size: 12)).foregroundStyle(Theme.dim)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                ForEach(shown) { server in
                    GridRow {
                        Text(server.name).lineLimit(1).truncationMode(.middle)
                        GeometryReader { space in
                            Capsule().fill(Theme.accent)
                                .frame(width: max(4, space.size.width * server.seconds / slowest))
                        }
                        .frame(height: 6).accessibilityHidden(true)
                        Text(text(server.seconds)).monospacedDigit().gridColumnAlignment(.trailing)
                        Text(server.count > 1 ? "\(server.count) changements" : "1 changement")
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                    }
                    .font(.callout)
                }
            }
            if list.count > Self.shownServers {
                Button(showAll.value ? "Afficher moins" : "Afficher les \(list.count) serveurs") { showAll.value.toggle() }
                    .buttonStyle(SoftStyle(height: 28))
            }
        }
    }
}
