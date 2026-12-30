import SwiftUI
import Charts

// MARK: - Formats et couleurs

func dataSize(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(french))
}

func duration(_ seconds: Double) -> String {
    let minutes = Int(seconds) / 60
    if minutes >= 1440 { return String(localized: "\(minutes / 1440) j \(minutes / 60 % 24) h") }
    if minutes >= 60 { return "\(minutes / 60) h \(String(format: "%02d", minutes % 60)) min" }
    if minutes >= 1 { return "\(minutes) min" }
    return seconds > 0 ? "< 1 min" : "0 min"
}

/// Temps total, sur le VPN et sans VPN, arrondis ensemble : les deux parts affichées font toujours le total.
/// Le temps protégé n'est jamais arrondi vers le haut, et une courte période sans VPN reste écrite en minutes.
struct TimeSplit {
    let total: String, connected: String, stopped: String

    init(total seconds: Double, stopped outside: Double) {
        // Moins d'une seconde : un reste de calcul, pas une vraie période
        let off = outside < 1 ? 0 : seconds - outside < 1 ? seconds : outside
        let on = seconds - off
        let smaller = min(on, off)
        // En heures, plus simples à comparer que des jours ; en minutes dès qu'une des parts est courte
        let inHours = seconds >= 2 * 3600 && (smaller == 0 || smaller >= 2 * 3600)
        let unit: Double = inHours ? 3600 : 60
        let all = Int(seconds / unit), protected = Int(on / unit)
        func text(_ count: Int, _ real: Double) -> String {
            if count == 0 { return duration(min(real, 59)) }
            let minutes = inHours ? count * 60 : count
            if minutes < 60 { return "\(minutes) min" }
            let hours = "\((minutes / 60).formatted(.number.locale(french)))\u{00A0}h"
            return minutes % 60 == 0 ? hours : "\(hours) \(String(format: "%02d", minutes % 60)) min"
        }
        total = text(all, seconds)
        connected = text(protected, on)
        stopped = text(all - protected, off)
    }
}

let receivedColor = Theme.accent
let sentColor = Theme.dim
/// Le vert du VPN connecté : tout le temps passé sur le VPN
let timeColor = Theme.connectedLine
let offlineColor = Theme.exposed

extension View {
    func statCard() -> some View {
        padding(20).frame(maxWidth: .infinity, alignment: .leading).surfaceCard()
    }
}

// MARK: - Périodes

enum Period: String, CaseIterable, Identifiable {
    case hour = "Heure", day = "Jour", week = "Semaine", month = "Mois", year = "Année"
    var id: Self { self }
    /// Nom affiché, traduit
    var label: String { String(localized: String.LocalizationValue(rawValue)) }

    var component: Calendar.Component {
        switch self {
        case .hour: .hour
        case .day: .day
        case .week: .weekOfYear
        case .month: .month
        case .year: .year
        }
    }

    /// Nombre de barres affichées à la fois
    var count: Int {
        switch self {
        case .hour: 24
        case .day: 30
        case .week, .month: 12
        case .year: 5
        }
    }

    /// Une étiquette d'axe toutes les n barres
    var labelStep: Int {
        switch self {
        case .hour: 3
        case .day: 5
        case .week: 2
        case .month, .year: 1
        }
    }

    var span: String {
        switch self {
        case .hour: String(localized: "24 heures")
        case .day: String(localized: "30 jours")
        case .week: String(localized: "12 semaines")
        case .month: String(localized: "12 mois")
        case .year: String(localized: "5 ans")
        }
    }

    var unit: String {
        switch self {
        case .hour: String(localized: "heure")
        case .day: String(localized: "jour")
        case .week: String(localized: "semaine")
        case .month: String(localized: "mois", comment: "unité de période")
        case .year: String(localized: "année")
        }
    }

    func axisLabel(_ date: Date) -> String {
        let style = Date.FormatStyle(locale: french)
        switch self {
        case .hour: return date.formatted(style.hour())
        case .day, .week: return date.formatted(style.day(.twoDigits).month(.twoDigits))
        case .month: return date.formatted(style.month(.abbreviated))
        case .year: return date.formatted(style.year())
        }
    }

    func title(_ date: Date) -> String {
        let style = Date.FormatStyle(locale: french)
        switch self {
        case .hour: return date.formatted(style.weekday(.abbreviated).day().month(.abbreviated).hour())
        case .day: return date.formatted(style.weekday(.wide).day().month(.wide))
        case .week: return String(localized: "Semaine du \(date.formatted(style.day().month(.wide)))")
        case .month: return date.formatted(style.month(.wide).year())
        case .year: return date.formatted(style.year())
        }
    }
}

/// Semaines du lundi au dimanche
let statsCalendar: Calendar = {
    var value = Calendar(identifier: .iso8601)
    value.locale = french
    value.timeZone = .autoupdatingCurrent
    return value
}()

struct Usage {
    var seconds: Double = 0
    var received: Int64 = 0
    var sent: Int64 = 0
    var bytes: Int64 { received + sent }
    var isEmpty: Bool { seconds == 0 && bytes == 0 }

    mutating func add(_ seconds: Double, _ received: Int64, _ sent: Int64) {
        self.seconds += seconds
        self.received += received
        self.sent += sent
    }
}

struct Bucket: Identifiable {
    let id: String
    let start: Date
    var usage = Usage()
}

/// Les barres d'une fenêtre de temps et le détail par serveur sur cette fenêtre
struct Report {
    var buckets: [Bucket]
    var servers: [String: Usage] = [:]
    var total = Usage()
    let end: Date

    /// `hourlyStart` : avant cette date, il n'y a que des totaux par jour
    init(_ history: [HistoryEntry], period: Period, offset: Int, hourlyStart: Date? = nil, now: Date = Date()) {
        let component = period.component
        let current = statsCalendar.dateInterval(of: component, for: now)?.start ?? now
        func step(_ date: Date, _ value: Int) -> Date {
            statsCalendar.date(byAdding: component, value: value, to: date) ?? date
        }
        let last = step(current, -offset * period.count)
        let starts = (0..<period.count).map { step(last, $0 - period.count + 1) }
        buckets = starts.enumerated().map { Bucket(id: String($0.offset), start: $0.element) }
        end = step(last, 1)

        for entry in history where entry.hour >= starts[0] && entry.hour < end {
            if period == .hour, entry.isDaily || hourlyStart.map({ entry.hour < $0 }) == true { continue }
            // Recherche de la dernière barre qui commence avant cette heure
            var low = 0, high = starts.count - 1
            while low < high {
                let middle = (low + high + 1) / 2
                if starts[middle] <= entry.hour { low = middle } else { high = middle - 1 }
            }
            buckets[low].usage.add(entry.seconds, entry.received, entry.sent)
            servers[entry.server, default: Usage()].add(entry.seconds, entry.received, entry.sent)
            total.add(entry.seconds, entry.received, entry.sent)
        }
    }
}

extension Report {
    /// Vrai si les relevés couvrent toute la période d'avant, qui commence à `start`. Chaque source (VPN,
    /// hors VPN) compte : si l'une a commencé plus tard, la comparaison annoncerait une fausse hausse.
    static func comparable(_ sources: [[HistoryEntry]], from start: Date, hourlyStart: Date? = nil) -> Bool {
        guard let covered = sources.compactMap({ $0.lazy.map(\.hour).min() }).max() else { return false }
        return max(covered, hourlyStart ?? .distantPast) <= start
    }
}

/// Unité d'un axe, choisie selon la plus grande valeur affichée
private struct Scale {
    let divisor: Double
    let unit: String
    let top: Double

    init(data largest: Double) {
        if largest >= 1e9 { divisor = 1e9; unit = String(localized: "Go") }
        else if largest >= 1e6 { divisor = 1e6; unit = String(localized: "Mo") }
        else { divisor = 1e3; unit = "ko" }
        top = largest > 0 ? largest / divisor * 1.12 : 1
    }

    init(time largest: Double) {
        if largest >= 7200 { divisor = 3600; unit = "h" }
        else { divisor = 60; unit = "min" }
        top = largest > 0 ? largest / divisor * 1.12 : 1
    }
}

/// Mesure qui sert à classer les serveurs
enum Measure: String, CaseIterable, Identifiable {
    case total = "Total", received = "Réception", sent = "Envoi", time = "Temps"
    var id: Self { self }
    /// Nom affiché, traduit
    var label: String { String(localized: String.LocalizationValue(rawValue)) }

    func value(_ usage: Usage) -> Double {
        switch self {
        case .total: Double(usage.bytes)
        case .received: Double(usage.received)
        case .sent: Double(usage.sent)
        case .time: usage.seconds
        }
    }
}

/// Ce que la page compte
enum Coverage: String, CaseIterable, Identifiable {
    case all = "Tout", vpn = "VPN", offline = "Hors VPN"
    var id: Self { self }
    /// Nom affiché, traduit
    var label: String { String(localized: String.LocalizationValue(rawValue)) }

    var timeTitle: String {
        switch self {
        case .all: String(localized: "Temps mesuré")
        case .vpn: String(localized: "Temps connecté")
        case .offline: String(localized: "Temps hors VPN")
        }
    }
}

// MARK: - Page

struct StatsPage: View {
    @EnvironmentObject var model: Model
    @StateObject private var period = Box(Period.day)
    @StateObject private var offset = Box(0)
    @StateObject private var selection = Box<String?>(nil)
    @StateObject private var allTime = Box(false)
    @StateObject private var measure = Box(Measure.total)
    @StateObject private var detailed = Box(false)
    @StateObject private var coverage = Box(Coverage.all)

    /// Les heures correspondant au choix Tout, VPN ou Hors VPN
    private var entries: [HistoryEntry] { sources.flatMap { $0 } }

    private var sources: [[HistoryEntry]] {
        switch coverage.value {
        case .all: [model.history, model.offline]
        case .vpn: [model.history]
        case .offline: [model.offline]
        }
    }

    var body: some View {
        // Les dernières secondes hors VPN sont ajoutées à l'ouverture de la page
        Group { content }.onAppear { model.flushOffline() }
    }

    @ViewBuilder private var content: some View {
        if model.stats.isEmpty && model.history.isEmpty && model.offline.isEmpty {
            ContentUnavailableView("Pas encore de statistiques", systemImage: "chart.bar",
                description: Text(model.statsEnabled
                    ? "Le premier relevé arrive en moins d'une minute après la connexion."
                    : "Démarrez le VPN ou réappliquez les réglages pour commencer à les enregistrer."))
        } else {
            // Liste réunie une seule fois par affichage
            let entries = entries
            let hourly = History.hourlyStart(entries)
            let report = Report(entries, period: period.value, offset: offset.value, hourlyStart: hourly)
            // La période juste avant, pour comparer (nil si elle n'a pas été relevée en entier)
            let before = Report(entries, period: period.value, offset: offset.value + 1, hourlyStart: hourly)
            let previous = Report.comparable(sources, from: before.buckets[0].start,
                                             hourlyStart: period.value == .hour ? hourly : nil) ? before : nil
            let earliest = entries.lazy.map(\.hour).min()
            let names = serverNames
            ScrollView {
                VStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 24) {
                        filters(report, earliest: period.value == .hour ? hourly ?? earliest : earliest)
                        summary(report, previous)
                        if model.history.isEmpty && !model.stats.isEmpty && coverage.value != .offline { notice }
                        timeChart(report)
                        trafficChart(report)
                        totals(report, names: names)
                    }
                    .padding(.horizontal, 28).padding(.vertical, 24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .surfaceCard()

                    StatsSection(title: "Consommation", symbol: "chart.bar.xaxis")
                    tiles(report, previous)
                    UsageCalendar(entries: calendarEntries(entries, report), caption: calendarCaption)

                    if coverage.value != .offline {
                        StatsSection(title: "Serveurs et pays", symbol: "server.rack")
                        CountryCard(servers: report.servers, names: names)
                        serverCard(report)
                        if !model.library.servers.isEmpty {
                            ReliabilityCard()
                            SwitchCard()
                            ServerReportCard()
                        }
                    }

                    StatsSection(title: "Historique", symbol: "clock.arrow.circlepath")
                    detailCard(report)
                    if coverage.value != .offline && !model.ipLog.isEmpty { IPLogCard() }
                    HStack(alignment: .top, spacing: 16) {
                        Text(footer(since: earliest, hourly: hourly))
                            .font(.callout).foregroundStyle(Theme.dim)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Exporter en CSV…", systemImage: "square.and.arrow.up", action: export)
                            .buttonStyle(SoftStyle(height: 32)).fixedSize()
                            .disabled(entries.isEmpty)
                            .help("Enregistrer tout l'historique affiché par « \(coverage.value.label) » dans un tableau")
                    }
                }
                .padding(.bottom, 16)
            }
            .scrollIndicators(.never)
        }
    }

    // MARK: Filtres

    private func filters(_ report: Report, earliest: Date?) -> some View {
        let canGoBack = earliest.map { $0 < report.buckets[0].start } ?? false
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { choices; Spacer(minLength: 8); moments(report, canGoBack: canGoBack) }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) { choices }
                HStack(spacing: 12) { moments(report, canGoBack: canGoBack) }
            }
        }
    }

    @ViewBuilder private var choices: some View {
        Picker("Données comptées", selection: Binding(get: { coverage.value }, set: {
            coverage.value = $0
            selection.value = nil
        })) {
            ForEach(Coverage.allCases) { Text($0.label).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .help("Compter tout le trafic, seulement le VPN ou seulement hors VPN")
        Picker("Période", selection: Binding(get: { period.value }, set: {
            period.value = $0
            offset.value = 0
            selection.value = nil
        })) {
            ForEach(Period.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder private func moments(_ report: Report, canGoBack: Bool) -> some View {
        Text(range(report)).font(.system(size: 13, weight: .medium)).monospacedDigit().fixedSize()
        HStack(spacing: 4) {
            Button { offset.value += 1; selection.value = nil } label: { Image(systemName: "chevron.left") }
                .disabled(!canGoBack)
                .help("\(period.value.span) plus tôt")
                .accessibilityLabel("Période précédente")
            Button { offset.value -= 1; selection.value = nil } label: { Image(systemName: "chevron.right") }
                .disabled(offset.value == 0)
                .help("\(period.value.span) plus tard")
                .accessibilityLabel("Période suivante")
        }
        .buttonStyle(SoftStyle(height: 28))
        .fixedSize()
        if offset.value > 0 {
            Button("Actuel") { offset.value = 0; selection.value = nil }.buttonStyle(SoftStyle(height: 28)).fixedSize()
        }
    }

    private func range(_ report: Report) -> String {
        guard let first = report.buckets.first?.start else { return "" }
        let last = report.end.addingTimeInterval(-1)
        let style = Date.FormatStyle(locale: french)
        let format: Date.FormatStyle
        switch period.value {
        case .hour: format = style.day().month(.abbreviated).hour()
        case .day, .week:
            // L'année seulement quand elle aide : la place est comptée
            let years = [first, last, .now].map { statsCalendar.component(.year, from: $0) }
            format = Set(years).count == 1 ? style.day().month(.abbreviated) : style.day().month(.abbreviated).year()
        case .month: format = style.month(.abbreviated).year()
        case .year: format = style.year()
        }
        let from = period.value == .hour ? report.buckets[0].start : first
        let to = period.value == .hour ? report.buckets[report.buckets.count - 1].start : last
        return "\(from.formatted(format)) – \(to.formatted(format))"
    }

    private var notice: some View {
        Label("Le détail par période commence au prochain relevé, une fois le VPN démarré avec cette version. Les cumuls plus anciens restent visibles dans « Depuis le début ».",
              systemImage: "info.circle")
            .font(.callout)
            .statCard()
    }

    // MARK: Résumé

    /// L'essentiel de la période affichée, en grand, puis la comparaison quand elle est juste
    private func summary(_ report: Report, _ previous: Report?) -> some View {
        let span = period.value.span
        let time = split(report)
        let title: String
        var details: String?
        if report.total.isEmpty {
            title = String(localized: "Aucune activité sur ces \(span)")
        } else {
            title = switch coverage.value {
            case .all: String(localized: "Sur ces \(span), vous avez été protégé \(time.connected) sur \(time.total)")
            case .vpn: String(localized: "Sur ces \(span), vous avez été protégé \(time.connected)")
            case .offline: String(localized: "Sur ces \(span), vous avez passé \(time.total) sans VPN")
            }
            if let change = change(report, previous, { Double($0.bytes) }) {
                let percent = abs(change).formatted(.percent.precision(.fractionLength(0)).locale(french))
                details = abs(change) < 0.05
                    ? String(localized: "À peu près autant de données que les \(span) d'avant.")
                    : change > 0 ? String(localized: "\(percent) de données en plus que les \(span) d'avant.")
                    : String(localized: "\(percent) de données en moins que les \(span) d'avant.")
            } else {
                details = String(localized: "Pas de comparaison avec les \(span) d'avant : trop peu de relevés.")
            }
        }
        return VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 28, weight: .bold)).tracking(-0.5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 820, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
            if let details { Text(details).font(.system(size: 15)).foregroundStyle(Theme.dim) }
        }
        .textSelection(.enabled)
    }

    /// Les mêmes nombres dans la grande phrase et dans la légende du graphique
    private func split(_ report: Report) -> TimeSplit {
        TimeSplit(total: report.total.seconds, stopped: report.servers[offlineID]?.seconds ?? 0)
    }

    /// Trois repères sous les graphiques
    private func totals(_ report: Report, names: [String: String]) -> some View {
        let times = model.records.values.flatMap(\.switchTimes)
        return VStack(alignment: .leading, spacing: 18) {
            Rectangle().fill(Theme.line).frame(height: 1)
            HStack(alignment: .top, spacing: 32) {
                figure(dataSize(report.total.bytes), "échangés en tout")
                if coverage.value != .offline {
                    if let code = topCountry(report, names: names) { figure(countryName(code), "pays le plus utilisé") }
                    if !times.isEmpty {
                        let average = (times.reduce(0, +) / Double(times.count))
                            .formatted(.number.precision(.fractionLength(1)).locale(french))
                        figure("\(average) s", "pour changer de serveur")
                    }
                }
            }
        }
    }

    private func figure(_ value: String, _ name: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: value).font(.system(size: 22, weight: .semibold))
            Text(name).font(.system(size: 13)).foregroundStyle(Theme.dim)
        }
        .accessibilityElement(children: .combine)
    }

    /// Pays où le VPN a passé le plus de temps sur la période
    private func topCountry(_ report: Report, names: [String: String]) -> String? {
        var totals: [String: Double] = [:]
        for (id, usage) in report.servers where id != offlineID {
            guard let name = names[id], let code = countryCode(in: name)?.uppercased() else { continue }
            totals[code, default: 0] += usage.seconds
        }
        // À égalité, toujours le même pays
        return totals.filter { $0.value > 0 }.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key
    }

    /// Écart avec la période d'avant (0,12 = 12 % de plus), s'il y a de quoi comparer
    private func change(_ report: Report, _ previous: Report?, _ value: (Usage) -> Double) -> Double? {
        guard let previous, value(previous.total) > 0 else { return nil }
        return value(report.total) / value(previous.total) - 1
    }

    // MARK: Calendrier

    /// La période affichée, ou les 4 dernières semaines si elle est plus courte
    private func calendarEntries(_ entries: [HistoryEntry], _ report: Report) -> [HistoryEntry] {
        let start = period.value == .hour ? report.end.addingTimeInterval(-28 * 86400) : report.buckets[0].start
        return entries.filter { $0.hour >= start && $0.hour < report.end }
    }

    private var calendarCaption: String {
        period.value == .hour ? String(localized: "4 semaines jusqu'à la période affichée")
            : String(localized: "Temps cumulé sur la période affichée")
    }

    // MARK: Chiffres clés

    private func tiles(_ report: Report, _ previous: Report?) -> some View {
        let used = report.buckets.filter { !$0.usage.isEmpty }
        let count = Int64(max(1, used.count))
        let servers = report.servers.keys.filter { $0 != offlineID }.count
        let connected = report.total.seconds - (report.servers[offlineID]?.seconds ?? 0)
        let serverText = servers > 1 ? String(localized: "\(servers) serveurs") : String(localized: "\(servers) serveur")
        let timeDetail = switch coverage.value {
        case .all: String(localized: "dont \(duration(connected)) sur VPN")
        case .vpn: serverText
        case .offline: String(localized: "Application ouverte")
        }
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
            tile("Réception", "arrow.down", dataSize(report.total.received),
                 String(localized: "Moyenne \(dataSize(report.total.received / count)) par \(period.value.unit)"), receivedColor,
                 change: change(report, previous) { Double($0.received) })
            tile("Envoi", "arrow.up", dataSize(report.total.sent),
                 String(localized: "Moyenne \(dataSize(report.total.sent / count)) par \(period.value.unit)"), sentColor,
                 change: change(report, previous) { Double($0.sent) })
            tile("Total", "arrow.up.arrow.down", dataSize(report.total.bytes), String(localized: "Réception + envoi"),
                 change: change(report, previous) { Double($0.bytes) })
            peakTile(used, "Record de réception", \.received, receivedColor)
            peakTile(used, "Record d'envoi", \.sent, sentColor)
            tile(LocalizedStringKey(coverage.value.timeTitle), "clock", duration(report.total.seconds), timeDetail, timeColor,
                 change: change(report, previous) { $0.seconds })
        }
    }

    private func peakTile(_ used: [Bucket], _ title: LocalizedStringKey, _ amount: KeyPath<Usage, Int64>,
                          _ color: Color) -> some View {
        let peak = used.max { $0.usage[keyPath: amount] < $1.usage[keyPath: amount] }
        let value = peak?.usage[keyPath: amount] ?? 0
        return tile(title, "arrow.up.to.line", dataSize(value),
                    value > 0 ? peak.map { period.value.title($0.start) } ?? "" : String(localized: "Aucune activité"), color)
    }

    private func tile(_ title: LocalizedStringKey, _ symbol: String, _ value: String, _ detail: String,
                      _ color: Color = .secondary, change: Double? = nil) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Image(systemName: symbol).foregroundStyle(color)
                Text(title).foregroundStyle(Theme.dim)
            }
            .font(.system(size: 12, weight: .semibold))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value).font(.system(size: 24, weight: .semibold, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.7)
                if let change { changeBadge(change) }
            }
            Text(detail).font(.system(size: 12)).foregroundStyle(Theme.dim).lineLimit(1).minimumScaleFactor(0.8)
        }
        .statCard()
        .accessibilityElement(children: .combine)
    }

    /// Flèche et pourcentage par rapport à la période d'avant
    private func changeBadge(_ change: Double) -> some View {
        let flat = abs(change) < 0.05
        let percent = abs(change).formatted(.percent.precision(.fractionLength(0)).locale(french))
        return HStack(spacing: 2) {
            Image(systemName: flat ? "equal" : change > 0 ? "arrow.up.right" : "arrow.down.right")
            Text(flat ? "stable" : percent)
        }
        .font(.system(size: 12, weight: .semibold)).monospacedDigit()
        .foregroundStyle(Theme.dim)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(.primary.opacity(0.06), in: Capsule())
        .fixedSize()
        .help(String(localized: "Par rapport aux \(period.value.span) d'avant"))
    }

    // MARK: Graphiques

    /// Réception et envoi empilés dans la même barre
    private func trafficChart(_ report: Report) -> some View {
        let scale = Scale(data: Double(report.buckets.map(\.usage.bytes).max() ?? 0))
        let received = String(localized: "Réception")
        let sent = String(localized: "Envoi")
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("Données par \(period.value.unit)").font(.system(size: 15, weight: .semibold))
                Spacer()
                legend(received, receivedColor, dataSize(report.total.received))
                legend(sent, sentColor, dataSize(report.total.sent))
            }
            Chart {
                ForEach(report.buckets) { bucket in
                    ForEach([(received, bucket.usage.received), (sent, bucket.usage.sent)], id: \.0) { name, bytes in
                        if bytes > 0 {
                            BarMark(x: .value("Période", bucket.id),
                                    y: .value(scale.unit, Double(bytes) / scale.divisor),
                                    width: .ratio(0.7))
                                .foregroundStyle(by: .value("Sens", name))
                                .opacity(dimming(bucket))
                                .accessibilityLabel(period.value.title(bucket.start))
                                .accessibilityValue(Text(verbatim: "\(name) \(dataSize(bytes))"))
                        }
                    }
                }
                if let bucket = selected(report) {
                    marker(bucket) {
                        tooltipLine(dataSize(bucket.usage.received), "Réception", receivedColor)
                        tooltipLine(dataSize(bucket.usage.sent), "Envoi", sentColor)
                        tooltipLine(dataSize(bucket.usage.bytes), "Total", .secondary)
                    }
                }
            }
            .chartForegroundStyleScale([received: receivedColor, sent: sentColor])
            .chartLegend(.hidden)
            .modifier(Axes(report: report, period: period.value, scale: scale, selection: $selection.value))
            .frame(height: 204)
            .overlay { if report.total.bytes == 0 { empty } }
        }
    }

    private func legend(_ name: String, _ color: Color, _ value: String) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 10, height: 10)
            Text(verbatim: name).foregroundStyle(Theme.dim)
            Text(value).fontWeight(.semibold).monospacedDigit()
        }
        .font(.callout)
        .padding(.leading, 8)
    }

    /// Temps sur le VPN et sans VPN, empilés dans la même barre
    private func timeChart(_ report: Report) -> some View {
        let scale = Scale(time: report.buckets.map(\.usage.seconds).max() ?? 0)
        // Le temps hors VPN, barre par barre ; le reste a été passé sur le VPN
        let outside = coverage.value == .vpn ? [:]
            : Dictionary(Report(model.offline, period: period.value, offset: offset.value,
                                hourlyStart: History.hourlyStart(entries)).buckets.map { ($0.id, $0.usage.seconds) },
                         uniquingKeysWith: { first, _ in first })
        let on = String(localized: "VPN connecté")
        let off = String(localized: "VPN arrêté")
        let time = split(report)
        return VStack(alignment: .leading, spacing: 12) {
            let title = Text("\(coverage.value.timeTitle) par \(period.value.unit)").font(.system(size: 15, weight: .semibold))
            let legends = HStack(spacing: 8) {
                if coverage.value != .offline { legend(on, timeColor, time.connected) }
                if coverage.value != .vpn { legend(off, offlineColor, time.stopped) }
            }
            // Légende sous le titre quand les durées en minutes ne tiennent pas à côté
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    title.fixedSize()
                    Spacer()
                    legends.fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    title
                    legends.padding(.leading, -8)
                }
            }
            Chart {
                ForEach(report.buckets) { bucket in
                    let stopped = min(bucket.usage.seconds, outside[bucket.id] ?? 0)
                    ForEach([(on, bucket.usage.seconds - stopped), (off, stopped)], id: \.0) { name, seconds in
                        if seconds > 0 {
                            BarMark(x: .value("Période", bucket.id),
                                    y: .value(scale.unit, seconds / scale.divisor),
                                    width: .ratio(0.7))
                                .foregroundStyle(by: .value("État", name))
                                .opacity(dimming(bucket))
                                .accessibilityLabel(period.value.title(bucket.start))
                                .accessibilityValue(Text(verbatim: "\(name) \(duration(seconds))"))
                        }
                    }
                }
                if let bucket = selected(report) {
                    let stopped = min(bucket.usage.seconds, outside[bucket.id] ?? 0)
                    marker(bucket) {
                        if coverage.value != .offline {
                            tooltipLine(duration(bucket.usage.seconds - stopped), "VPN connecté", timeColor)
                        }
                        if coverage.value != .vpn { tooltipLine(duration(stopped), "VPN arrêté", offlineColor) }
                    }
                }
            }
            .chartForegroundStyleScale([on: timeColor, off: offlineColor])
            .chartLegend(.hidden)
            .modifier(Axes(report: report, period: period.value, scale: scale, selection: $selection.value))
            .frame(height: 154)
            .overlay { if report.total.seconds == 0 { empty } }
        }
    }

    private var empty: some View {
        Text("Aucune activité sur cette période").font(.callout).foregroundStyle(Theme.dim)
    }

    private func selected(_ report: Report) -> Bucket? {
        report.buckets.first { $0.id == selection.value }
    }

    private func dimming(_ bucket: Bucket) -> Double {
        selection.value == nil || selection.value == bucket.id ? 1 : 0.4
    }

    /// Repère vertical et bulle d'information de la barre survolée
    @ChartContentBuilder
    private func marker<Content: View>(_ bucket: Bucket,
                                       @ViewBuilder content: () -> Content) -> some ChartContent {
        let lines = content()
        // Dans la moitié droite, l'infobulle s'ouvre à gauche, et inversement
        let rightHalf = (Int(bucket.id) ?? 0) >= period.value.count / 2
        // Le repère passe derrière les barres, l'infobulle devant :
        // une infobulle hérite du plan de sa marque, il en faut donc deux.
        // La seconde couvre toute la case, pour ouvrir l'infobulle à côté de la barre
        RuleMark(x: .value("Période", bucket.id))
            .foregroundStyle(.primary.opacity(0.15))
            .zIndex(-1)
        RectangleMark(x: .value("Période", bucket.id), width: .ratio(1))
            .foregroundStyle(.clear)
            .zIndex(1)
            .accessibilityHidden(true)
            .annotation(position: rightHalf ? .leading : .trailing, alignment: .top, spacing: 4,
                        overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(period.value.title(bucket.start)).font(.system(size: 12, weight: .semibold))
                    lines
                }
                .padding(8)
                .background(Color(nsColor: .windowBackgroundColor),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.primary.opacity(0.12)))
            }
    }

    private func tooltipLine(_ value: String, _ name: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 6) {
            Capsule().fill(color).frame(width: 12, height: 3)
            Text(value).font(.callout.weight(.semibold)).monospacedDigit()
            Text(name).font(.system(size: 12)).foregroundStyle(Theme.dim)
        }
    }

    // MARK: Serveurs

    private struct ServerRow: Identifiable {
        let id: String
        let name: String
        let usage: Usage
    }

    private var serverNames: [String: String] {
        var names = Dictionary(model.stats.map { ($0.id, String(localized: "\($0.name) (retiré)")) }, uniquingKeysWith: { first, _ in first })
        for server in model.library.servers { names[server.id.uuidString] = server.name }
        names[offlineID] = String(localized: "Hors VPN")
        return names
    }

    private func serverRows(_ report: Report) -> [ServerRow] {
        var totals = Dictionary(model.stats.map {
            ($0.id, Usage(seconds: $0.seconds, received: $0.received, sent: $0.sent))
        }, uniquingKeysWith: { first, _ in first })
        if coverage.value == .all && !model.offline.isEmpty {
            totals[offlineID] = model.offline.reduce(into: Usage()) { $0.add($1.seconds, $1.received, $1.sent) }
        }
        let source = allTime.value ? totals : report.servers
        let names = serverNames
        // Les serveurs de la liste apparaissent même sans activité
        let ids = Set(source.keys).union(model.library.servers.map(\.id.uuidString))
        return ids.map { ServerRow(id: $0, name: names[$0] ?? String(localized: "Serveur retiré"), usage: source[$0] ?? Usage()) }
            .sorted {
                let first = measure.value.value($0.usage)
                let second = measure.value.value($1.usage)
                return first != second ? first > second
                    : $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
    }

    private func serverCard(_ report: Report) -> some View {
        let rows = serverRows(report)
        // Réception et envoi partagent la même échelle pour rester comparables
        let largest = max(1, rows.map {
            measure.value == .time ? $0.usage.seconds : Double(max($0.usage.received, $0.usage.sent))
        }.max() ?? 1)
        let sum = rows.map { measure.value.value($0.usage) }.reduce(0, +)
        let total = rows.reduce(into: Usage()) { $0.add($1.usage.seconds, $1.usage.received, $1.usage.sent) }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(coverage.value == .all ? "Répartition" : "Par serveur").font(.headline).fixedSize()
                Spacer()
                Picker("Portée", selection: $allTime.value) {
                    Text("Période affichée").tag(false)
                    Text("Depuis le début").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Picker("Classer par", selection: $measure.value) {
                    ForEach(Measure.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().help("Classer par")
                .fixedSize()
            }
            HStack(spacing: 8) {
                Spacer()
                columnTitle("Réception", receivedColor)
                columnTitle("Envoi", sentColor)
                columnTitle("Temps", timeColor)
            }
            ForEach(rows) { row in
                serverLine(row, largest: largest,
                           percent: sum > 0 ? measure.value.value(row.usage) / sum : 0)
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Total").font(.body.weight(.semibold))
                    Text("\(dataSize(total.bytes)) au total").font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                Spacer()
                columns(total, emphasized: true)
            }
        }
        .statCard()
    }

    private func columnTitle(_ name: LocalizedStringKey, _ color: Color) -> some View {
        HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 9, height: 9)
            Text(name).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
        }
        .frame(width: 82, alignment: .trailing)
    }

    private func serverLine(_ row: ServerRow, largest: Double, percent: Double) -> some View {
        HStack(spacing: 12) {
            CountryIcon(code: countryCode(in: row.name)?.uppercased(), size: 28,
                        color: row.id == offlineID ? Theme.warm : Theme.accent)
            VStack(alignment: .leading, spacing: 4) {
                Text(row.name).font(.body.weight(.medium)).lineLimit(1)
                if measure.value == .time {
                    bar(row.usage.seconds / largest, timeColor)
                } else {
                    VStack(spacing: 2) {
                        bar(Double(row.usage.received) / largest, receivedColor)
                        bar(Double(row.usage.sent) / largest, sentColor)
                    }
                }
                Text(String(localized: "\(dataSize(row.usage.bytes)) au total · ")
                     + percent.formatted(.percent.precision(.fractionLength(0)).locale(french))
                     + (measure.value == .time ? String(localized: " du temps") : measure.value == .total ? String(localized: " des données")
                        : measure.value == .received ? String(localized: " de la réception") : String(localized: " de l'envoi")))
                    .font(.system(size: 12)).foregroundStyle(Theme.dim).monospacedDigit().lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            columns(row.usage, emphasized: false)
        }
        .accessibilityElement(children: .combine)
    }

    private func bar(_ share: Double, _ color: Color) -> some View {
        GeometryReader { area in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3).fill(.quaternary.opacity(0.6))
                RoundedRectangle(cornerRadius: 3).fill(color).frame(width: area.size.width * share)
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }

    private func columns(_ usage: Usage, emphasized: Bool) -> some View {
        HStack(spacing: 8) {
            Text(dataSize(usage.received)).frame(width: 82, alignment: .trailing)
                .accessibilityLabel("Réception \(dataSize(usage.received))")
            Text(dataSize(usage.sent)).frame(width: 82, alignment: .trailing)
                .accessibilityLabel("Envoi \(dataSize(usage.sent))")
            Text(duration(usage.seconds)).foregroundStyle(Theme.dim).frame(width: 82, alignment: .trailing)
        }
        .font(.body.weight(emphasized ? .semibold : .regular))
        .monospacedDigit()
    }

    // MARK: Tableau

    private func detailCard(_ report: Report) -> some View {
        let used = report.buckets.reversed().filter { !$0.usage.isEmpty }
        return DisclosureGroup(isExpanded: $detailed.value) {
            if used.isEmpty {
                Text("Aucune activité sur cette période").foregroundStyle(Theme.dim).padding(.top, 8)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 7) {
                    GridRow {
                        Text(period.value.label).gridColumnAlignment(.leading)
                        Text("Réception")
                        Text("Envoi")
                        Text("Total")
                        Text("Temps")
                    }
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim)
                    Divider()
                    ForEach(used) { bucket in
                        GridRow {
                            Text(period.value.title(bucket.start)).frame(maxWidth: .infinity, alignment: .leading)
                            Text(dataSize(bucket.usage.received))
                            Text(dataSize(bucket.usage.sent))
                            Text(dataSize(bucket.usage.bytes)).fontWeight(.semibold)
                            Text(duration(bucket.usage.seconds))
                        }
                        .monospacedDigit()
                    }
                }
                .textSelection(.enabled)
                .padding(.top, 10)
            }
        } label: {
            Text("Tableau détaillé").font(.headline)
        }
        .statCard()
    }

    // MARK: Export

    /// Tout l'historique de la source choisie, pas seulement la période affichée
    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "Statistiques VPN Rotate.csv"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated {
                model.flushOffline()
                do {
                    try Data(History.csv(entries, names: serverNames).utf8).write(to: url, options: .atomic)
                } catch {
                    model.message = String(localized: "Export impossible : \(error.localizedDescription)")
                }
            }
        }
    }

    private func footer(since earliest: Date?, hourly: Date?) -> String {
        let style = Date.FormatStyle(locale: french).day().month(.wide).year()
        var since = earliest.map { String(localized: "Détail par période depuis le \($0.formatted(style)). ") } ?? ""
        if let hourly {
            since += String(localized: "Heure par heure depuis le \(hourly.formatted(style)), total par jour avant. ")
        }
        let vpn = String(localized: "VPN : actualisé chaque minute tant que le VPN tourne, même quand l'application est fermée.")
        let outside = String(localized: "Hors VPN : compté seulement quand l'application est ouverte, réseau local compris.")
        switch coverage.value {
        case .all: return since + vpn + " " + outside
        case .vpn: return since + vpn
        case .offline: return since + outside
        }
    }
}

/// Axes et survol communs aux graphiques
private struct Axes: ViewModifier {
    let report: Report
    let period: Period
    let scale: Scale
    let selection: Binding<String?>

    func body(content: Content) -> some View {
        // La dernière barre a toujours son étiquette
        let labelled = report.buckets.reversed().enumerated()
            .filter { $0.offset % period.labelStep == 0 }.map(\.element.id)
        return content
            .chartXScale(domain: report.buckets.map(\.id))
            .chartYScale(domain: 0 ... scale.top)
            .chartXAxis {
                AxisMarks(values: labelled) { value in
                    AxisValueLabel {
                        // Les axes par catégorie ignorent parfois la liste : on filtre aussi ici
                        if let id = value.as(String.self), labelled.contains(id),
                           let index = Int(id), report.buckets.indices.contains(index) {
                            Text(period.axisLabel(report.buckets[index].start))
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let number = value.as(Double.self) {
                            Text("\(number.formatted(.number.precision(.fractionLength(0...1)).locale(french))) \(scale.unit)")
                                // Même largeur pour aligner les graphiques
                                .frame(width: 52, alignment: .trailing)
                        }
                    }
                }
            }
            .chartXSelection(value: selection)
    }
}
