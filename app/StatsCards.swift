import SwiftUI
import Charts

// MARK: - Titres de partie

/// Titre d'une partie de la page Statistiques
struct StatsSection: View {
    let title: LocalizedStringKey
    let symbol: String

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 18, weight: .semibold))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 12).padding(.leading, 6)
    }
}

// MARK: - Pays

/// Temps et données par pays de sortie sur la période affichée
struct CountryCard: View {
    let servers: [String: Usage]
    let names: [String: String]

    private struct Row: Identifiable {
        let id: String
        var usage = Usage()
    }

    private var rows: [Row] {
        var totals: [String: Row] = [:]
        for (id, usage) in servers where id != offlineID {
            guard let name = names[id], let code = countryCode(in: name)?.uppercased() else { continue }
            totals[code, default: Row(id: code)].usage.add(usage.seconds, usage.received, usage.sent)
        }
        return totals.values.filter { !$0.usage.isEmpty }
            .sorted { $0.usage.seconds != $1.usage.seconds ? $0.usage.seconds > $1.usage.seconds : $0.id < $1.id }
    }

    var body: some View {
        let rows = rows
        // Au-delà de 8 pays, le reste est réuni sur une ligne
        let shown = Array(rows.prefix(8))
        let rest = rows.dropFirst(8).reduce(into: Usage()) { $0.add($1.usage.seconds, $1.usage.received, $1.usage.sent) }
        let largest = max(1, rows.first?.usage.seconds ?? 1)
        let sum = max(1, rows.map(\.usage.seconds).reduce(0, +))
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Par pays", systemImage: "globe.europe.africa").font(.headline)
                Spacer()
                if !rows.isEmpty {
                    Text(rows.count > 1 ? "\(rows.count) pays" : "1 pays")
                        .font(.callout).foregroundStyle(Theme.dim)
                }
            }
            if rows.isEmpty {
                Text("Aucune connexion VPN sur cette période").font(.callout).foregroundStyle(Theme.dim)
            } else {
                ForEach(shown) { row in
                    line(Text(countryName(row.id)), code: row.id, row.usage, largest: largest, sum: sum)
                }
                if !rest.isEmpty {
                    line(Text("Autres pays"), code: nil, rest, largest: largest, sum: sum)
                }
            }
        }
        .statCard()
    }

    private func line(_ name: Text, code: String?, _ usage: Usage, largest: Double, sum: Double) -> some View {
        HStack(spacing: 12) {
            CountryIcon(code: code, size: 22)
            name.lineLimit(1).frame(minWidth: 90, idealWidth: 140, maxWidth: 140, alignment: .leading)
            GeometryReader { geometry in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(timeColor)
                    .frame(width: max(3, geometry.size.width * usage.seconds / largest))
                    .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(height: 10)
            Text(duration(usage.seconds)).monospacedDigit().frame(width: 92, alignment: .trailing)
            Text((usage.seconds / sum).formatted(.percent.precision(.fractionLength(0)).locale(french)))
                .monospacedDigit().foregroundStyle(Theme.dim).frame(width: 44, alignment: .trailing)
            Text(dataSize(usage.bytes)).monospacedDigit().foregroundStyle(Theme.dim).frame(width: 82, alignment: .trailing)
        }
        .font(.callout)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Fiabilité

/// Coupures jour par jour et temps de changement de serveur
struct ReliabilityCard: View {
    @EnvironmentObject var model: Model
    @StateObject private var hovered = Box<Date?>(nil)

    private struct Day: Identifiable {
        let id: Date
        var drops = 0
    }

    var body: some View {
        let now = Date()
        let today = statsCalendar.startOfDay(for: now)
        let first = statsCalendar.date(byAdding: .day, value: -29, to: today) ?? today
        var days = (0..<30).map { Day(id: statsCalendar.date(byAdding: .day, value: $0, to: first) ?? first) }
        for drop in model.records.values.flatMap(\.drops) where drop >= first {
            let index = statsCalendar.dateComponents([.day], from: first, to: statsCalendar.startOfDay(for: drop)).day ?? -1
            if days.indices.contains(index) { days[index].drops += 1 }
        }
        let week = model.records.values.map { $0.recentDrops(now) }.reduce(0, +)
        let month = days.map(\.drops).reduce(0, +)
        let times = model.records.values.flatMap(\.switchTimes)
        let average = times.isEmpty ? nil : times.reduce(0, +) / Double(times.count)
        let worst = model.records
            .compactMap { id, record in model.library.servers.first { $0.id == id }.map { ($0.name, record.recentDrops(now)) } }
            .filter { $0.1 > 0 }
            .max { $0.1 < $1.1 }
        let top = Double(max(3, days.map(\.drops).max() ?? 0))
        return VStack(alignment: .leading, spacing: 12) {
            Label("Fiabilité", systemImage: "waveform.path.ecg").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                figure("Coupures", week > 1 ? String(localized: "\(week) en 7 jours")
                       : week == 1 ? String(localized: "1 en 7 jours") : String(localized: "Aucune en 7 jours"))
                figure("Changement de serveur", average.map {
                    String(localized: "\($0.formatted(.number.precision(.fractionLength(1)).locale(french))) s en moyenne")
                } ?? "—")
                figure("Serveur le moins stable", worst.map {
                    $0.1 == 1 ? String(localized: "\($0.0) (1 coupure)") : String(localized: "\($0.0) (\($0.1) coupures)")
                } ?? String(localized: "Aucun"))
            }
            Text("Coupures par jour, 30 derniers jours").font(.system(size: 12)).foregroundStyle(Theme.dim)
            Chart {
                ForEach(days) { day in
                    if day.drops > 0 {
                        BarMark(x: .value("Jour", day.id, unit: .day), y: .value("Coupures", day.drops), width: .ratio(0.7))
                            .foregroundStyle(Theme.exposed)
                            .cornerRadius(3)
                            .opacity(hovered.value == nil || statsCalendar.isDate(day.id, inSameDayAs: hovered.value!) ? 1 : 0.4)
                            .accessibilityLabel(day.id.formatted(Date.FormatStyle(locale: french).weekday(.wide).day().month(.wide)))
                            .accessibilityValue("\(day.drops)")
                    }
                }
                if let date = hovered.value, let day = days.first(where: { statsCalendar.isDate($0.id, inSameDayAs: date) }) {
                    RuleMark(x: .value("Jour", day.id, unit: .day))
                        .foregroundStyle(.primary.opacity(0.15))
                        .zIndex(-1)
                        .annotation(position: .top, alignment: .center, spacing: 2,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(day.id.formatted(Date.FormatStyle(locale: french).weekday(.abbreviated).day().month(.abbreviated)))
                                    .font(.system(size: 12, weight: .semibold))
                                Text(day.drops > 1 ? "\(day.drops) coupures" : day.drops == 1 ? "1 coupure" : "Aucune coupure")
                                    .font(.system(size: 12))
                            }
                            .padding(6)
                            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.primary.opacity(0.12)))
                        }
                }
            }
            .chartYScale(domain: 0 ... top * 1.15)
            .chartXScale(domain: first ... (statsCalendar.date(byAdding: .day, value: 1, to: today) ?? today))
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: 5)) { _ in
                    AxisValueLabel(format: Date.FormatStyle(locale: french).day(.twoDigits).month(.twoDigits))
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine()
                    AxisValueLabel()
                }
            }
            .chartXSelection(value: $hovered.value)
            .frame(height: 110)
            .overlay {
                if month == 0 {
                    Text("Aucune coupure ces 30 derniers jours").font(.callout).foregroundStyle(Theme.dim)
                }
            }
        }
        .statCard()
    }

    private func figure(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
            Text(value).font(.callout.weight(.semibold)).lineLimit(1).truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Calendrier

/// Temps passé selon le jour de la semaine et l'heure
struct UsageCalendar: View {
    let entries: [HistoryEntry]
    let caption: String

    var body: some View {
        // Lundi d'abord : 0 = lundi … 6 = dimanche
        var cells = Array(repeating: Array(repeating: 0.0, count: 24), count: 7)
        for entry in entries where !entry.isDaily {
            let parts = statsCalendar.dateComponents([.weekday, .hour], from: entry.hour)
            guard let weekday = parts.weekday, let hour = parts.hour else { continue }
            cells[(weekday + 5) % 7][hour] += entry.seconds
        }
        let largest = max(1, cells.joined().max() ?? 1)
        let names = statsCalendar.weekdaySymbols
        let short = statsCalendar.shortWeekdaySymbols
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Label("Quand le VPN est utilisé", systemImage: "calendar").font(.headline)
                Spacer()
                Text(caption).font(.system(size: 12)).foregroundStyle(Theme.dim)
            }
            Grid(horizontalSpacing: 2, verticalSpacing: 2) {
                ForEach(0..<7, id: \.self) { day in
                    GridRow {
                        Text(short[(day + 1) % 7].capitalized)
                            .font(.system(size: 12)).foregroundStyle(Theme.dim)
                            .frame(width: 36, alignment: .leading)
                        ForEach(0..<24, id: \.self) { hour in
                            let seconds = cells[day][hour]
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(seconds > 0 ? timeColor.opacity(0.15 + 0.85 * seconds / largest) : .primary.opacity(0.05))
                                .frame(maxWidth: .infinity)
                                .frame(height: 16)
                                .help(String(localized: "\(names[(day + 1) % 7].capitalized) \(hour) h : \(duration(seconds)) au total"))
                        }
                    }
                }
                GridRow {
                    Color.clear.frame(width: 36, height: 1)
                    ForEach(0..<24, id: \.self) { hour in
                        Text(hour % 3 == 0 ? "\(hour) h" : "")
                            .font(.system(size: 11)).foregroundStyle(Theme.dim)
                            .fixedSize()
                            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Temps passé selon le jour et l'heure")
            HStack(spacing: 6) {
                Text("Moins").font(.system(size: 11)).foregroundStyle(Theme.dim)
                ForEach([0.15, 0.4, 0.65, 1.0], id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2).fill(timeColor.opacity(level)).frame(width: 12, height: 12)
                }
                Text("Plus").font(.system(size: 11)).foregroundStyle(Theme.dim)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .statCard()
    }
}
